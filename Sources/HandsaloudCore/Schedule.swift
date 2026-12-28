import Foundation

/// When something runs by itself.
public enum ScheduleRule: Codable, Equatable, Sendable {
    case once(Date)
    /// Days are 1 for Sunday to 7 for Saturday. All seven is every day.
    case weekly(hour: Int, minute: Int, days: Set<Int>)
    case every(minutes: Int)

    /// Anything more often belongs in another kind of program.
    public static let shortest = 15

    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .once(let time): return time > date ? time : nil
        case .every(let minutes): return date.addingTimeInterval(Double(max(minutes, Self.shortest)) * 60)
        case .weekly(let hour, let minute, let days):
            // The calendar takes care of daylight saving time.
            return days.compactMap {
                calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0, weekday: $0), matchingPolicy: .nextTime)
            }.min()
        }
    }

    public func description(calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar)
        style.timeZone = calendar.timeZone
        switch self {
        case .once(let date):
            var day = Date.FormatStyle(date: .complete, time: .shortened, locale: locale, calendar: calendar)
            day.timeZone = calendar.timeZone
            return date.formatted(day)
        case .every(let minutes):
            return minutes % 60 == 0 ? (minutes == 60 ? "Every hour" : "Every \(minutes / 60) hours") : "Every \(minutes) minutes"
        case .weekly(let hour, let minute, let days):
            let time = (calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: hour, minute: minute)) ?? .now).formatted(style)
            let names = calendar.weekdaySymbols
            let when = days.count == 7 ? "Every day" : days == [2, 3, 4, 5, 6] ? "Weekdays" : days == [1, 7] ? "Weekends"
                : "Every " + days.sorted().compactMap { names.indices.contains($0 - 1) ? names[$0 - 1] : nil }.formatted(.list(type: .and).locale(locale))
            return "\(when) at \(time)"
        }
    }
}

public struct Schedule: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var title: String
    /// What to do, in the words of a request.
    public var request: String
    public var rule: ScheduleRule
    public var isOn = true
    public var next: Date?
    public var lastRun: Date?
    /// How it ended last time.
    public var lastResult = ""

    public init(title: String, request: String, rule: ScheduleRule, now: Date = .now, calendar: Calendar = .current) {
        self.title = title
        self.request = request
        self.rule = rule
        next = rule.next(after: now, calendar: calendar)
    }
}

/// Everything that runs by itself, and what is due.
public struct ScheduleBook: Codable, Equatable, Sendable {
    public private(set) var items: [Schedule] = []
    static let most = 50
    /// A task the Mac slept through still runs this long afterwards. Later it would only surprise you.
    public static let grace: TimeInterval = 2 * 3_600

    public init() {}

    /// The moment to wake up for.
    public var next: Date? { items.filter(\.isOn).compactMap(\.next).min() }

    public mutating func add(_ item: Schedule) -> Bool {
        guard items.count < Self.most, item.next != nil else { return false }
        items.append(item)
        return true
    }

    /// Takes what is due, once each, and moves it on to its next time.
    public mutating func takeDue(now: Date, calendar: Calendar = .current) -> [Schedule] {
        var due: [Schedule] = []
        for index in items.indices where items[index].isOn {
            guard let time = items[index].next, time <= now else { continue }
            if now.timeIntervalSince(time) <= Self.grace { due.append(items[index]) }
            else { items[index].lastResult = "Missed, because the Mac was asleep, locked or off." }
            items[index].next = items[index].rule.next(after: now, calendar: calendar)
            if items[index].next == nil { items[index].isOn = false }
        }
        return due.sorted { ($0.next ?? now) < ($1.next ?? now) }
    }

    public mutating func finished(_ id: Schedule.ID, result: String, now: Date = .now) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].lastRun = now
        items[index].lastResult = ScreenState.clean(result, 200)
    }

    public mutating func set(_ id: Schedule.ID, isOn: Bool, now: Date = .now, calendar: Calendar = .current) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isOn = isOn
        // Switching it on again must not run everything it missed.
        if isOn { items[index].next = items[index].rule.next(after: now, calendar: calendar); items[index].isOn = items[index].next != nil }
    }

    public mutating func remove(_ id: Schedule.ID) { items.removeAll { $0.id == id } }

    public mutating func remove(named text: String) -> [Schedule] {
        let wanted = Words.meaningful(text)
        guard !wanted.isEmpty else { return [] }
        let gone = items.filter { wanted.isSubset(of: Words.meaningful($0.title + " " + $0.request)) }
        items.removeAll { item in gone.contains { $0.id == item.id } }
        return gone
    }
}

/// A schedule as the model describes it, checked before anyone is asked.
public struct ScheduleDraft: Equatable, Sendable {
    public var title: String
    public var request: String
    public var rule: ScheduleRule

    init(_ input: JSONValue, now: Date = .now, calendar: Calendar = .current) throws {
        let request = (input["request"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, request.count <= 1_000 else { throw InvalidAction(reason: "schedule needs a request of up to 1000 characters.") }
        let title = (input["title"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.request = request
        self.title = ScreenState.clean(title.isEmpty ? request : title, 60)

        if let minutes = input["every_minutes"]?.intValue {
            guard (ScheduleRule.shortest...10_080).contains(minutes) else { throw InvalidAction(reason: "every_minutes must be between \(ScheduleRule.shortest) and 10080.") }
            rule = .every(minutes: minutes)
            return
        }
        guard let match = (input["time"]?.stringValue ?? "").wholeMatch(of: /(\d{1,2}):(\d{2})/), let hour = Int(match.1), let minute = Int(match.2),
              (0...23).contains(hour), (0...59).contains(minute) else { throw InvalidAction(reason: "schedule needs time as 24-hour HH:MM, or every_minutes.") }
        if let text = input["date"]?.stringValue, !text.isEmpty {
            guard let day = text.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})/), let year = Int(day.1), let month = Int(day.2), let number = Int(day.3) else {
                throw InvalidAction(reason: "date must look like 2026-12-31.")
            }
            let parts = DateComponents(year: year, month: month, day: number, hour: hour, minute: minute)
            // The calendar would quietly turn 31 February into March.
            guard parts.isValidDate(in: calendar), let date = calendar.date(from: parts) else { throw InvalidAction(reason: "\(text) is not a real date.") }
            guard date > now else { throw InvalidAction(reason: "That time has already passed. It is \(now.formatted(date: .complete, time: .shortened)).") }
            rule = .once(date)
            return
        }
        let names = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        let given = (input["days"]?.arrayValue ?? []).compactMap(\.stringValue)
        let days = given.compactMap { day in names.firstIndex(of: String(day.lowercased().prefix(3))).map { $0 + 1 } }
        guard days.count == given.count else { throw InvalidAction(reason: "days must be names such as \"mon\".") }
        rule = .weekly(hour: hour, minute: minute, days: days.isEmpty ? Set(1...7) : Set(days))
    }
}
