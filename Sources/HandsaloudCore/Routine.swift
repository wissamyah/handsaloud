import Foundation

/// One thing you did while teaching a task.
public struct RoutineStep: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        case open
        /// The control by name and kind, so it is found again after it has moved.
        /// `x` and `y` are its place in the window from 0 to 1, for telling twins apart.
        case click(label: String, role: String, button: String, count: Int, x: Double, y: Double)
        case menu([String])
        case type(String)
        case press(String)
        case scroll(String, amount: Int)
        /// You typed in a password field. What you typed was never kept.
        case secret
    }

    public var id = UUID()
    public var kind: Kind
    public var app: String
    public var bundleID: String

    public init(kind: Kind, app: String, bundleID: String) {
        self.kind = kind
        self.app = app
        self.bundleID = bundleID
    }

    /// For you, and for the model when it has to take over.
    public var description: String {
        switch kind {
        case .open: "Open \(app)"
        case .click(let label, let role, let button, let count, _, _):
            (button == "right" ? "Right-click" : count == 2 ? "Double-click" : "Click") + (label.isEmpty ? " the \(role) without a name" : " “\(ScreenState.clean(label, 60))”")
        case .menu(let path): "Choose " + path.map { ScreenState.clean($0, 60) }.joined(separator: " > ")
        case .type(let text): "Type “\(ScreenState.clean(text, 200))”"
        case .press(let keys): "Press \(KeyChord(keys)?.description ?? keys)"
        case .scroll(let direction, _): "Scroll \(direction)"
        case .secret: "You fill in the password"
        }
    }

    func isSame(as other: RoutineStep) -> Bool { kind == other.kind && bundleID == other.bundleID }
}

public struct Routine: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var steps: [RoutineStep]
    public var taught: Date
    public var lastRun: Date?

    public init(name: String, steps: [RoutineStep], taught: Date = .now) {
        self.name = name
        self.steps = steps
        self.taught = taught
    }
}

/// The tasks you taught, found by the name you gave them.
public struct RoutineBook: Codable, Equatable, Sendable {
    public private(set) var items: [Routine] = []
    static let most = 100

    public init() {}

    public mutating func save(_ routine: Routine) -> Bool {
        items.removeAll { Phrase.normalize($0.name) == Phrase.normalize(routine.name) }
        guard items.count < Self.most else { return false }
        items.append(routine)
        return true
    }
    public mutating func remove(_ id: Routine.ID) { items.removeAll { $0.id == id } }
    public mutating func removeStep(_ step: RoutineStep.ID, from id: Routine.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].steps.removeAll { $0.id == step }
    }
    public mutating func ran(_ id: Routine.ID, now: Date = .now) {
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].lastRun = now }
    }

    public func named(_ name: String) -> Routine? {
        let wanted = Phrase.normalize(name)
        return items.first { Phrase.normalize($0.name) == wanted }
    }

    /// "Do my weekly report" finds "weekly report". Anything after the name changes how it is done.
    public func match(_ speech: String) -> (routine: Routine, changes: String)? {
        var text = Phrase.normalize(speech)
        guard let lead = text.prefixMatch(of: #/(do|run|start|repeat|play|make) /#) else { return nil }
        text.removeSubrange(lead.range)
        for word in ["my ", "the ", "task ", "routine "] where text.hasPrefix(word) { text.removeFirst(word.count) }
        for routine in items.sorted(by: { $0.name.count > $1.name.count }) {
            var name = Phrase.normalize(routine.name)
            for word in ["my ", "the "] where name.hasPrefix(word) { name.removeFirst(word.count) }
            guard !name.isEmpty, text.hasPrefix(name) else { continue }
            let rest = text.dropFirst(name.count)
            guard rest.isEmpty || rest.hasPrefix(" ") else { continue }
            let changes = rest.trimmingCharacters(in: .whitespaces)
            return (routine, ["task", "routine", "again"].contains(changes) ? "" : changes)
        }
        return nil
    }
}

/// Turns what you do into steps, and leaves out what must not be kept.
public struct RoutineRecorder: Sendable {
    public enum Event: Equatable, Sendable {
        case click(LiveTarget, button: MouseButton, count: Int, window: ScreenRect?)
        case menu([String], LiveTarget)
        case text(String, LiveTarget)
        case key(KeyChord, LiveTarget)
        case scroll(ScrollDirection, amount: Int, LiveTarget)
    }

    public private(set) var steps: [RoutineStep] = []
    /// Something was left out, such as a password manager. Shown to you.
    public private(set) var leftOut = ""
    static let most = 200
    /// In private mode, nothing from other apps is kept.
    private let onlyApp: String?

    public init(onlyApp: String? = nil) { self.onlyApp = onlyApp }

    public var isFull: Bool { steps.count >= Self.most }

    public mutating func add(_ event: Event) {
        let target = switch event { case .click(let target, _, _, _), .menu(_, let target), .text(_, let target), .key(_, let target), .scroll(_, _, let target): target }
        guard !target.isOwn, !target.bundleID.isEmpty, !isFull else { return }
        if SafetyGate.isProtected(target) { leftOut = "\(target.appName) holds passwords, so it was left out."; return }
        if let onlyApp, target.bundleID != onlyApp { leftOut = "Private mode is on, so \(target.appName) was left out."; return }

        func step(_ kind: RoutineStep.Kind) -> RoutineStep { RoutineStep(kind: kind, app: target.appName, bundleID: target.bundleID) }
        if steps.last?.bundleID != target.bundleID { steps.append(step(.open)) }

        switch event {
        case .click(_, let button, let count, let window):
            let box = window ?? target.frame ?? ScreenRect(x: 0, y: 0, width: 1, height: 1)
            let click = step(.click(
                label: target.isSecure || Sensitive.isSecret(target.label) ? "" : ScreenState.clean(target.label, 120), role: target.role, button: button.rawValue, count: count,
                x: (target.point.x - box.x) / max(box.width, 1), y: (target.point.y - box.y) / max(box.height, 1)
            ))
            // The second half of a double click replaces the first.
            if count > 1, case .click(let label, _, _, let before, _, _)? = steps.last?.kind, before < count, label == target.label || label == ScreenState.clean(target.label, 120) { steps.removeLast() }
            steps.append(click)
            // While you type a password, macOS hides the keys from everyone, so the click is the sign.
            if target.isSecure { addSecret(step(.secret)) }
        case .menu(let path, _):
            steps.append(step(.menu(path)))
        case .text(let text, _):
            // The rest of something private is private too.
            if steps.last?.kind == .secret { return }
            if target.isSecure || Self.isPrivateField(target) { addSecret(step(.secret)); return }
            if SafetyGate.terminals.contains(target.bundleID) {
                addSecret(step(.secret), note: "What you type in \(target.appName) is not recorded, because it may be a password. You type it yourself each time.")
                return
            }
            if case .type(let before)? = steps.last?.kind { steps[steps.count - 1].kind = .type(String((before + text).prefix(20_000))) }
            else { steps.append(step(.type(text))) }
            dropSecrets()
        case .key(let chord, _):
            if target.isSecure, !["tab", "return", "escape"].contains(chord.key) { addSecret(step(.secret)); return }
            if chord.key == "delete", steps.last?.kind == .secret { return }
            // A corrected typing mistake is not part of the task.
            if chord.key == "delete", chord.modifiers.isEmpty, case .type(let before)? = steps.last?.kind {
                if before.count > 1 { steps[steps.count - 1].kind = .type(String(before.dropLast())) } else { steps.removeLast() }
                return
            }
            steps.append(step(.press(chord.text)))
        case .scroll(let direction, let amount, _):
            if case .scroll(let before, let total)? = steps.last?.kind, before == direction.rawValue {
                steps[steps.count - 1].kind = .scroll(before, amount: min(total + amount, 200))
            } else { steps.append(step(.scroll(direction.rawValue, amount: amount))) }
        }
    }

    /// A password can be typed in the open too, for example after "show password".
    private static func isPrivateField(_ target: LiveTarget) -> Bool {
        SafetyGate.matches(target.label, #"\b(password|passcode|passphrase|passwort|kennwort|contraseña|mot de passe|pin|cvv|cvc|security code|verification code|one[- ]time code|secret|api key|token)\b|كلمة (السر|المرور)"#)
    }

    private mutating func addSecret(_ step: RoutineStep, note: String = "Your password was not recorded. You fill it in yourself each time.") {
        leftOut = note
        if steps.last?.kind != .secret { steps.append(step) }
    }

    private mutating func dropSecrets() {
        guard let last = steps.last, case .type(let text) = last.kind, Sensitive.isSecret(text) else { return }
        steps[steps.count - 1].kind = .secret
        leftOut = "Something that looks like a password, a key or a card number was not recorded. You type it yourself each time."
    }
}

public extension KeyChord {
    /// The form that can be read back, such as "cmd+s".
    var text: String {
        let order: [(Modifier, String)] = [(.control, "ctrl"), (.option, "alt"), (.shift, "shift"), (.command, "cmd"), (.function, "fn")]
        return (order.filter { modifiers.contains($0.0) }.map(\.1) + [key]).joined(separator: "+")
    }

    /// The name of a key from its hardware code.
    static func name(of code: UInt16) -> String? { names[code] }
    private static let names: [UInt16: String] = Dictionary(keyCodes.filter { $0.key != "+" }.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
}

extension Routine {
    /// Finds the control a step was taught on. Nil when nothing has that name any more.
    static func find(label: String, role: String, x: Double, y: Double, in state: ScreenState) -> ScreenElement? {
        guard !label.isEmpty else { return nil }
        func key(_ text: String) -> String { ScreenState.clean(text, 120).lowercased() }
        let wanted = key(label)
        let named = state.elements.filter { key($0.label) == wanted && $0.isEnabled }
        let candidates = named.contains { $0.role == role } ? named.filter { $0.role == role } : named
        guard candidates.count > 1 else { return candidates.first }
        // Twins, such as two "Edit" buttons: the one nearest to where it was. A tie is not a match.
        guard let box = state.window else { return nil }
        let ranked = candidates.map { element -> (ScreenElement, Double) in
            (element, hypot((element.frame.center.x - box.x) / max(box.width, 1) - x, (element.frame.center.y - box.y) / max(box.height, 1) - y))
        }.sorted { $0.1 < $1.1 }
        return ranked[0].1 < 0.08 && ranked[1].1 - ranked[0].1 > 0.01 ? ranked[0].0 : nil
    }
}
