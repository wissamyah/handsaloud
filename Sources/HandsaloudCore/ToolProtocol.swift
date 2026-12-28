import Foundation

/// The Model Context Protocol, as far as Handsaloud speaks it: three tools over standard input.
///
/// Reads one message at a time and says what to do. It opens nothing and runs nothing by itself.
public struct ToolProtocol: Sendable {
    public enum Work: Equatable, Sendable {
        case start(request: String)
        case status
        case stop
    }

    public enum Step: Equatable, Sendable {
        case reply(JSONValue)
        /// Do this, then answer with `result(for:text:isError:)`.
        case work(Work, call: Call)
        case cancel(id: JSONValue)
        case nothing
    }

    /// A request that is waiting for its answer.
    public struct Call: Equatable, Sendable {
        public let id: JSONValue
        let progressToken: JSONValue?
        let isModern: Bool
    }

    static let modern = "2026-07-28"
    static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static let longestRequest = 4_000

    /// What the other program calls itself. Shown to you, and never trusted for more than that.
    public private(set) var client = "Another program"
    private let version: String

    public init(version: String) { self.version = version }

    public mutating func read(_ line: Data) -> Step {
        guard let message = try? JSONValue(parsing: line), let method = message["method"]?.stringValue, message["jsonrpc"]?.stringValue == "2.0" else {
            // An answer to a question we never asked needs no reply.
            if let message = try? JSONValue(parsing: line), message.objectValue != nil, message["method"] == nil, message["id"] != nil { return .nothing }
            return .reply(Self.error(id: .null, code: -32_700, "This is not a valid message."))
        }
        let parameters = message["params"] ?? [:], meta = parameters["_meta"]
        guard let id = message["id"], id.stringValue != nil || id.intValue != nil else {
            if method == "notifications/cancelled", let id = parameters["requestId"] { return .cancel(id: id) }
            return .nothing
        }
        let requested = meta?["io.modelcontextprotocol/protocolVersion"]?.stringValue
        if let requested, requested != Self.modern {
            return .reply(Self.error(id: id, code: -32_022, "Unsupported protocol version", data: ["supported": .array([.string(Self.modern)] + Self.legacy.map { .string($0) }), "requested": .string(requested)]))
        }
        let isModern = requested != nil
        if let name = (meta?["io.modelcontextprotocol/clientInfo"] ?? parameters["clientInfo"])?["name"]?.stringValue {
            let clean = ScreenState.clean(name, 40)
            if !clean.isEmpty { client = clean }
        }

        switch method {
        case "initialize":
            let wanted = parameters["protocolVersion"]?.stringValue ?? ""
            return .reply(["jsonrpc": "2.0", "id": id, "result": [
                "protocolVersion": .string(Self.legacy.contains(wanted) ? wanted : Self.legacy[0]),
                "capabilities": ["tools": [:]], "serverInfo": identity, "instructions": .string(Self.instructions),
            ]])
        case "server/discover":
            return .reply(answer(id, isModern: true, ["supportedVersions": [.string(Self.modern)], "capabilities": ["tools": [:]], "instructions": .string(Self.instructions), "ttlMs": 3_600_000, "cacheScope": "public"]))
        case "ping":
            return .reply(answer(id, isModern: isModern, [:]))
        case "tools/list":
            return .reply(answer(id, isModern: isModern, ["tools": .array(Self.tools)].merging(isModern ? ["ttlMs": 3_600_000, "cacheScope": "public"] : [:]) { $1 }))
        case "tools/call":
            let call = Call(id: id, progressToken: meta?["progressToken"], isModern: isModern)
            switch parameters["name"]?.stringValue {
            case "use_mac":
                let text = (parameters["arguments"]?["request"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text.count <= Self.longestRequest else {
                    return .reply(result(for: call, text: "use_mac needs a request of up to \(Self.longestRequest) characters.", isError: true))
                }
                return .work(.start(request: text), call: call)
            case "mac_status": return .work(.status, call: call)
            case "stop_mac": return .work(.stop, call: call)
            default: return .reply(Self.error(id: id, code: -32_602, "Unknown tool"))
            }
        default:
            return .reply(Self.error(id: id, code: -32_601, "Method not found"))
        }
    }

    public func result(for call: Call, text: String, isError: Bool) -> JSONValue {
        answer(call.id, isModern: call.isModern, ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)])
    }

    /// Nil when the other program did not ask to be kept posted.
    public func progress(for call: Call, step: Int) -> JSONValue? {
        // Only that something is happening, never what is on your screen.
        call.progressToken.map { ["jsonrpc": "2.0", "method": "notifications/progress", "params": ["progressToken": $0, "progress": .int(step), "message": .string("Working, step \(step)")]] }
    }

    private var identity: JSONValue { ["name": "handsaloud", "version": .string(version)] }

    private func answer(_ id: JSONValue, isModern: Bool, _ fields: [String: JSONValue]) -> JSONValue {
        var fields = fields
        if isModern {
            fields["resultType"] = "complete"
            fields["_meta"] = ["io.modelcontextprotocol/serverInfo": identity]
        }
        return ["jsonrpc": "2.0", "id": id, "result": .object(fields)]
    }

    private static func error(id: JSONValue, code: Int, _ message: String, data: JSONValue? = nil) -> JSONValue {
        var error: [String: JSONValue] = ["code": .int(code), "message": .string(message)]
        if let data { error["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": .object(error)]
    }

    private static let instructions = """
        Handsaloud controls the apps on this Mac for the person sitting at it. Use it for things that can only be done on screen, in apps without a better way in. \
        Every request is shown to the person, who allows or declines it, and risky steps are asked about again. One request runs at a time and can take minutes.
        """

    private static let tools: [JSONValue] = [
        ["name": "use_mac", "title": "Do something on this Mac",
         "description": "Asks Handsaloud to do one task on screen, such as \"Export the open Numbers file as a PDF to Downloads\". The person must allow it first. Returns one or two sentences on how it went.",
         "inputSchema": ["type": "object", "properties": ["request": ["type": "string", "maxLength": .int(longestRequest), "description": "The whole task in plain words, complete in itself."]], "required": ["request"], "additionalProperties": false],
         "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false, "openWorldHint": true]],
        ["name": "mac_status", "title": "Is Handsaloud free?", "description": "Says whether Handsaloud is ready, busy or not available. Reveals nothing about the screen.",
         "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false], "annotations": ["readOnlyHint": true]],
        ["name": "stop_mac", "title": "Stop the task", "description": "Stops the task you started with use_mac.",
         "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false], "annotations": ["readOnlyHint": false, "destructiveHint": false]],
    ]
}

/// Keeps another program from wearing you down with questions.
public extension ToolProtocol {
    /// A request as it is shown and carried out. Empty lines and invisible characters could hide a part of it.
    static func tidy(_ request: String) -> String {
        request.split(whereSeparator: \.isNewline).map { line in
            String(String.UnicodeScalarView(line.unicodeScalars.filter { ![.control, .format, .privateUse, .unassigned].contains($0.properties.generalCategory) || $0 == "\t" || $0 == "\u{200D}" }))
                .replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

public struct Throttle: Sendable {
    private var times: [Date] = []
    private var pausedUntil = Date.distantPast
    static let most = 10
    static let window: TimeInterval = 300

    public init() {}

    /// Whether one more question is fine now.
    public mutating func allows(now: Date = .now) -> Bool {
        times.removeAll { now.timeIntervalSince($0) > Self.window }
        guard now >= pausedUntil, times.count < Self.most else { return false }
        times.append(now)
        return true
    }

    /// After a no, there is a pause before anything else may ask.
    public mutating func declined(now: Date = .now) { pausedUntil = now.addingTimeInterval(20) }
}
