import Foundation

/// The names Handsaloud answers to, and how to find one in recognised speech.
public struct WakePhrase: Equatable, Sendable {
    /// As the person wrote them, for showing and for helping the recogniser.
    public let names: [String]
    private let patterns: [[String]]

    /// How recognisers tend to write the app's own name.
    private static let spellings = ["handsaloud", "hands aloud", "hands allowed", "hand aloud", "hands loud", "hands a loud", "hands cloud"]

    /// - Parameters:
    ///   - list: one or more names, separated by commas.
    ///   - learned: other ways these names were heard, from a `NameLesson`.
    public init(_ list: String, learned: [String: [String]] = [:]) {
        let names = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !Self.words($0).isEmpty }
        self.names = names.isEmpty ? ["Handsaloud"] : names
        patterns = self.names.flatMap { name -> [[String]] in
            let words = Self.words(name).map(\.text)
            let others = learned.first { Self.isSame($0.key, name) }?.value ?? []
            let known = words.joined() == "handsaloud" ? Self.spellings : [words.joined(separator: " ")]
            return (known + others).map { Self.words($0).map(\.text) }.filter { !$0.isEmpty }
        }
        // The longest first, so "hey computer" is not cut short by "computer".
        .sorted { $0.count > $1.count }
    }

    /// What was said after the last name, which is empty right after calling it. Nil when nobody called.
    public func request(in speech: String) -> String? { call(in: speech)?.request }

    /// Where a name was found, and what followed it.
    public struct Call: Equatable, Sendable {
        public let request: String
        let lead: [String]
        let length: Int
        /// Said first, perhaps after "hey", so it is a call and not a mention.
        public var isAtStart: Bool { lead.count <= 1 }
    }

    public func call(in speech: String) -> Call? {
        let words = Self.words(speech)
        for start in words.indices.reversed() {
            for pattern in patterns where start + pattern.count <= words.count && zip(pattern, words[start...]).allSatisfy({ $0 == $1.text }) {
                return Call(request: Self.rest(of: speech, after: words[start + pattern.count - 1].end), lead: words[..<start].map(\.text), length: pattern.count)
            }
        }
        return nil
    }

    /// The request once somebody has called. Recognisers often rewrite the first words as more
    /// arrive, so the name may since have turned into something similar.
    public func request(in speech: String, after call: Call) -> String {
        if let request = request(in: speech) { return request }
        let words = Self.words(speech), place = call.lead.count
        var best: (likeness: Double, end: String.Index)?
        for start in max(place - 1, 0)...(place + 1) {
            for length in 1...3 where start + length <= words.count {
                let heard = words[start..<(start + length)].map(\.text).joined()
                let likeness = patterns.map { NameLesson.likeness(heard, $0.joined()) }.max() ?? 0
                if likeness >= 0.6, likeness > best?.likeness ?? 0 { best = (likeness, words[start + length - 1].end) }
            }
        }
        if let best { return Self.rest(of: speech, after: best.end) }
        // The same words still lead up to it, such as "hey", so the name is what comes next.
        if place > 0, words.count >= place + call.length, words.prefix(place).map(\.text) == call.lead {
            return Self.rest(of: speech, after: words[place + call.length - 1].end)
        }
        // Recognition started over after a pause, without the name.
        return speech
    }

    private static func rest(of speech: String, after end: String.Index) -> String {
        String(speech[end...].drop { !$0.isLetter && !$0.isNumber })
    }

    /// Whether two names differ only in capitals, accents or spacing.
    public static func isSame(_ a: String, _ b: String) -> Bool { words(a).map(\.text) == words(b).map(\.text) }

    /// Reads "Nova: no va, nover; Jarvis:", where a name with nothing after it needed no other spelling.
    public static func parseLearned(_ text: String) -> [String: [String]] {
        var learned: [String: [String]] = [:]
        for entry in text.split(separator: ";") {
            let parts = entry.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let name = parts.first, !words(name).isEmpty else { continue }
            learned[name] = parts.count < 2 ? [] : parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !words($0).isEmpty }
        }
        return learned
    }

    public static func formatLearned(_ learned: [String: [String]]) -> String {
        learned.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.joined(separator: ", "))".trimmingCharacters(in: .whitespaces) }.joined(separator: "; ")
    }

    static func words(_ text: String) -> [(text: String, end: String.Index)] {
        text.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map { word in
            // "Jarvis's" is about Jarvis, not a call, so it stays a different word.
            (word.lowercased().folding(options: .diacriticInsensitive, locale: nil), word.endIndex)
        }
    }
}
