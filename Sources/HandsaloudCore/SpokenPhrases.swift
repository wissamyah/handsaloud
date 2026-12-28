import Foundation

/// Commands simple enough to run without a model.
public enum InstantCommand: Equatable, Sendable {
    case stop
    /// Ends the conversation.
    case sleep
    case action(Action)

    /// - Parameter isApp: tells whether an installed app has this name, so "open the door" is not mistaken for one.
    ///   - names: what Handsaloud is called, so "go to sleep, Nova" works.
    public static func parse(_ speech: String, names: [String] = [], isApp: (String) -> Bool = { _ in false }) -> InstantCommand? {
        let text = Phrase.normalize(speech)
        if isGoodbye(text, names: names) { return .sleep }
        if ["stop", "stop it", "cancel", "never mind", "nevermind", "be quiet", "enough"].contains(text) { return .stop }
        if let action = fixed[text] { return .action(action) }

        if let match = text.wholeMatch(of: /scroll (up|down|left|right)(?: (a bit|a little|a lot|more))?/),
           let direction = ScrollDirection(rawValue: String(match.1)) {
            let amount = switch match.2 {
            case "a bit", "a little": 3
            case "a lot": 18
            default: 8
            }
            return .action(.scroll(direction, amount: amount, at: nil))
        }
        if text.wholeMatch(of: /(show|see|view|open|go to|take me to|let me see|bring up)( me)?( my| the)?( mac's)? desktop|(hide|clear) (everything|(all )?(my |the )?windows)|(bring back|show)( all)?( my| the)? windows( again)?/) != nil { return .action(.showDesktop) }
        if let match = text.wholeMatch(of: /(?:open|launch|switch to|go to|show) (?:the )?(.+?)(?: app)?/) {
            let name = String(match.1)
            if name.contains("."), !name.contains(" "), let url = Toolbox.webURL(name) { return .action(.openURL(url)) }
            if isApp(name) { return .action(.openApp(name)) }
        }
        return nil
    }

    private static func isGoodbye(_ text: String, names: [String]) -> Bool {
        var text = text
        for name in names.map(Phrase.normalize) where text.hasSuffix(" " + name) { text = Phrase.normalize(String(text.dropLast(name.count + 1))) }
        while let lead = text.prefixMatch(of: /(?!good night)(ok|okay|alright|all right|thanks|thank you|great|perfect|good)[ ]/) { text.removeSubrange(lead.range) }
        while let end = text.firstMatch(of: /[ ](now|please|thanks|thank you)$/) { text.removeSubrange(end.range) }
        return text.wholeMatch(of: /((you can|you may|you should|just|it's time to|time to) )?((go|get) )?(back )?(to )?sleep/) != nil
            || text.wholeMatch(of: /(good ?night|good ?bye|bye|bye bye|stop listening|that's all|that is all|that'll be all|that will be all|we're done|we are done|i'm done|i am done)( for( today)?)?/) != nil
    }

    private static func key(_ chord: String) -> Action { .press(KeyChord(chord)!, times: 1) }

    private static let fixed: [String: Action] = [
        "undo": key("cmd+z"), "undo that": key("cmd+z"), "redo": key("cmd+shift+z"),
        "copy": key("cmd+c"), "copy that": key("cmd+c"), "paste": key("cmd+v"), "paste that": key("cmd+v"),
        "cut": key("cmd+x"), "select all": key("cmd+a"), "save": key("cmd+s"), "save this": key("cmd+s"),
        "new tab": key("cmd+t"), "open a new tab": key("cmd+t"), "close tab": key("cmd+w"), "close this tab": key("cmd+w"),
        "next tab": key("ctrl+tab"), "previous tab": key("ctrl+shift+tab"), "new window": key("cmd+n"),
        "zoom in": key("cmd+="), "zoom out": key("cmd+-"), "refresh": key("cmd+r"), "reload": key("cmd+r"),
        "go back": key("cmd+["), "go forward": key("cmd+]"), "minimize": key("cmd+m"), "minimise": key("cmd+m"),
        "hide this": key("cmd+h"), "page down": .scroll(.down, amount: 10, at: nil), "page up": .scroll(.up, amount: 10, at: nil),
        "press escape": key("escape"), "press tab": key("tab"), "press enter": key("return"), "press return": key("return"),
    ]
}

/// A spoken answer to "Shall I go ahead?".
public enum SpokenAnswer: Equatable, Sendable {
    case yes, no

    /// Words people also say to each other. They do not approve what another program or a schedule asks for.
    public static func isCasual(_ speech: String) -> Bool { ["ok", "okay", "sure", "yeah", "yep"].contains(Phrase.normalize(speech)) }

    /// Only a short, complete answer counts, so a longer sentence never approves anything by accident.
    public init?(_ speech: String) {
        let text = Phrase.normalize(speech)
        let yes: Set<String> = ["yes", "yeah", "yep", "yes go ahead", "go ahead", "do it", "yes do it", "allow", "allow it", "confirm", "sure", "ok", "okay", "approved", "oui", "sí", "si", "ja", "نعم", "أيوة", "ايوه"]
        let no: Set<String> = ["no", "nope", "no thanks", "don't", "do not", "don't do it", "stop", "cancel", "deny", "wait", "non", "nein", "لا"]
        if yes.contains(text) { self = .yes } else if no.contains(text) { self = .no } else { return nil }
    }
}

enum Phrase {
    static func normalize(_ speech: String) -> String {
        var text = speech.lowercased().replacingOccurrences(of: "’", with: "'")
        text = text.replacing(/[,!?…]/, with: " ").replacing(/\.(?=\s|$)/, with: " ")
            .replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
        var changed = true
        while changed {
            changed = false
            for lead in ["hey ", "please ", "can you ", "could you ", "now ", "and ", "then "] where text.hasPrefix(lead) {
                text.removeFirst(lead.count)
                changed = true
            }
            for tail in [" please", " now", " thanks", " thank you"] where text.hasSuffix(tail) {
                text.removeLast(tail.count)
                changed = true
            }
        }
        return text
    }
}

/// Cuts streamed text into sentences, so speech can start before the reply is complete.
public struct SentenceChunker: Sendable {
    private var buffer = ""

    public init() {}

    public mutating func add(_ text: String) -> [String] {
        buffer += text
        var sentences: [String] = []
        // Needs the following space, so "3.5" and "example.com" stay whole.
        while let match = buffer.firstMatch(of: /[.!?…:؟。]["')\]]*\s+|\n+/) {
            let sentence = buffer[..<match.range.upperBound].trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(..<match.range.upperBound)
            if !sentence.isEmpty { sentences.append(sentence) }
        }
        return sentences
    }

    public mutating func finish() -> String? {
        defer { buffer = "" }
        let rest = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }
}
