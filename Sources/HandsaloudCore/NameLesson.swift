import Foundation

/// Learns how one person says a name, from a few calls.
///
/// Recognisers write unusual names as whatever they sound like, such as "no va"
/// for Nova. A lesson collects those spellings, so that saying the name works
/// even when it is not in any dictionary. It learns the sound of the name, not
/// who is speaking.
public struct NameLesson: Equatable, Sendable {
    public enum Answer: Equatable, Sendable {
        case understood
        /// Not close to the name. It counts when it is heard again.
        case unsure(String)
        /// An everyday word, which would wake Handsaloud all the time.
        case tooCommon(String)
        /// Too long to be a call.
        case somethingElse
    }

    public static let callsNeeded = 4
    private static let mostTries = 10

    public let name: String
    public private(set) var calls = 0
    /// New ways to write the name.
    public private(set) var spellings: [String] = []
    public private(set) var lastAnswer: Answer?
    private var tries = 0
    private var commonTries = 0
    private var unsure: Set<String> = []

    public init(name: String) { self.name = name }

    public var isComplete: Bool { calls >= Self.callsNeeded }
    /// The name does not work well enough to be useful.
    public var isStuck: Bool { !isComplete && (tries >= Self.mostTries || commonTries >= 3) }

    @discardableResult public mutating func add(_ speech: String) -> Answer? {
        let own = WakePhrase.words(name).map(\.text)
        var words = WakePhrase.words(speech).map(\.text)
        if let first = words.first, Self.greetings.contains(first), first != own.first { words.removeFirst() }
        words = Self.once(words)
        guard !words.isEmpty else { return nil }

        tries += 1
        let answer = judge(words, own: own)
        lastAnswer = answer
        return answer
    }

    private mutating func judge(_ words: [String], own: [String]) -> Answer {
        let spelling = words.joined(separator: " "), known = WakePhrase(name, learned: [name: spellings])
        if words.count <= own.count + 2, known.request(in: spelling) == "" { calls += 1; return .understood }
        guard words.count <= own.count + 2 else { return .somethingElse }
        guard words.joined().count > 2, !words.allSatisfy(Self.everyday.contains) else { commonTries += 1; return .tooCommon(spelling) }

        let isClose = Self.likeness(words.joined(), own.joined()) >= 0.5
        guard isClose || unsure.contains(spelling) else { unsure.insert(spelling); return .unsure(spelling) }
        // Hearing it twice makes the first time count as well.
        calls += isClose ? 1 : 2
        spellings.append(spelling)
        return .understood
    }

    /// "nova nova" becomes "nova".
    private static func once(_ words: [String]) -> [String] {
        for length in 1..<max(words.count, 1) where words.count.isMultiple(of: length) {
            if words.indices.allSatisfy({ words[$0] == words[$0 % length] }) { return Array(words.prefix(length)) }
        }
        return words
    }

    /// 1 for the same letters, 0 for nothing in common.
    static func likeness(_ a: String, _ b: String) -> Double {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let change = diagonal + (a[i - 1] == b[j - 1] ? 0 : 1)
                diagonal = row[j]
                row[j] = min(change, row[j] + 1, row[j - 1] + 1)
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count))
    }

    private static let greetings: Set<String> = ["hey", "hi", "hello", "ok", "okay"]
    private static let everyday = Set("""
    a about after again all alright also always am an and any are around as ask at away back bad be because been before being best better big but by bye \
    call came can car care come could cool day did do does doing done down each else even ever every fact far feel few find fine first for found friend from full fun \
    get give go goes going gone good got great guy guys had half hand happy hard has have he head hear heard hello help her here hey hi high him his hit hold home hope hour house how \
    i idea if i'm in into is it it's its job just keep kind knew know last late later least leave left less let let's life like line little live long look lot love \
    made make man many may maybe me mean men might mind mine minute miss money month more morning most move much must my name near need never new news next nice night no not nothing now number \
    of off office oh ok okay old on once one only open or other our out over own part pay people person phone place play please point put question quite \
    read ready real really right room run said same saw say see seem seen send set she should show side since so some someone something soon sorry stay still stop such sure \
    take talk tell than thank thanks that that's the their them then there these they thing things think this those thought three through time to today together told too took top try turn two \
    under until up us use very wait walk want was water way we week well went were what what's when where which while who why will win with woman word work world would wow \
    yeah year yes yesterday yet you you're your
    """.split(separator: " ").map(String.init))
}
