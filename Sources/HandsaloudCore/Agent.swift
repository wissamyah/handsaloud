import Foundation

public struct ApprovalRequest: Equatable, Sendable {
    /// What is about to happen, such as "Click “Send”".
    public var title: String
    public var reason: String
    /// The exact text or address involved, when there is one.
    public var detail: String
    public var point: ScreenPoint?

    public init(title: String, reason: String, detail: String = "", point: ScreenPoint? = nil) {
        self.title = title
        self.reason = reason
        self.detail = detail
        self.point = point
    }
}

public enum AgentEvent: Equatable, Sendable {
    case thinking
    /// A piece of the reply, as it streams in.
    case text(String)
    case replyEnded
    /// About to act. `point` is where, when the action has a place.
    case acting(id: UUID, summary: String, point: ScreenPoint?)
    case acted(id: UUID, error: String?)
    case marked(MarkKind, ScreenPoint, frame: ScreenRect?, note: String)
    case usage(Usage)
    /// Something was saved in memory or the schedule.
    case kept(String)
    /// It works in front now, with the pointer.
    case cameForward
    /// Waiting for the screen to change.
    case watching
    /// How long the parts of one step took, to find out what is slow.
    case timed(StepTime)
}

public struct StepTime: Equatable, Sendable {
    /// Until the model began to answer, and until it had finished.
    public var firstAnswer = Duration.zero, reply = Duration.zero
    public var actions = Duration.zero, settling = Duration.zero, looking = Duration.zero
}

public enum Outcome: Equatable, Sendable {
    case finished(String)
    case stopped
    case failed(String)
}

/// Runs one request at a time: look, think, act, look again.
public actor Agent {
    public typealias Approve = @Sendable (ApprovalRequest) async -> Bool

    private let provider: any ChatProvider
    private let desktop: any Desktop
    private let configuration: Configuration
    private let approve: Approve
    private let onEvent: @Sendable (AgentEvent) -> Void
    private var space: CoordinateSpace
    /// The quick model is at work. A task moves to the main model once, and never back.
    private var isQuick: Bool
    /// Waiting for a change on the screen, which ends when the person speaks.
    private var watching: Task<Bool, Never>?
    /// Steps of the quick model that went wrong.
    private var stumbles = 0
    private let gate: SafetyGate
    private let source: RequestSource
    private let helper: (any Helper)?
    private var scope: WorkScope
    /// What the person really said, which decides what may be remembered without asking.
    private var said: [String] = []

    private var steering: [String] = []
    private var recap: [Exchange] = []
    private var observation = ScreenState()
    /// Screenshots can be older than the list, so positions are read against the latest one that was sent.
    private var latestShot: Screenshot?
    private(set) var messages: [ChatMessage] = []

    public init(
        provider: any ChatProvider, desktop: any Desktop, configuration: Configuration, recap: [Exchange] = [],
        scope: WorkScope? = nil, source: RequestSource = .person, helper: (any Helper)? = nil,
        approve: @escaping Approve, onEvent: @escaping @Sendable (AgentEvent) -> Void
    ) {
        self.provider = provider
        self.desktop = desktop
        self.configuration = configuration
        self.recap = Array(recap.suffix(4))
        self.approve = approve
        self.onEvent = onEvent
        isQuick = !configuration.quickModel.isEmpty && configuration.quickModel != configuration.model
        space = CoordinateSpace(model: isQuick ? configuration.quickModel : configuration.model)
        self.source = source
        let scope = scope ?? WorkScope(configuration)
        self.scope = scope
        // Private mode shares nothing but the one app. Other programs get no say in what is kept.
        if case .tool = source { self.helper = nil } else { self.helper = scope.onlyApp == nil ? helper : nil }
        gate = SafetyGate(mode: configuration.mode, onlyApp: scope.onlyApp)
        if source == .person { said = self.recap.filter(\.isOwnWords).map(\.request) }
    }

    /// Adds an instruction while a request is running. It is read after the current step.
    /// - Parameter isOwnWords: false when it was overheard, so it may not have been the person.
    public func steer(_ text: String, isOwnWords: Bool = true) {
        steering.append(text)
        if isOwnWords { said.append(text) }
        watching?.cancel()
    }

    /// Runs a command that needs no model, through the same safety gate.
    public func perform(_ action: Action) async -> Outcome {
        await guarded {
            try await desktop.begin(scope)
            let result = try await execute(action)
            if result.wasDeclined { return .stopped }
            return result.isError ? .failed(result.text) : .finished("")
        }
    }

    /// - Parameter prepared: a view of the screen captured while the person was still talking.
    public func run(_ request: String, prepared: ScreenState? = nil, conversation: Conversation = .none) async -> Outcome {
        await guarded {
            if source == .person, conversation != .overheard { said.append(request) }
            try await desktop.begin(scope)
            return try await loop(request, prepared: prepared, conversation: conversation)
        }
    }

    /// Repeats a task the person taught. Needs no model while everything is where it was.
    /// - Parameter changes: what should be different this time, which only the model can work out.
    public func replay(_ routine: Routine, changes: String = "") async -> Outcome {
        await guarded {
            try await desktop.begin(scope)
            if !changes.isEmpty { return try await handOver(routine, from: 0, changes: changes) }
            onEvent(.thinking)
            switch try await play(routine) {
            case .done: return .finished("Done with \(routine.name).")
            case .declined: return .stopped
            case .lost(let index): return try await handOver(routine, from: index, changes: "")
            }
        }
    }

    private func guarded(_ work: () async throws -> Outcome) async -> Outcome {
        let outcome = await outcome(of: work)
        await desktop.end()
        return outcome
    }

    private func outcome(of work: () async throws -> Outcome) async -> Outcome {
        do {
            return try await work()
        } catch is CancellationError {
            return .stopped
        } catch let error as URLError where error.code == .cancelled {
            return .stopped
        } catch let error as URLError {
            return .failed(error.code == .notConnectedToInternet
                ? "You are offline. Connect to the internet, then try again."
                : "Could not reach the model. \(error.localizedDescription)")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func loop(_ request: String, prepared: ScreenState?, conversation: Conversation) async throws -> Outcome {
        onEvent(.thinking)
        if let prepared { observation = prepared }
        else { observation = try await desktop.observe(screenshot: configuration.vision != .demand) }
        latestShot = observation.screenshot

        messages = [
            .system(Prompt.system(mode: configuration.mode, scope: scope, hasLibrary: helper != nil)),
            .user(text: Prompt.task(request, recap: scope.onlyApp == nil ? recap : [], observation: observation.description(space: space), now: .now,
                                    conversation: conversation, source: source, library: await helper?.context(for: request)),
                  jpegs: observation.pictures),
        ]
        let sessionID = UUID().uuidString
        // Kept for the whole task, also after coming forward, so the prompt cache stays warm.
        let startScope = scope
        var total = Usage()
        var history: [ToolCall] = []
        var nudged = false
        var quickSteps = 0

        for _ in 0..<configuration.maxSteps {
            try Task.checkCancellation()
            if configuration.maxCostPerTask > 0, total.cost >= configuration.maxCostPerTask {
                return .failed("Stopped at your limit of \(Self.dollars(configuration.maxCostPerTask)) for one task. Say \"continue\" to keep going.")
            }
            let tools = Toolbox.definitions(for: configuration.mode, scope: startScope, hasLibrary: helper != nil, isQuick: isQuick)
            let chat = ChatRequest(configuration: configuration, messages: messages, tools: tools, sessionID: sessionID, isQuick: isQuick)
            var time = StepTime()
            let clock = ContinuousClock(), asked = clock.now, first = FirstAnswer()
            let reply: ChatReply
            do { reply = try await provider.reply(to: chat) { [onEvent] in first.note(); onEvent(.text($0)) } }
            // The quick model is only a shortcut, so its problems are not yours.
            catch let error as OpenRouterError where isQuick && first.at == nil && ![.badKey, .noCredit].contains(error.kind) { switchModel(); continue }
            time.reply = clock.now - asked
            time.firstAnswer = first.at.map { $0 - asked } ?? time.reply
            onEvent(.replyEnded)
            total = total + reply.usage
            onEvent(.usage(total))
            try Task.checkCancellation()

            if isQuick {
                quickSteps += 1
                if ["length", "content_filter", "error"].contains(reply.finishReason) || (reply.toolCalls.isEmpty && reply.text.isEmpty) { switchModel(); continue }
            }
            switch reply.finishReason {
            case "length": return .failed("The model's reply was cut off. Try a smaller request.")
            case "content_filter": return .failed("The model declined this request.")
            case "error": return .failed("The model stopped unexpectedly. Try again.")
            default: break
            }

            // Append only. Earlier messages are never edited, see docs/PLAN.md.
            messages.append(reply.message)
            if reply.toolCalls.isEmpty {
                onEvent(.timed(time))
                if !steering.isEmpty {
                    messages.append(.user(text: takeSteering()))
                    continue
                }
                let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty, !nudged {
                    nudged = true
                    messages.append(.user(text: "Your reply was empty. Continue, or say what happened."))
                    continue
                }
                return .finished(text.isEmpty ? "Done." : text)
            }

            var mark = clock.now
            let (wantsLook, usedPosition) = try await runBatch(reply.toolCalls, history: &history)
            time.actions = clock.now - mark
            // Before the next look, because models count positions in different ways.
            if isQuick, stumbles >= Self.mostStumbles || quickSteps >= Self.mostQuickSteps { switchModel() }
            mark = clock.now
            await desktop.settle()
            time.settling = clock.now - mark
            mark = clock.now
            try Task.checkCancellation()

            observation = try await desktop.observe(screenshot: [.always, .live].contains(configuration.vision) || wantsLook)
            if configuration.vision == .auto, observation.screenshot == nil, usedPosition || observation.isThin {
                observation = try await desktop.observe(screenshot: true)
            }
            time.looking = clock.now - mark
            onEvent(.timed(time))
            if let shot = observation.screenshot { latestShot = shot }
            var update = observation.description(space: space)
            if !steering.isEmpty { update += "\n\n" + takeSteering() }
            messages.append(.user(text: update, jpegs: observation.pictures))
            onEvent(.thinking)
        }
        return .failed("Stopped after \(configuration.maxSteps) steps. Say \"continue\" to keep going.")
    }

    /// Two mistakes or a long task mean that it needs more care.
    private static let mostStumbles = 2, mostQuickSteps = 8

    private func switchModel() {
        guard isQuick else { return }
        isQuick = false
        let before = space
        space = CoordinateSpace(model: configuration.model)
        messages = messages.map(\.withoutReasoning)
        // Nothing new will be looked at before the next question, so the positions are written again.
        if before != space, case .user = messages.last { messages.append(.user(text: observation.description(space: space))) }
    }

    private func takeSteering() -> String {
        defer { steering = [] }
        return "The person adds: " + steering.joined(separator: " ")
    }

    /// Runs calls in order and stops at the first problem. Every call still gets an answer.
    private func runBatch(_ calls: [ToolCall], history: inout [ToolCall]) async throws -> (look: Bool, position: Bool) {
        var wantsLook = false
        var usedPosition = false
        var halted = false
        for call in calls {
            if halted || !steering.isEmpty {
                messages.append(.tool(callID: call.id, content: halted
                    ? "Not done, because an earlier step in this reply failed."
                    : "Not done, because the person spoke. Read what they added."))
                continue
            }
            let result: StepResult
            do {
                let action = try Toolbox.action(from: call)
                if action == .look { wantsLook = true }
                if action == .handOver { stumbles = Self.mostStumbles }
                if case .watch = action, configuration.vision != .demand { wantsLook = true }
                usedPosition = usedPosition || action.usesPosition
                result = try await execute(action)
            } catch let error as InvalidAction {
                result = StepResult(text: error.reason, isError: true)
            }
            var text = result.text
            history.append(call)
            if history.suffix(3).count == 3, Set(history.suffix(3).map { $0.name + $0.arguments }).count == 1 {
                text += " You have now done exactly this three times. Try another way, or ask the person."
                stumbles = Self.mostStumbles
            }
            messages.append(.tool(callID: call.id, content: text))
            halted = result.isError
            if result.isError, !result.wasDeclined { stumbles += 1 }
        }
        return (wantsLook, usedPosition)
    }

    struct StepResult { var text: String; var isError = false; var wasDeclined = false }

    private func execute(_ action: Action) async throws -> StepResult {
        try Task.checkCancellation()
        var first: Located
        var second: Located?
        do {
            switch action {
            case .click(let target, _, _), .mark(_, let target, _): first = try await place(target)
            case .drag(let from, let to):
                first = try await place(from)
                second = try await place(to)
            case .type(_, let target?, _), .scroll(_, _, let target?): first = try await place(target)
            case .type, .press, .menu: first = Located(live: await desktop.focus(), hasPlace: false)
            default: first = Located(live: nil, hasPlace: false)
            }
        } catch let error as DesktopError {
            return StepResult(text: error.message, isError: true)
        }

        let summary = Self.summary(of: action, live: first.live)
        let point = first.hasPlace ? first.live?.point : nil
        if let refusal = await outsideScope(action) { return StepResult(text: refusal, isError: true) }

        if action == .handOver { return StepResult(text: "Carry on from here.") }

        if case .mark(let kind, _, let note) = action, let live = first.live {
            onEvent(.marked(kind, live.point, frame: live.frame, note: note))
            return StepResult(text: "Shown on screen.")
        }

        switch gate.verdict(for: action, target: first.live, destination: second?.live, isGrounded: isGrounded(action)) {
        case .allow: break
        case .refuse(let reason): return StepResult(text: reason, isError: true)
        case .ask(let reason):
            let request = ApprovalRequest(title: summary, reason: reason, detail: Self.detail(of: action, live: first.live), point: point)
            guard await approve(request) else {
                try Task.checkCancellation()
                return StepResult(text: "The person said no to this step.", isError: true, wasDeclined: true)
            }
            try Task.checkCancellation()
            // The screen may have changed while the question was open.
            guard let now = await again(first, for: action) else { return Self.changed }
            first = now
            if let end = second {
                guard let now = await again(end, for: action) else { return Self.changed }
                second = now
            }
        }

        if let answer = try await keep(action) { return answer }

        let id = UUID()
        // In the background nothing moves on your screen, so there is nowhere to point.
        onEvent(.acting(id: id, summary: summary, point: scope.place == .front ? point : nil))
        do {
            try await carryOut(action, at: first.live?.point, to: second?.live?.point)
            onEvent(.acted(id: id, error: nil))
            return StepResult(text: "Done.")
        } catch let error as DesktopError {
            onEvent(.acted(id: id, error: error.message))
            return StepResult(text: error.message, isError: true)
        }
    }

    private static let changed = StepResult(text: "The screen changed while waiting for the answer. Check it and try again.", isError: true)

    /// Looks a second time, after a question. Nil when it is no longer what was asked about.
    /// The new position counts, because a list may have moved in the meantime.
    private func again(_ before: Located, for action: Action) async -> Located? {
        guard let old = before.live, action.dependsOnPlace else { return before }
        let now: LiveTarget? = if let element = before.element { await desktop.locate(element) }
            else if before.hasPlace { await desktop.inspect(old.point) } else { await desktop.focus() }
        guard let now, now.bundleID == old.bundleID, now.isSecure == old.isSecure else { return nil }
        // A menu command belongs to the app, whichever field has the cursor.
        if case .menu = action {} else if now.label != old.label { return nil }
        // Return sends what is written now, which may be another draft than the one you said yes to.
        if case .press(let chord, _) = action, chord.key == "return", now.value != old.value { return nil }
        var result = before
        result.live = now
        return result
    }

    private struct Located { var live: LiveTarget?; var hasPlace = true; var element: ScreenElement? }

    private func place(_ target: Target) async throws -> Located {
        switch target {
        case .element(let id):
            guard let element = observation.element(id) else {
                throw DesktopError("There is no control numbered \(id) in the latest screen list.")
            }
            guard let live = await desktop.locate(element) else {
                throw DesktopError("Control \(id) is gone or covered by another window. Look at the new screen list.")
            }
            return Located(live: live, element: element)
        case .position(let x, let y):
            guard let shot = latestShot else { throw DesktopError("There is no screenshot yet. Call look first.") }
            guard let point = space.screenPoint(x: x, y: y, in: shot) else {
                throw DesktopError("That position is outside the screenshot.")
            }
            return Located(live: await desktop.inspect(point))
        }
    }

    private func carryOut(_ action: Action, at point: ScreenPoint?, to end: ScreenPoint?) async throws {
        switch action {
        case .click(_, let button, let count):
            try await desktop.perform(.click(point!, button: button, count: count))
        case .drag:
            try await desktop.perform(.drag(from: point!, to: end!))
        case .type(let text, let target, let submit):
            if target != nil { try await desktop.perform(.click(point!, button: .left, count: 1)) }
            // The click may have moved focus somewhere the first check did not see.
            let field = await desktop.focus()
            if field.isSecure { throw DesktopError("That is a password field. Ask the user to fill it in.") }
            if let only = scope.onlyApp, field.bundleID != only { throw DesktopError("Another app has the keyboard now, and private mode is on.") }
            try await desktop.perform(.type(text))
            if submit { try await desktop.perform(.press(KeyChord(key: "return"), times: 1)) }
        case .press(let chord, let times): try await desktop.perform(.press(chord, times: times))
        case .scroll(let direction, let amount, _): try await desktop.perform(.scroll(direction, amount: amount, at: point))
        case .menu(let path): try await desktop.perform(.menu(path))
        case .openApp(let name): try await desktop.perform(.openApp(name))
        case .showDesktop: try await desktop.perform(.showDesktop)
        case .openURL(let url, let app): try await desktop.perform(.openURL(url, app: app))
        case .wait(let seconds): try await Task.sleep(for: .seconds(seconds))
        case .comeForward:
            guard scope.place == .background else { return }
            try await desktop.perform(.comeForward)
            scope.place = .front
            onEvent(.cameForward)
            try await desktop.begin(scope)
        case .look, .mark, .watch, .handOver, .remember, .forget, .schedule, .unschedule, .runTask: break
        }
    }

    /// Checks that need the desktop, before anyone is asked.
    private func outsideScope(_ action: Action) async -> String? {
        if scope.place == .background, case .drag = action { return "Dragging needs the pointer, so it cannot be done in the background. Find another way, or use come_forward." }
        let wanted: String? = switch action { case .openApp(let name): name; case .openURL(_, let app): app; default: nil }
        guard let wanted else { return nil }
        // "Keychain" also finds Keychain Access, so what counts is the app that would open.
        let id = await desktop.bundleID(ofApp: wanted)
        if let id, SafetyGate.isProtected(bundleID: id) { return "\(ScreenState.clean(wanted, 60)) holds passwords, so Handsaloud stays out of it." }
        guard let only = scope.onlyApp, case .openApp = action else { return nil }
        return id == only ? nil : "Private mode is on. Only the chosen app may be used."
    }

    // MARK: Memory, schedules and taught tasks

    private func isGrounded(_ action: Action) -> Bool {
        switch action {
        case .remember(let text, _): Words.isGrounded(text, in: said)
        case .forget(let text), .unschedule(let text): Words.asksToForget(text, in: said)
        default: false
        }
    }

    /// Carries out what happens inside Handsaloud. Nil for everything else.
    private func keep(_ action: Action) async throws -> StepResult? {
        if case .watch(let seconds) = action {
            onEvent(.watching)
            let watch = Task { [desktop] in await desktop.watch(for: seconds) }
            watching = watch
            defer { watching = nil }
            let changed = await withTaskCancellationHandler { await watch.value } onCancel: { watch.cancel() }
            if !steering.isEmpty { return StepResult(text: "Stopped watching, because the person spoke.") }
            return StepResult(text: changed ? "Something changed." : "Nothing changed in \(Int(seconds)) seconds.")
        }
        switch action {
        case .remember, .forget, .schedule, .unschedule, .runTask: break
        default: return nil
        }
        guard let helper else { return StepResult(text: "That is not available here.", isError: true) }
        switch action {
        case .remember(let text, let kind):
            switch await helper.remember(text, kind: kind) {
            case .saved: onEvent(.kept("Remembered: \(ScreenState.clean(text, 120))")); return StepResult(text: "Remembered.")
            case .known: return StepResult(text: "You already knew that.")
            case .secret: return StepResult(text: "Passwords, codes and card numbers are never remembered.", isError: true)
            case .off: return StepResult(text: "Memory is turned off in Settings.", isError: true)
            case .empty: return StepResult(text: "There was nothing to remember.", isError: true)
            case .full: return StepResult(text: "Memory is full. The person can delete notes in the Handsaloud window.", isError: true)
            }
        case .forget(let text):
            let gone = await helper.forget(text)
            if !gone.isEmpty { onEvent(.kept("Forgot: " + gone.joined(separator: "; "))) }
            return StepResult(text: gone.isEmpty ? "Nothing was remembered about that." : "Forgotten: " + gone.joined(separator: "; "))
        case .schedule(let draft):
            guard let next = await helper.schedule(draft) else { return StepResult(text: "It could not be scheduled. The time may have passed, or there are too many schedules.", isError: true) }
            onEvent(.kept("Scheduled “\(draft.title)”: \(draft.rule.description())"))
            return StepResult(text: "Scheduled. It runs next on \(next.formatted(date: .complete, time: .shortened)), while the Mac is on and unlocked and Handsaloud is running.")
        case .unschedule(let text):
            let gone = await helper.unschedule(text)
            if !gone.isEmpty { onEvent(.kept("No longer scheduled: " + gone.joined(separator: "; "))) }
            return StepResult(text: gone.isEmpty ? "Nothing like that is scheduled." : "Deleted: " + gone.joined(separator: "; "))
        case .runTask(let name):
            guard let routine = await helper.routine(named: name) else { return StepResult(text: "They have not taught a task called \"\(ScreenState.clean(name, 60))\".", isError: true) }
            switch try await play(routine) {
            case .done: return StepResult(text: "Every step was done. Check the result on the screen.")
            case .declined: return StepResult(text: "The person said no to a step, so the task stopped there.", isError: true, wasDeclined: true)
            case .lost(let index): return StepResult(text: "The screen was different from when it was taught. " + Self.guide(routine, from: index), isError: true)
            }
        default: return nil
        }
    }

    private enum Played { case done, declined, lost(at: Int) }

    /// Runs the steps one by one, each through the same checks as everything else.
    private func play(_ routine: Routine) async throws -> Played {
        for (index, step) in routine.steps.enumerated() {
            try Task.checkCancellation()
            // Anything said on the way is a change of plan, which needs the model.
            if !steering.isEmpty { return .lost(at: index) }
            if case .secret = step.kind {
                let request = ApprovalRequest(title: "Type this part yourself", reason: "It was private, so it was not recorded. Choose Allow when you have typed it.")
                guard await approve(request) else { try Task.checkCancellation(); return .declined }
                continue
            }
            guard let action = try await find(step) else { return .lost(at: index) }
            let result = try await execute(action)
            if result.wasDeclined { return .declined }
            if result.isError { return .lost(at: index) }
            await desktop.settle()
        }
        return .done
    }

    /// The action for a step on the screen as it is now. Waits a little, because things may still be loading.
    private func find(_ step: RoutineStep) async throws -> Action? {
        switch step.kind {
        case .open: return .openApp(step.app)
        case .secret: return nil
        case .type(let text): return await isIn(step) ? .type(text: text, into: nil, submit: false) : nil
        case .menu(let path): return await isIn(step) ? .menu(path: path) : nil
        case .press(let keys):
            guard let chord = KeyChord(keys), await isIn(step) else { return nil }
            return .press(chord, times: 1)
        case .scroll(let direction, let amount):
            return ScrollDirection(rawValue: direction).map { .scroll($0, amount: min(max(amount, 1), 20), at: nil) }
        case .click(let label, let role, let button, let count, let x, let y):
            for attempt in 0..<4 {
                if attempt > 0 { try await Task.sleep(for: .milliseconds(350)) }
                observation = try await desktop.observe(screenshot: false)
                if observation.bundleID == step.bundleID, let element = Routine.find(label: label, role: role, x: x, y: y, in: observation) {
                    return .click(.element(element.id), button: MouseButton(rawValue: button) ?? .left, count: min(max(count, 1), 3))
                }
            }
            return nil
        }
    }

    /// Typing must never land in another app than the one it was taught in.
    private func isIn(_ step: RoutineStep) async -> Bool { await desktop.focus().bundleID == step.bundleID }

    private func handOver(_ routine: Routine, from index: Int, changes: String) async throws -> Outcome {
        guard configuration.isReady else { return .failed("“\(ScreenState.clean(routine.name, 60))” has changed since you taught it. Add your OpenRouter key so the model can work it out, or teach it again.") }
        var request = "Do the task they taught you, called \"\(ScreenState.clean(routine.name, 60))\". " + Self.guide(routine, from: index)
        if !changes.isEmpty { request += "\nThis time they add: \(changes). Adapt the steps to that." }
        return try await loop(request, prepared: nil, conversation: .none)
    }

    static func guide(_ routine: Routine, from index: Int) -> String {
        func list(_ steps: ArraySlice<RoutineStep>) -> String { steps.map { "\($0.description) (in \(ScreenState.clean($0.app, 40)))" }.joined(separator: "; ") }
        let done = routine.steps[..<index], left = routine.steps[index...]
        return (done.isEmpty ? "" : "Already done: \(list(done)). ") + "Still to do, as they showed it: \(list(left)). Reach the same result, even if the screen looks different now."
    }

    // MARK: Words for the user

    static func summary(of action: Action, live: LiveTarget?) -> String {
        let name = live.map { ScreenState.clean($0.label, 60) }.flatMap { $0.isEmpty ? nil : "“\($0)”" }
        switch action {
        case .click(_, let button, let count):
            let verb = button == .right ? "Right-click" : count == 2 ? "Double-click" : "Click"
            return "\(verb) \(name ?? "here")"
        case .drag: return "Drag \(name ?? "this")"
        case .type(let text, let target, _):
            return "Type “\(ScreenState.clean(text, 48))”" + (target != nil ? name.map { " in \($0)" } ?? "" : "")
        case .press(let chord, let times): return "Press \(chord.description)" + (times > 1 ? " \(times) times" : "")
        case .scroll(let direction, _, _): return "Scroll \(direction.rawValue)"
        case .menu(let path): return "Choose " + path.joined(separator: ", ")
        case .openApp(let app): return "Open \(app)"
        case .openURL(let url, _): return "Open \(url.host() ?? "a website")"
        case .mark: return "Point at \(name ?? "this")"
        case .look: return "Look at the screen"
        case .wait: return "Wait for the screen"
        case .watch: return "Watch the screen"
        case .remember: return "Remember this"
        case .forget: return "Forget this"
        case .schedule(let draft): return "Schedule “\(draft.title)”"
        case .unschedule: return "Delete this schedule"
        case .runTask(let name): return "Do “\(ScreenState.clean(name, 60))”"
        case .comeForward: return "Come to the front"
        case .showDesktop: return "Show the desktop"
        case .handOver: return "Think it over"
        }
    }

    static func detail(of action: Action, live: LiveTarget?) -> String {
        switch action {
        case .type(let text, _, let submit): text + (submit ? "\n(then press Return)" : "")
        case .openURL(let url, _): url.absoluteString
        case .remember(let text, _), .forget(let text), .unschedule(let text): text
        case .schedule(let draft): "\(draft.rule.description())\n\(draft.request)"
        // Show the message that is about to be sent.
        case .press(let chord, _) where chord.key == "return" && live?.isSecure != true: String((live?.value ?? "").prefix(600))
        default: ""
        }
    }

    static func dollars(_ amount: Double) -> String { String(format: "$%.2f", amount) }
}

private extension Action {
    var usesPosition: Bool {
        switch self {
        case .click(.position, _, _), .drag(.position, _), .drag(_, .position), .type(_, .position?, _),
             .scroll(_, _, .position?): true
        default: false
        }
    }

    /// Approval is tied to a control or field, so it must still be the same one afterwards.
    var dependsOnPlace: Bool {
        switch self {
        case .click, .type, .press, .drag, .menu: true
        default: false
        }
    }
}

/// When the first words arrived. They come from another thread.
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ContinuousClock.Instant?
    var at: ContinuousClock.Instant? { lock.withLock { stored } }
    func note() { lock.withLock { if stored == nil { stored = .now } } }
}
