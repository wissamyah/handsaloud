import Foundation

public struct OpenRouterError: LocalizedError, Equatable, Sendable {
    public enum Kind: Sendable { case badKey, noCredit, forbidden, rateLimited, unavailable, badRequest, other }

    public var kind: Kind
    public var detail: String
    public var retryAfter: Double?

    public init(kind: Kind, detail: String, retryAfter: Double? = nil) {
        self.kind = kind
        self.detail = detail
        self.retryAfter = retryAfter
    }

    init(body: JSONValue, status: Int?, retryAfter: Double?) {
        let code = status ?? body["code"]?.intValue ?? 0
        kind = switch code {
        case 401: .badKey
        case 402: .noCredit
        case 403: .forbidden
        case 429: .rateLimited
        case 408, 500...599: .unavailable
        case 400, 404, 413, 422: .badRequest
        default: .other
        }
        detail = String((body["message"]?.stringValue ?? body.stringValue ?? "").prefix(300))
        self.retryAfter = retryAfter
    }

    var isRetryable: Bool { kind == .rateLimited || kind == .unavailable }

    public var errorDescription: String? {
        switch kind {
        case .badKey: "OpenRouter did not accept your key. Check OPENROUTER_API_KEY in your .env file."
        case .noCredit: "Your OpenRouter account or key is out of credit. Add credit at openrouter.ai, then try again."
        case .forbidden: "OpenRouter refused this request. \(detail)"
        case .rateLimited: "OpenRouter is limiting requests right now. Wait a moment, then try again."
        case .unavailable: "The model is not responding. Try again, or choose another model in Settings."
        case .badRequest: "The model could not use this request. \(detail)"
        case .other: detail.isEmpty ? "Something went wrong while talking to OpenRouter." : detail
        }
    }
}

public struct KeyStatus: Equatable, Sendable {
    public var usage: Double
    public var limitRemaining: Double?
    public var isFreeTier: Bool

    public init(usage: Double, limitRemaining: Double?, isFreeTier: Bool) {
        self.usage = usage
        self.limitRemaining = limitRemaining
        self.isFreeTier = isFreeTier
    }
}

/// A small streaming client for OpenRouter and compatible servers.
public struct OpenRouterClient: ChatProvider {
    let configuration: Configuration
    let session: URLSession

    public init(configuration: Configuration, session: URLSession? = nil) {
        self.configuration = configuration
        self.session = session ?? {
            let settings = URLSessionConfiguration.ephemeral
            settings.timeoutIntervalForRequest = 60
            settings.httpCookieStorage = nil
            settings.urlCache = nil
            return URLSession(configuration: settings, delegate: SameHostRedirects(), delegateQueue: nil)
        }()
    }

    public func reply(
        to request: ChatRequest, onText: @escaping @Sendable (String) -> Void
    ) async throws -> ChatReply {
        var attempt = 0
        while true {
            // Text that was already spoken must not be repeated, so only silent failures are retried.
            let spoke = Flag()
            do {
                return try await stream(request) { spoke.set(); onText($0) }
            } catch let error as OpenRouterError where error.isRetryable && attempt < 2 && !spoke.isSet {
                attempt += 1
                try await Task.sleep(for: .seconds(min(error.retryAfter ?? Double(attempt) * 0.8, 8)))
            }
        }
    }

    private func stream(_ request: ChatRequest, onText: (String) -> Void) async throws -> ChatReply {
        var http = makeRequest("chat/completions")
        http.httpMethod = "POST"
        http.httpBody = try request.json.data()
        http.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: http)
        try await check(response, bytes: bytes)

        var assembler = StreamAssembler()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let payload = SSEParser.payload(of: line) else { continue }
            if payload == "[DONE]" { break }
            guard let chunk = try? JSONValue(parsing: Data(payload.utf8)) else { continue }
            let text = try assembler.apply(chunk)
            if !text.isEmpty { onText(text) }
        }
        let reply = assembler.finish()
        guard !reply.finishReason.isEmpty else {
            throw OpenRouterError(kind: .unavailable, detail: "The reply ended early.")
        }
        return reply
    }

    /// Checks the key without spending anything.
    public func keyStatus() async throws -> KeyStatus {
        let data = try await body(of: makeRequest("key"))
        let info = try JSONValue(parsing: data)["data"] ?? .null
        return KeyStatus(
            usage: info["usage"]?.doubleValue ?? 0,
            limitRemaining: info["limit_remaining"]?.doubleValue,
            isFreeTier: info["is_free_tier"]?.boolValue ?? false
        )
    }

    /// Turns text into MP3 audio.
    public func speech(_ text: String) async throws -> Data {
        var http = makeRequest("audio/speech")
        http.httpMethod = "POST"
        var payload: [String: JSONValue] = [
            "model": .string(configuration.speechModel), "input": .string(text), "response_format": "mp3",
        ]
        if !configuration.chosenVoice.isEmpty { payload["voice"] = .string(configuration.chosenVoice) }
        // The same privacy choices as for the model.
        var provider: [String: JSONValue] = [:]
        if configuration.denyDataCollection { provider["data_collection"] = "deny" }
        if configuration.zeroDataRetention { provider["zdr"] = true }
        if !provider.isEmpty { payload["provider"] = .object(provider) }
        http.httpBody = try JSONValue.object(payload).data()
        return try await body(of: http)
    }

    private func body(of request: URLRequest) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        try await check(response, bytes: bytes)
        var data = Data()
        for try await byte in bytes { data.append(byte) }
        return data
    }

    func makeRequest(_ path: String) -> URLRequest {
        var request = URLRequest(url: configuration.baseURL.appending(path: path))
        if configuration.hasKey {
            request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Handsaloud", forHTTPHeaderField: "X-OpenRouter-Title")
        return request
    }

    private func check(_ response: URLResponse, bytes: URLSession.AsyncBytes) async throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > 16_384 { break }
        }
        let error = (try? JSONValue(parsing: data))?["error"] ?? .null
        throw OpenRouterError(
            body: error, status: http.statusCode,
            retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
        )
    }
}

/// Refuses redirects to another host, so the key is only ever sent where you pointed it.
private final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        let same = request.url?.host() == task.originalRequest?.url?.host() && request.url?.scheme == task.originalRequest?.url?.scheme
        return same ? request : nil
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
