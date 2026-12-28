import Foundation
import Testing
@testable import HandsaloudCore

private func chunk(_ json: String) throws -> JSONValue { try JSONValue(parsing: Data(json.utf8)) }

@Suite struct StreamTests {
    @Test func readsDataLinesOnly() {
        #expect(SSEParser.payload(of: ": OPENROUTER PROCESSING") == nil)
        #expect(SSEParser.payload(of: "event: x") == nil)
        #expect(SSEParser.payload(of: "data: {}") == "{}")
        #expect(SSEParser.payload(of: "data:[DONE]") == "[DONE]")
    }

    @Test func joinsParallelToolCalls() throws {
        var stream = StreamAssembler()
        for part in [
            #"{"choices":[{"delta":{"content":"On it. "}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"click","arguments":""}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"element\""}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":":3}"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"b","function":{"name":"look"}}]}}]}"#,
            #"{"choices":[{"delta":{},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":10,"completion_tokens":2,"cost":0.0014,"prompt_tokens_details":{"cached_tokens":8}}}"#,
        ] { _ = try stream.apply(chunk(part)) }
        let reply = stream.finish()
        #expect(reply.text == "On it. ")
        #expect(reply.toolCalls == [
            ToolCall(id: "a", name: "click", arguments: #"{"element":3}"#), ToolCall(id: "b", name: "look", arguments: "{}"),
        ])
        #expect(reply.finishReason == "tool_calls")
        #expect(reply.usage == Usage(promptTokens: 10, completionTokens: 2, cachedTokens: 8, cost: 0.0014))
    }

    @Test func acceptsWholeCallsWithoutAnIndex() throws {
        var stream = StreamAssembler()
        _ = try stream.apply(chunk(#"{"choices":[{"delta":{"tool_calls":[{"id":"a","function":{"name":"look","arguments":"{}"}},{"id":"b","function":{"name":"wait","arguments":"{\"seconds\":1}"}}]}}]}"#))
        #expect(stream.finish().toolCalls.map(\.name) == ["look", "wait"])
    }

    @Test func keepsSignedReasoningIntact() throws {
        var stream = StreamAssembler()
        for part in [
            #"{"choices":[{"delta":{"reasoning_details":[{"type":"reasoning.text","index":0,"text":"Let me "}]}}]}"#,
            #"{"choices":[{"delta":{"reasoning_details":[{"type":"reasoning.text","index":0,"text":"see"}]}}]}"#,
            #"{"choices":[{"delta":{"reasoning_details":[{"type":"reasoning.text","index":0,"signature":"SIG"}]}}]}"#,
            #"{"choices":[{"delta":{"reasoning_details":[{"type":"reasoning.encrypted","index":1,"data":"XYZ"}]}}]}"#,
        ] { _ = try stream.apply(chunk(part)) }
        let blocks = stream.finish().reasoning
        #expect(blocks == [
            ["type": "reasoning.text", "index": 0, "text": "Let me see", "signature": "SIG"],
            ["type": "reasoning.encrypted", "index": 1, "data": "XYZ"],
        ])
        #expect(ChatReply(reasoning: blocks).message.json["reasoning_details"] == .array(blocks))
    }

    @Test func surfacesErrorsInsideTheStream() throws {
        var stream = StreamAssembler()
        #expect(throws: OpenRouterError.self) {
            _ = try stream.apply(chunk(#"{"error":{"code":502,"message":"Provider disconnected"},"choices":[{"delta":{"content":""},"finish_reason":"error"}]}"#))
        }
    }

    @Test func requestCarriesPrivacyAndCaching() throws {
        var config = Configuration()
        config.model = "anthropic/claude-sonnet-5.6"
        config.fallbackModels = ["openai/gpt-6.1-terra"]
        config.zeroDataRetention = true
        let request = ChatRequest(configuration: config, messages: [.system("s"), .user(text: "u", jpegs: [Data([1, 2])])],
                                  tools: Toolbox.definitions(for: .act), sessionID: "id")
        let json = request.json
        #expect(json["provider"] == ["data_collection": "deny", "zdr": true, "sort": "latency"])
        #expect(json["service_tier"] == nil)
        config.usesPriority = true
        #expect(ChatRequest(configuration: config, messages: [], tools: [], sessionID: "id").json["service_tier"] == "priority")
        #expect(json["models"] == ["anthropic/claude-sonnet-5.6", "openai/gpt-6.1-terra"])
        #expect(json["messages"]?[1]?["content"]?[1]?["image_url"]?["url"] == "data:image/jpeg;base64,AQI=")
        #expect(try json.data() == request.json.data())
    }

    @Test func errorsExplainWhatToDo() {
        let error = OpenRouterError(body: ["message": "No auth"], status: 401, retryAfter: nil)
        #expect(error.kind == .badKey)
        #expect(error.errorDescription?.contains(".env") == true)
        #expect(!error.isRetryable)
    }
}
