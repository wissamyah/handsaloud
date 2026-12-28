import Foundation
import HandsaloudCore

/// The small program that other AI tools start: `Handsaloud --mcp`.
///
/// It translates between their protocol and the running app, and can do nothing by itself.
public final class ToolBridge: @unchecked Sendable {
    private let socket: URL
    private let lock = NSLock()
    private var server: ToolProtocol
    private var connection: LocalConnection?
    private var calls: [Int: ToolProtocol.Call] = [:]
    private var last = 0

    static let closed = "Handsaloud is not available. The person has to open it and turn on \"Allow other AI tools\" in Settings, Tools."

    public init(socket: URL, version: String) {
        self.socket = socket
        server = ToolProtocol(version: version)
    }

    /// Answers until the other program closes its end.
    public func run() {
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty else { continue }
            lock.withLock { handle(server.read(Data(line.utf8))) }
        }
    }

    private func handle(_ step: ToolProtocol.Step) {
        switch step {
        case .reply(let value): write(value)
        case .nothing: break
        case .cancel(let id):
            guard let number = calls.first(where: { $0.value.id == id })?.key else { return }
            calls[number] = nil
            connection?.send(["id": .int(number), "kind": "cancel"])
        case .work(let work, let call):
            guard let connection = reach() else { write(server.result(for: call, text: Self.closed, isError: true)); return }
            last += 1
            calls[last] = call
            var message: [String: JSONValue] = ["id": .int(last), "client": .string(server.client)]
            switch work {
            case .start(let request): message["kind"] = "start"; message["text"] = .string(request)
            case .status: message["kind"] = "status"
            case .stop: message["kind"] = "stop"
            }
            connection.send(.object(message))
        }
    }

    private func reach() -> LocalConnection? {
        if let connection { return connection }
        guard let fresh = LocalConnection.connect(to: socket) else { return nil }
        connection = fresh
        fresh.start { [weak self] in self?.receive($0) } onClose: { [weak self] in
            guard let self else { return }
            lock.withLock {
                self.connection = nil
                for call in self.calls.values { self.write(self.server.result(for: call, text: Self.closed, isError: true)) }
                self.calls = [:]
            }
        }
        return fresh
    }

    private func receive(_ message: JSONValue) {
        lock.withLock {
            guard let number = message["id"]?.intValue, let call = calls[number] else { return }
            if message["kind"]?.stringValue == "progress" {
                if let note = server.progress(for: call, step: message["step"]?.intValue ?? 0) { write(note) }
                return
            }
            calls[number] = nil
            write(server.result(for: call, text: message["text"]?.stringValue ?? "", isError: message["failed"]?.boolValue ?? false))
        }
    }

    /// One message on one line, and nothing else is ever printed.
    private func write(_ value: JSONValue) {
        guard var data = try? value.data() else { return }
        data.append(10)
        try? FileHandle.standardOutput.write(contentsOf: data)
    }
}
