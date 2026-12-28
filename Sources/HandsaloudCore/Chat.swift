import Foundation

public struct ToolCall: Equatable, Sendable {
    public var id: String
    public var name: String
    /// Raw JSON text, exactly as the model produced it.
    public var arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

public struct Usage: Equatable, Sendable {
    public var promptTokens = 0
    public var completionTokens = 0
    public var cachedTokens = 0
    /// US dollars, as reported by OpenRouter.
    public var cost = 0.0

    public init(promptTokens: Int = 0, completionTokens: Int = 0, cachedTokens: Int = 0, cost: Double = 0) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.cachedTokens = cachedTokens
        self.cost = cost
    }

    init(json: JSONValue) {
        promptTokens = json["prompt_tokens"]?.intValue ?? 0
        completionTokens = json["completion_tokens"]?.intValue ?? 0
        cachedTokens = json["prompt_tokens_details"]?["cached_tokens"]?.intValue ?? 0
        cost = json["cost"]?.doubleValue ?? 0
    }

    public static func + (a: Usage, b: Usage) -> Usage {
        Usage(
            promptTokens: a.promptTokens + b.promptTokens,
            completionTokens: a.completionTokens + b.completionTokens,
            cachedTokens: a.cachedTokens + b.cachedTokens,
            cost: a.cost + b.cost
        )
    }
}

public enum ChatMessage: Equatable, Sendable {
    case system(String)
    case user(text: String, jpegs: [Data])
    case assistant(text: String, toolCalls: [ToolCall], reasoning: [JSONValue])
    case tool(callID: String, content: String)

    static func user(text: String) -> ChatMessage { .user(text: text, jpegs: []) }

    /// Signed reasoning is only accepted by the model that wrote it.
    var withoutReasoning: ChatMessage {
        if case .assistant(let text, let calls, _) = self { .assistant(text: text, toolCalls: calls, reasoning: []) } else { self }
    }

    var json: JSONValue {
        switch self {
        case .system(let text):
            // The marker lets Claude and Qwen reuse the fixed prefix. Others ignore it.
            return ["role": "system", "content": [
                ["type": "text", "text": .string(text), "cache_control": ["type": "ephemeral"]],
            ]]
        case .user(let text, let jpegs):
            guard !jpegs.isEmpty else { return ["role": "user", "content": .string(text)] }
            return ["role": "user", "content": .array([["type": "text", "text": .string(text)]] + jpegs.map {
                ["type": "image_url", "image_url": ["url": .string("data:image/jpeg;base64," + $0.base64EncodedString())]]
            })]
        case .assistant(let text, let calls, let reasoning):
            var body: [String: JSONValue] = [
                "role": "assistant",
                "content": text.isEmpty ? .null : .string(text),
            ]
            if !calls.isEmpty {
                body["tool_calls"] = .array(calls.map {
                    ["id": .string($0.id), "type": "function", "function": [
                        "name": .string($0.name), "arguments": .string($0.arguments),
                    ]]
                })
            }
            // Must be returned unchanged for models that sign their reasoning.
            if !reasoning.isEmpty { body["reasoning_details"] = .array(reasoning) }
            return .object(body)
        case .tool(let callID, let content):
            return ["role": "tool", "tool_call_id": .string(callID), "content": .string(content)]
        }
    }
}

public struct ChatRequest: Sendable {
    public var model: String
    public var fallbackModels: [String]
    public var messages: [ChatMessage]
    public var tools: [JSONValue]
    public var reasoningEffort: String
    public var maxTokens: Int
    public var denyDataCollection: Bool
    public var zeroDataRetention: Bool
    /// Pays more to be served first.
    public var isPriority: Bool
    /// Keeps one task on the same provider so its prompt cache stays warm.
    public var sessionID: String

    /// - Parameter isQuick: uses the quick model instead of the main one.
    public init(configuration: Configuration, messages: [ChatMessage], tools: [JSONValue], sessionID: String, isQuick: Bool = false) {
        model = isQuick ? configuration.quickModel : configuration.model
        fallbackModels = isQuick ? [] : configuration.fallbackModels
        self.messages = messages
        self.tools = tools
        reasoningEffort = isQuick ? configuration.quickEffort : configuration.reasoningEffort
        maxTokens = 8_000
        denyDataCollection = configuration.denyDataCollection
        zeroDataRetention = configuration.zeroDataRetention
        isPriority = configuration.usesPriority
        self.sessionID = sessionID
    }

    public var json: JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array(messages.map(\.json)),
            "stream": true,
            "max_tokens": .int(maxTokens),
            "session_id": .string(sessionID),
        ]
        if !tools.isEmpty { body["tools"] = .array(tools) }
        if !fallbackModels.isEmpty { body["models"] = .array(([model] + fallbackModels).map(JSONValue.string)) }
        if !reasoningEffort.isEmpty { body["reasoning"] = ["effort": .string(reasoningEffort)] }
        if model.hasPrefix("anthropic/") { body["cache_control"] = ["type": "ephemeral"] }
        if isPriority { body["service_tier"] = "priority" }
        // Without this OpenRouter spreads requests by price, and a slow provider can answer.
        var provider: [String: JSONValue] = ["sort": "latency"]
        if denyDataCollection { provider["data_collection"] = "deny" }
        if zeroDataRetention { provider["zdr"] = true }
        body["provider"] = .object(provider)
        return .object(body)
    }
}

public struct ChatReply: Equatable, Sendable {
    public var text = ""
    public var toolCalls: [ToolCall] = []
    public var reasoning: [JSONValue] = []
    public var finishReason = ""
    public var usage = Usage()

    public init(text: String = "", toolCalls: [ToolCall] = [], reasoning: [JSONValue] = [],
                finishReason: String = "", usage: Usage = Usage()) {
        self.text = text
        self.toolCalls = toolCalls
        self.reasoning = reasoning
        self.finishReason = finishReason
        self.usage = usage
    }

    public var message: ChatMessage { .assistant(text: text, toolCalls: toolCalls, reasoning: reasoning) }
}

/// Anything that can answer a chat request. Tests use a scripted one.
public protocol ChatProvider: Sendable {
    /// Calls `onText` with each piece of visible text as it arrives.
    func reply(to request: ChatRequest, onText: @escaping @Sendable (String) -> Void) async throws -> ChatReply
}
