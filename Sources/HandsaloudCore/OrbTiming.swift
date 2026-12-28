import Foundation

/// When the orb leaves the middle of the screen.
public enum OrbTiming {
    /// Long enough for a normal answer, so a conversation never makes it leave and come straight back.
    public static let stay = 10.0

    /// Whether it stays in the notch while it listens, works and speaks, because it has nothing to show.
    public static func staysInNotch(rests place: SleepPlace, hasNotch: Bool, needsText: Bool, isTyping: Bool, isAsking: Bool, isTeaching: Bool) -> Bool {
        place == .notch && hasNotch && !needsText && !isTyping && !isAsking && !isTeaching
    }

    /// Seconds to wait before it goes to rest.
    /// - Parameters:
    ///   - words: what there is to read.
    ///   - workedBehind: how long it has been working out of sight without a word from either side. Nil when it is not.
    public static func wait(words: Int, workedBehind: Double?, isConversing: Bool) -> Double {
        if isConversing, let workedBehind { return max(stay - workedBehind, 0) }
        return words == 0 ? 1.2 : min(3 + Double(words) * 0.03, 12)
    }
}
