import Foundation

/// How long a silence means that somebody has finished talking.
public enum TurnTiming {
    /// Longer than the pauses inside a sentence, and short enough to feel like a conversation.
    public static let pause: Duration = .milliseconds(950)
    /// After something that is complete in itself, such as "scroll down" or "yes".
    public static let quick: Duration = .milliseconds(700)
    /// After words that cannot be the end of a sentence.
    public static let patient: Duration = .milliseconds(1_800)

    /// Nobody ends a request with one of these.
    private static let open: Set<String> = [
        "a", "an", "the", "and", "or", "but", "to", "of", "with", "from", "for", "in", "on", "at", "by", "into", "about", "my", "your", "his", "her", "their", "our",
        "is", "are", "if", "then", "because", "so", "that", "which", "whose", "called", "named", "saying", "um", "uh", "like", "please", "can", "could", "would", "i", "want", "need",
        "et", "ou", "de", "le", "la", "les", "un", "une", "pour", "avec", "dans", "sur", "und", "oder", "der", "die", "das", "mit", "für", "y", "o", "el", "con", "para", "por", "و", "في", "من", "على", "إلى",
    ]

    public static func pause(after text: String, isCommand: Bool) -> Duration {
        if isCommand { return quick }
        let last = text.lowercased().split(whereSeparator: \.isWhitespace).last.map { $0.filter { $0.isLetter || $0.isNumber } } ?? ""
        // The recogniser adds the full stop when it hears the voice go down.
        return open.contains(last) && !text.hasSuffix(".") && !text.hasSuffix("?") ? patient : pause
    }
}
