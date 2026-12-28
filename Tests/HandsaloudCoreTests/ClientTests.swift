import Foundation
import Testing
@testable import HandsaloudCore

/// Answers requests from memory, so these tests never use the network.
private final class StubServer: URLProtocol, @unchecked Sendable {
    struct Reply { var status = 200; var headers: [String: String] = [:]; var body: String }
    nonisolated(unsafe) static var replies: [Reply] = []
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let reply = Self.lock.withLock { () -> Reply in
            Self.requests.append(request)
            return Self.replies.isEmpty ? Reply(status: 500, body: "") : Self.replies.removeFirst()
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func client(_ replies: [Reply]) -> OpenRouterClient {
        lock.withLock { self.replies = replies; requests = [] }
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [StubServer.self]
        var configuration = Configuration()
        configuration.apiKey = "test-key"
        return OpenRouterClient(configuration: configuration, session: URLSession(configuration: settings))
    }
}

@Suite(.serialized) struct ClientTests {
    private let request = ChatRequest(configuration: Configuration(), messages: [.user(text: "hi", jpegs: [])], tools: [], sessionID: "s")
    private let good = """
    : OPENROUTER PROCESSING

    data: {"choices":[{"delta":{"content":"Hel"}}]}

    data: {"choices":[{"delta":{"content":"lo"},"finish_reason":"stop"}]}

    data: {"choices":[],"usage":{"cost":0.002}}

    data: [DONE]

    """

    @Test func streamsAReply() async throws {
        let client = StubServer.client([.init(body: good)])
        let reply = try await client.reply(to: request) { _ in }
        #expect(reply.text == "Hello")
        #expect(reply.usage.cost == 0.002)
        let sent = try #require(StubServer.requests.first)
        #expect(sent.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    }

    @Test func speechCarriesTheVoiceAndPrivacyChoices() async throws {
        let client = StubServer.client([.init(body: "sound")])
        #expect(try await client.speech("Hello.") == Data("sound".utf8))
        let sent = try #require(StubServer.requests.first)
        #expect(sent.url?.absoluteString == "https://openrouter.ai/api/v1/audio/speech")
        let stream = try #require(sent.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 4_096)
        let count = stream.read(&bytes, maxLength: bytes.count)
        let body = String(decoding: bytes.prefix(count), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        #expect(body.contains(#""model":"elevenlabs/eleven-v4-turbo""#))
        #expect(body.contains(#""voice":"sarah""#))
        #expect(body.contains(#""data_collection":"deny""#))
    }

    @Test func waitsAndRetriesWhenBusy() async throws {
        let busy = StubServer.Reply(status: 429, headers: ["Retry-After": "0.01"], body: #"{"error":{"message":"slow down"}}"#)
        let reply = try await StubServer.client([busy, .init(body: good)]).reply(to: request) { _ in }
        #expect(reply.text == "Hello")
        #expect(StubServer.requests.count == 2)
    }

    @Test func doesNotRepeatWhatWasAlreadySpoken() async {
        let broken = StubServer.Reply(body: "data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\n\n")
        let client = StubServer.client([broken, .init(body: good)])
        await #expect(throws: OpenRouterError.self) { try await client.reply(to: request) { _ in } }
        #expect(StubServer.requests.count == 1)
    }

    @Test func aWrongKeyIsNotRetried() async {
        let client = StubServer.client([.init(status: 401, body: #"{"error":{"message":"No auth"}}"#), .init(body: good)])
        await #expect(throws: OpenRouterError.self) { try await client.reply(to: request) { _ in } }
        #expect(StubServer.requests.count == 1)
    }

    @Test func readsTheKeyStatus() async throws {
        let status = try await StubServer.client([.init(body: #"{"data":{"usage":1.5,"limit_remaining":8.5,"is_free_tier":false}}"#)]).keyStatus()
        #expect(status == KeyStatus(usage: 1.5, limitRemaining: 8.5, isFreeTier: false))
    }
}
