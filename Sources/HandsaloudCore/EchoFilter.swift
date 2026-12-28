import Foundation

/// Tells your words from Handsaloud's own voice, when the microphone hears both.
///
/// macOS removes most of the echo. This catches what is left, by comparing the words.
public struct EchoFilter: Sendable {
    private let spoken: [String]

    public init(spoken: String) { self.spoken = Self.words(spoken) }

    public enum Heard: Equatable, Sendable {
        /// Its own voice, or too little to tell.
        case echo
        case stop
        /// Somebody is talking. What is left after the echo is their request.
        case speech(String)
    }

    private static let stops: Set<String> = ["stop", "wait", "stop it", "stop talking", "hold on", "be quiet", "quiet", "enough", "cancel", "never mind", "shut up", "okay stop", "ok stop", "no stop", "no wait", "arrête", "para", "stopp", "توقف"]

    public func judge(_ heard: String) -> Heard {
        let words = Self.words(heard)
        guard !words.isEmpty else { return .echo }
        // The echo comes first, because it was playing before anybody interrupted.
        let rest = Array(words[echoLength(words)...])
        if Self.stops.contains(rest.joined(separator: " ")) || Self.stops.contains(rest.suffix(2).joined(separator: " ")) { return .stop }
        // One stray word is a misheard echo more often than a person.
        let fresh = rest.filter { word in !spoken.contains { Self.isAlike($0, word) } }
        guard rest.count >= 2, fresh.count >= 2, fresh.count * 2 >= rest.count else { return .echo }
        return .speech(original(heard, dropping: words.count - rest.count))
    }

    /// The words without the echo in front of them, for following a sentence after it was let through.
    public func strip(_ heard: String) -> String {
        let words = Self.words(heard)
        return words.isEmpty ? heard : original(heard, dropping: echoLength(words))
    }

    /// How many of the first words follow what was being said, allowing for misheard ones.
    private func echoLength(_ words: [String]) -> Int {
        var best = 0
        // The very first word is often cut in half, so the match may begin a little later.
        for skipped in 0..<min(3, words.count) {
            for start in spoken.indices where Self.isAlike(spoken[start], words[skipped]) {
                let end = follow(words, from: skipped, at: start)
                if end - skipped >= 2 || words.count == 1 { best = max(best, end) }
            }
        }
        return best
    }

    private func follow(_ words: [String], from first: Int, at start: Int) -> Int {
        var (place, index, misses, end) = (start, first, 0, first)
        while index < words.count, place < spoken.count, misses < 2 {
            if Self.isAlike(spoken[place], words[index]) { misses = 0; index += 1; place += 1; end = index }
            else if place + 1 < spoken.count, Self.isAlike(spoken[place + 1], words[index]) { place += 1 }
            else { misses += 1; index += 1; place += 1 }
        }
        return end
    }

    private func original(_ heard: String, dropping count: Int) -> String {
        heard.split(separator: " ").filter { !Self.words(String($0)).isEmpty }.dropFirst(count).joined(separator: " ")
    }

    private static func isAlike(_ a: String, _ b: String) -> Bool {
        a == b || (min(a.count, b.count) > 3 && NameLesson.likeness(a, b) >= 0.75)
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split(separator: " ").map { word in String(word.filter { $0.isLetter || $0.isNumber }) }.filter { !$0.isEmpty }
    }
}
