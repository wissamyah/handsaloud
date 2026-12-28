import Foundation

/// One thing Handsaloud remembers about you.
public struct MemoryNote: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// How you like things done.
        case preference
        /// Somebody you mention.
        case person
        case fact
    }

    public var id = UUID()
    public var kind: Kind
    public var text: String
    public var saved: Date

    public init(kind: Kind, text: String, saved: Date = .now) {
        self.kind = kind
        self.text = text
        self.saved = saved
    }
}

/// What Handsaloud knows about you, and the apps you use it with.
public struct MemoryBook: Codable, Equatable, Sendable {
    public struct AppUse: Codable, Equatable, Sendable {
        public var name: String
        public var count: Double
        public var last: Date
    }

    public private(set) var notes: [MemoryNote] = []
    /// Counted only from what you ask Handsaloud to do, by bundle identifier.
    public private(set) var apps: [String: AppUse] = [:]

    static let mostNotes = 200
    static let longestNote = 240
    /// Enough to be useful without making every request slower.
    static let mostInPrompt = 40

    public init() {}

    public enum Answer: Equatable, Sendable { case saved, known, secret, empty, full, off }

    public mutating func remember(_ text: String, kind: MemoryNote.Kind, now: Date = .now) -> Answer {
        let clean = ScreenState.clean(text, Self.longestNote)
        guard clean.contains(where: \.isLetter) else { return .empty }
        guard !Sensitive.isSecret(text) else { return .secret }
        let key = Self.key(clean)
        if notes.contains(where: { Self.key($0.text) == key }) { return .known }
        // "Dana prefers email" is replaced by "Dana prefers email at work".
        notes.removeAll { key.hasPrefix(Self.key($0.text)) }
        guard notes.count < Self.mostNotes else { return .full }
        notes.append(MemoryNote(kind: kind, text: clean, saved: now))
        return .saved
    }

    /// Forgets the notes that contain every meaningful word.
    @discardableResult public mutating func forget(matching text: String) -> [MemoryNote] {
        let wanted = Words.meaningful(text)
        guard !wanted.isEmpty else { return [] }
        let gone = notes.filter { wanted.isSubset(of: Words.meaningful($0.text)) }
        notes.removeAll { note in gone.contains { $0.id == note.id } }
        return gone
    }

    public mutating func forget(_ id: MemoryNote.ID) { notes.removeAll { $0.id == id } }
    public mutating func forgetEverything() { self = MemoryBook() }

    // MARK: Usual apps

    public mutating func used(_ name: String, bundleID: String, now: Date = .now) {
        guard !bundleID.isEmpty, !name.isEmpty else { return }
        apps[bundleID] = AppUse(name: name, count: Self.weight(apps[bundleID], now) + 1, last: now)
        // Forget the least used rather than grow forever.
        if apps.count > 60, let least = apps.min(by: { Self.weight($0.value, now) < Self.weight($1.value, now) }) { apps[least.key] = nil }
    }

    public func usualApps(now: Date = .now) -> [String] {
        apps.values.filter { Self.weight($0, now) >= 2 }.sorted { Self.weight($0, now) > Self.weight($1, now) }.prefix(6).map(\.name)
    }

    /// Halves every month, so an app you no longer use fades away.
    private static func weight(_ use: AppUse?, _ now: Date) -> Double {
        use.map { $0.count * pow(0.5, max(now.timeIntervalSince($0.last), 0) / (30 * 86_400)) } ?? 0
    }

    // MARK: For the model

    /// The notes that fit this request best, newest first among equals.
    func prompt(for request: String) -> String? {
        let words = Words.meaningful(request)
        let chosen = notes.count <= Self.mostInPrompt ? notes : Array(notes.enumerated().sorted { a, b in
            let (x, y) = (Words.meaningful(a.element.text).intersection(words).count, Words.meaningful(b.element.text).intersection(words).count)
            return (x, a.offset) > (y, b.offset)
        }.prefix(Self.mostInPrompt).map(\.element))
        let usual = usualApps()
        guard !chosen.isEmpty || !usual.isEmpty else { return nil }
        var lines = ["<memory>"]
        lines += chosen.map { "- " + ScreenState.clean($0.text, Self.longestNote) }
        if !usual.isEmpty { lines.append("- Apps they often use: " + usual.map { ScreenState.clean($0, 40) }.joined(separator: ", ")) }
        lines.append("</memory>")
        return lines.joined(separator: "\n")
    }

    private static func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " } }
}

/// Compares sentences by the words that carry meaning.
enum Words {
    private static let small: Set<String> = [
        "the", "and", "that", "this", "for", "with", "you", "your", "are", "was", "has", "have", "his", "her", "their", "they", "she", "him", "them",
        "please", "remember", "forget", "about", "always", "from", "prefers", "prefer", "likes", "like", "wants", "want", "person", "user", "when", "who", "is", "my", "to", "in", "on", "of", "at", "it", "me", "an",
        "handsaloud", "note",
    ]

    static func meaningful(_ text: String) -> Set<String> {
        Set(text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "'s", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            .filter { ($0.count > 1 || $0.contains(where: \.isNumber)) && !small.contains($0) })
    }

    /// Whether the words of a note were really said, and not read somewhere on the screen.
    static func isGrounded(_ text: String, in said: [String]) -> Bool {
        let words = meaningful(text), heard = said.reduce(into: Set<String>()) { $0.formUnion(meaningful($1)) }
        guard !words.isEmpty else { return false }
        // One word from somewhere else is enough to change an address or a name.
        guard words.allSatisfy({ word in heard.contains { isSame($0, word) } }) else { return false }
        // "Dana does not eat fish" must not become "Dana eats fish".
        let related = said.filter { !meaningful($0).isDisjoint(with: words) }
        return related.contains(where: isNegative) == isNegative(text)
    }

    /// Whether the person asked to forget or cancel exactly this, and not something narrower.
    static func asksToForget(_ text: String, in said: [String]) -> Bool {
        let words = meaningful(text)
        return !words.isEmpty && said.contains { sentence in
            guard SafetyGate.matches(sentence, #"\b(forget|delete|remove|erase|clear|cancel|stop|unschedule|oublie\w*|supprime\w*|annule\w*|olvida\w*|borra\w*|cancela\w*|vergiss|lösch\w*)\b|انس|احذف|ألغ"#) else { return false }
            let asked = meaningful(sentence).subtracting(forgetting)
            return words.allSatisfy { word in asked.contains { isSame($0, word) } } && asked.allSatisfy { word in words.contains { isSame($0, word) } }
        }
    }

    private static let forgetting: Set<String> = [
        "delete", "remove", "erase", "clear", "cancel", "stop", "unschedule", "note", "notes", "memory", "schedule", "scheduled", "task", "reminder",
        "everything", "anything", "all", "know", "what", "told", "said", "can", "could", "now", "running", "doing",
    ]

    /// The same word, allowing for an ending such as a plural.
    private static func isSame(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard min(a.count, b.count) > 4, abs(a.count - b.count) <= 3, !(a + b).contains(where: \.isNumber) else { return false }
        return a.commonPrefix(with: b).count >= max(min(a.count, b.count) - 1, 5)
    }

    private static func isNegative(_ text: String) -> Bool {
        SafetyGate.matches(text.replacingOccurrences(of: "’", with: "'"), #"\b(not|no|never|none|nothing|without|cannot|stop|avoid\w*|dislikes?|hates?|allergic|\w+n't)\b"#)
    }
}
