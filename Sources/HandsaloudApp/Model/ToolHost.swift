import Foundation
import HandsaloudCore
import HandsaloudMac

/// Lets other AI tools on this Mac ask for things. It only passes messages on. The model decides, and so do you.
@MainActor final class ToolHost {
    struct Ticket: Equatable { let connection: UUID, id: Int }
    struct Answer { var text: String, failed = false }

    /// Shows the request to you, runs it, and returns how it went.
    var onStart: (Ticket, _ client: String, _ request: String) async -> Answer = { _, _, _ in Answer(text: "") }
    var onStop: (Ticket) -> Void = { _ in }
    var status: () -> String = { "" }

    private var server: LocalServer?
    private var connections: [UUID: LocalConnection] = [:]
    private var running: [UUID: Set<Int>] = [:]

    var isRunning: Bool { server != nil }

    func start(at path: URL) throws {
        guard server == nil else { return }
        let server = LocalServer(path: path)
        try server.start { [weak self] connection in
            server.count(true)
            Task { @MainActor in
                guard let self, self.server === server else { connection.close(); server.count(false); return }
                self.welcome(connection, on: server)
            }
        }
        self.server = server
    }

    private func welcome(_ connection: LocalConnection, on server: LocalServer) {
        let id = UUID()
        connections[id] = connection
        connection.start { [weak self] message in
            Task { @MainActor in self?.receive(message, from: id) }
        } onClose: { [weak self] in
            server.count(false)
            Task { @MainActor in self?.closed(id) }
        }
    }

    func stop() {
        server?.stop()
        server = nil
        connections.values.forEach { $0.close() }
    }

    /// Tells the other program that work goes on, without saying what.
    func progress(_ ticket: Ticket, step: Int) {
        connections[ticket.connection]?.send(["id": .int(ticket.id), "kind": "progress", "step": .int(step)])
    }

    private func receive(_ message: JSONValue, from connection: UUID) {
        guard let id = message["id"]?.intValue, let kind = message["kind"]?.stringValue else { return }
        let ticket = Ticket(connection: connection, id: id)
        switch kind {
        case "status": send(Answer(text: status()), to: ticket)
        case "cancel": onStop(ticket)
        case "stop":
            // Only what this program started, never what you are doing.
            let mine = running[connection] ?? []
            mine.forEach { onStop(Ticket(connection: connection, id: $0)) }
            send(Answer(text: mine.isEmpty ? "Nothing you started is running." : "Stopped."), to: ticket)
        case "start":
            let client = ScreenState.clean(message["client"]?.stringValue ?? "", 40)
            let text = ToolProtocol.tidy(message["text"]?.stringValue ?? "")
            guard !text.isEmpty, text.count <= ToolProtocol.longestRequest, running[connection, default: []].isEmpty else {
                send(Answer(text: "One request at a time, please.", failed: true), to: ticket)
                return
            }
            running[connection, default: []].insert(id)
            Task {
                let answer = await onStart(ticket, client.isEmpty ? "Another program" : client, text)
                running[connection]?.remove(id)
                send(answer, to: ticket)
            }
        default: break
        }
    }

    private func send(_ answer: Answer, to ticket: Ticket) {
        connections[ticket.connection]?.send(["id": .int(ticket.id), "kind": "done", "text": .string(answer.text), "failed": .bool(answer.failed)])
    }

    private func closed(_ connection: UUID) {
        connections[connection] = nil
        for id in running.removeValue(forKey: connection) ?? [] { onStop(Ticket(connection: connection, id: id)) }
    }
}
