import Foundation

/// Splits a server-sent event stream into data payloads.
struct SSEParser {
    /// Returns the payload of a `data:` line, or nil for comments, blanks and other fields.
    static func payload(of line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let value = line.dropFirst(5)
        return String(value.hasPrefix(" ") ? value.dropFirst() : value)
    }
}

/// Builds one reply out of streamed chunks.
struct StreamAssembler {
    private(set) var reply = ChatReply()
    private var callKeys: [Int] = []

    /// Applies a chunk and returns any new visible text.
    mutating func apply(_ chunk: JSONValue) throws -> String {
        if let error = chunk["error"], error != .null { throw OpenRouterError(body: error, status: nil, retryAfter: nil) }
        if let usage = chunk["usage"], usage != .null { reply.usage = Usage(json: usage) }
        guard let choice = chunk["choices"]?[0] else { return "" }
        if let error = choice["error"], error != .null { throw OpenRouterError(body: error, status: nil, retryAfter: nil) }
        if let reason = choice["finish_reason"]?.stringValue { reply.finishReason = reason }
        guard let delta = choice["delta"] ?? choice["message"] else { return "" }

        for (position, call) in (delta["tool_calls"]?.arrayValue ?? []).enumerated() {
            merge(call: call, position: position)
        }
        for detail in delta["reasoning_details"]?.arrayValue ?? [] { merge(reasoning: detail) }
        let text = delta["content"]?.stringValue ?? ""
        reply.text += text
        return text
    }

    private mutating func merge(call: JSONValue, position: Int) {
        let id = call["id"]?.stringValue ?? ""
        let name = call["function"]?["name"]?.stringValue ?? ""
        let fragment = call["function"]?["arguments"]?.stringValue ?? ""
        let slot: Int
        if let index = call["index"]?.intValue {
            slot = callKeys.firstIndex(of: index) ?? append(key: index)
        } else if !id.isEmpty {
            // Some providers send whole calls without an index.
            slot = reply.toolCalls.firstIndex { $0.id == id } ?? append(key: -1 - reply.toolCalls.count)
        } else {
            slot = reply.toolCalls.isEmpty ? append(key: position) : reply.toolCalls.count - 1
        }
        if !id.isEmpty { reply.toolCalls[slot].id = id }
        if !name.isEmpty { reply.toolCalls[slot].name = name }
        reply.toolCalls[slot].arguments += fragment
    }

    private mutating func append(key: Int) -> Int {
        callKeys.append(key)
        reply.toolCalls.append(ToolCall(id: "", name: "", arguments: ""))
        return reply.toolCalls.count - 1
    }

    /// Joins fragments of the same block, so what is sent back matches what the model wrote.
    private mutating func merge(reasoning detail: JSONValue) {
        guard case .object(let new) = detail else { return }
        guard let last = reply.reasoning.last?.objectValue,
              last["type"] == new["type"], last["index"] == new["index"],
              new["id"] == nil || new["id"] == .null || last["id"] == nil || last["id"] == .null || last["id"] == new["id"]
        else {
            reply.reasoning.append(detail)
            return
        }
        var merged = last
        for (key, value) in new {
            switch (key, merged[key], value) {
            case ("text", .string(let a)?, .string(let b)), ("summary", .string(let a)?, .string(let b)),
                 ("data", .string(let a)?, .string(let b)):
                merged[key] = .string(a + b)
            case (_, _, .null): break
            default: merged[key] = value
            }
        }
        reply.reasoning[reply.reasoning.count - 1] = .object(merged)
    }

    mutating func finish() -> ChatReply {
        for index in reply.toolCalls.indices {
            if reply.toolCalls[index].id.isEmpty { reply.toolCalls[index].id = "call_\(index)" }
            if reply.toolCalls[index].arguments.isEmpty { reply.toolCalls[index].arguments = "{}" }
        }
        return reply
    }
}
