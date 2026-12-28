import Foundation
import Testing
@testable import HandsaloudCore

/// Replays prepared replies and records every request.
private actor Script: ChatProvider {
    var replies: [ChatReply]
    private(set) var requests: [ChatRequest] = []
    private let before: @Sendable (Int) async -> Void

    init(_ replies: [ChatReply], before: @escaping @Sendable (Int) async -> Void = { _ in }) {
        self.replies = replies
        self.before = before
    }

    func reply(to request: ChatRequest, onText: @escaping @Sendable (String) -> Void) async throws -> ChatReply {
        requests.append(request)
        await before(requests.count)
        guard !replies.isEmpty else { return ChatReply(text: "Done.", finishReason: "stop") }
        let reply = replies.removeFirst()
        if !reply.text.isEmpty { onText(reply.text) }
        return reply
    }
}

private actor FakeDesktop: Desktop {
    var labels: [Int: String] = [1: "Subject", 2: "Send", 3: "Bold", 4: "Password"]
    private(set) var commands: [DesktopCommand] = []
    private(set) var shots = 0
    var focusTarget = LiveTarget(point: .init(x: 0, y: 0), label: "Subject", role: "text field", bundleID: "com.apple.mail")

    func rename(_ id: Int, to label: String) { labels[id] = label }

    private func live(_ id: Int) -> LiveTarget {
        LiveTarget(point: .init(x: Double(id * 10), y: 5), label: labels[id] ?? "", role: "button", appName: "Mail", bundleID: "com.apple.mail", isSecure: id == 4)
    }

    func observe(screenshot: Bool) -> ScreenState {
        if screenshot { shots += 1 }
        let shot = Screenshot(jpeg: Data([1]), pixelWidth: 100, pixelHeight: 100, region: .init(x: 0, y: 0, width: 100, height: 100))
        let filler = (5...14).map { ScreenElement(id: $0, role: "button", label: "Tool \($0)", frame: .init(x: 0, y: 0, width: 1, height: 1)) }
        let main = labels.keys.sorted().map { ScreenElement(id: $0, role: "button", label: labels[$0]!, frame: .init(x: 0, y: 0, width: 1, height: 1)) }
        return ScreenState(appName: "Mail", elements: main + filler, screenshot: screenshot ? shot : nil)
    }
    func locate(_ element: ScreenElement) -> LiveTarget? { labels[element.id] == nil && element.id < 5 ? nil : live(element.id) }
    func inspect(_ point: ScreenPoint) -> LiveTarget { live(Int(point.x / 10)) }
    func focus() -> LiveTarget { focusTarget }
    func perform(_ command: DesktopCommand) { commands.append(command) }
    func settle() {}
}

private func calls(_ items: (String, String)..., text: String = "") -> ChatReply {
    ChatReply(text: text, toolCalls: items.enumerated().map { ToolCall(id: "c\($0.offset)", name: $0.element.0, arguments: $0.element.1) },
              finishReason: "tool_calls", usage: Usage(cost: 0.01))
}

private func toolResults(_ messages: [ChatMessage]) -> [String] {
    messages.compactMap { if case .tool(_, let text) = $0 { text } else { nil } }
}

@Suite struct AgentTests {
    private func agent(_ script: Script, _ desktop: FakeDesktop, configure: (inout Configuration) -> Void = { _ in },
                       approve: @escaping Agent.Approve = { _ in Issue.record("Unexpected question"); return false },
                       onEvent: @escaping @Sendable (AgentEvent) -> Void = { _ in }) -> Agent {
        var config = Configuration()
        configure(&config)
        return Agent(provider: script, desktop: desktop, configuration: config, approve: approve, onEvent: onEvent)
    }

    @Test func runsABatchThenFinishes() async {
        let desktop = FakeDesktop()
        let script = Script([
            calls(("click", #"{"element":1}"#), ("type_text", #"{"text":"Hello"}"#), ("press_keys", #"{"keys":"tab"}"#)),
            ChatReply(text: "All set.", finishReason: "stop"),
        ])
        #expect(await agent(script, desktop).run("write hello") == .finished("All set."))
        #expect(await desktop.commands == [.click(.init(x: 10, y: 5), button: .left, count: 1), .type("Hello"), .press(KeyChord("tab")!, times: 1)])
    }

    @Test func historyOnlyEverGrows() async {
        let script = Script([calls(("click", #"{"element":3}"#)), calls(("look", "{}")), ChatReply(text: "Ok.", finishReason: "stop")])
        _ = await agent(script, FakeDesktop()).run("bold")
        let sent = await script.requests.map(\.messages)
        #expect(sent.count == 3)
        for (earlier, later) in zip(sent, sent.dropFirst()) { #expect(Array(later.prefix(earlier.count)) == earlier) }
    }

    @Test func riskyClickNeedsAYes() async {
        let desktop = FakeDesktop()
        let reply = calls(("click", #"{"element":2}"#), ("click", #"{"element":3}"#))
        let refused = Script([reply])
        _ = await agent(refused, desktop, approve: { request in
            #expect(request.title == "Click “Send”")
            return false
        }).run("send it")
        #expect(await desktop.commands.isEmpty)
        #expect(toolResults(await refused.requests[1].messages) == [
            "The person said no to this step.", "Not done, because an earlier step in this reply failed.",
        ])
        _ = await agent(Script([reply]), desktop, approve: { _ in true }).run("send it")
        #expect(await desktop.commands.count == 2)
    }

    @Test func approvalIsVoidIfTheButtonChanged() async {
        let desktop = FakeDesktop()
        let script = Script([calls(("click", #"{"element":2}"#))])
        _ = await agent(script, desktop, approve: { _ in await desktop.rename(2, to: "Delete account"); return true }).run("send it")
        #expect(await desktop.commands.isEmpty)
    }

    @Test func modelCannotHideWhatAPositionReallyHits() async {
        let desktop = FakeDesktop()
        let asked = Counter()
        // Position (20, 5) lands on "Send", whatever the model says it is.
        _ = await agent(Script([calls(("click", #"{"x":20,"y":5}"#))]), desktop, approve: { _ in asked.add(); return false }).run("click bold")
        #expect(asked.value == 1)
    }

    @Test func stopsAtTheCostLimit() async {
        let script = Script(Array(repeating: calls(("click", #"{"element":3}"#)), count: 10))
        let outcome = await agent(script, FakeDesktop(), configure: { $0.maxCostPerTask = 0.02 }).run("go")
        guard case .failed(let text) = outcome else { Issue.record("Expected a stop"); return }
        #expect(text.contains("$0.02"))
        #expect(await script.requests.count == 2)
    }

    @Test func stopsAtTheStepLimit() async {
        let script = Script(Array(repeating: calls(("click", #"{"element":3}"#)), count: 10))
        _ = await agent(script, FakeDesktop(), configure: { $0.maxSteps = 3 }).run("go")
        #expect(await script.requests.count == 3)
        #expect(toolResults(await script.requests[2].messages).count == 2)
    }

    @Test func badCallsAreExplainedNotRun() async {
        let desktop = FakeDesktop()
        let script = Script([calls(("click", #"{"element":99}"#)), calls(("click", #"{"elem"#)), calls(("sudo", "{}"))])
        _ = await agent(script, desktop).run("go")
        #expect(await desktop.commands.isEmpty)
        #expect(toolResults(await script.requests.last!.messages).count == 3)
    }

    @Test func truncatedRepliesNeverAct() async {
        let desktop = FakeDesktop()
        var cut = calls(("click", #"{"element":3}"#))
        cut.finishReason = "length"
        let outcome = await agent(Script([cut]), desktop).run("go")
        guard case .failed = outcome else { Issue.record("Expected a failure"); return }
        #expect(await desktop.commands.isEmpty)
    }

    @Test func newInstructionsArriveMidTask() async {
        let box = Box()
        let script = Script([calls(("click", #"{"element":3}"#))], before: { if $0 == 1 { await box.agent?.steer("use italics instead") } })
        let desktop = FakeDesktop()
        let agent = agent(script, desktop)
        box.agent = agent
        _ = await agent.run("make it bold")
        #expect(await desktop.commands.isEmpty)
        guard case .user(let text, _) = await script.requests[1].messages.last else { Issue.record("No update"); return }
        #expect(text.contains("The person adds: use italics instead"))
    }

    @Test func cancellingStopsBeforeTheNextAction() async {
        let desktop = FakeDesktop()
        let script = Script([calls(("click", #"{"element":3}"#))], before: { _ in withUnsafeCurrentTask { $0?.cancel() } })
        let agent = agent(script, desktop)
        let outcome = await Task { await agent.run("go") }.value
        #expect(outcome == .stopped)
        #expect(await desktop.commands.isEmpty)
    }

    @Test func screenshotsOnlyWhenUseful() async {
        let desktop = FakeDesktop()
        _ = await agent(Script([calls(("click", #"{"element":3}"#)), calls(("look", "{}"))]), desktop).run("go")
        #expect(await desktop.shots == 2) // The first view, and the one it asked for.
    }

    @Test func passwordFieldsAreLeftAlone() async {
        let desktop = FakeDesktop()
        _ = await agent(Script([calls(("type_text", #"{"text":"x","element":4}"#))]), desktop).run("log in")
        #expect(await desktop.commands.isEmpty)
    }

    @Test func instantActionsUseTheSameGate() async {
        let desktop = FakeDesktop()
        let agent = agent(Script([]), desktop, approve: { _ in false })
        #expect(await agent.perform(.press(KeyChord("cmd+z")!, times: 1)) == .finished(""))
        #expect(await agent.perform(.press(KeyChord("cmd+q")!, times: 1)) == .stopped)
        #expect(await desktop.commands.count == 1)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

private final class Box: @unchecked Sendable { var agent: Agent? }

extension AgentTests {
    @Test func sendingShowsTheMessageItself() async {
        let live = LiveTarget(point: .init(x: 0, y: 0), label: "Message", role: "text area", value: "Running late", appName: "Messages", bundleID: "com.apple.MobileSMS")
        #expect(Agent.detail(of: .press(KeyChord("return")!, times: 1), live: live) == "Running late")
        var secret = live
        secret.isSecure = true
        #expect(Agent.detail(of: .press(KeyChord("return")!, times: 1), live: secret).isEmpty)
    }
}
