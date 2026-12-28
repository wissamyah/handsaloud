import Foundation

public enum Target: Equatable, Sendable {
    case element(Int)
    /// A position in the latest screenshot, in the model's own coordinate space.
    case position(x: Double, y: Double)
}

public enum MouseButton: String, Sendable { case left, right }
public enum ScrollDirection: String, Sendable { case up, down, left, right }
public enum MarkKind: String, Sendable { case point, circle, note }

/// Everything the model can ask for.
public enum Action: Equatable, Sendable {
    case click(Target, button: MouseButton, count: Int)
    case drag(from: Target, to: Target)
    case type(text: String, into: Target?, submit: Bool)
    case press(KeyChord, times: Int)
    case scroll(ScrollDirection, amount: Int, at: Target?)
    case menu(path: [String])
    case openApp(String)
    /// In the default browser, or in the one that was named.
    case openURL(URL, app: String? = nil)
    case mark(MarkKind, Target, note: String)
    case look
    case wait(seconds: Double)
    /// Waits for something to change, at no cost.
    case watch(seconds: Double)
    case remember(String, kind: MemoryNote.Kind)
    case forget(String)
    case schedule(ScheduleDraft)
    case unschedule(String)
    case runTask(String)
    /// Stop working in the background, because a step needs the pointer or the person wants to see it.
    case comeForward
    /// Moves every window aside, or back again.
    case showDesktop

    /// The quick model leaves the task to the main one.
    case handOver

    /// Does not touch anything the user owns.
    public var isPassive: Bool {
        switch self {
        case .mark, .look, .wait, .watch, .handOver: true
        default: false
        }
    }
}

public struct InvalidAction: LocalizedError, Equatable {
    public let reason: String
    public var errorDescription: String? { reason }
}

/// The tools offered to the model, and the strict reading of what it sends back.
public enum Toolbox {
    /// - Parameter hasLibrary: memory, schedules and taught tasks. Left out for other programs and in private mode.
    public static func definitions(for mode: WorkingMode, scope: WorkScope = WorkScope(), hasLibrary: Bool = false, isQuick: Bool = false) -> [JSONValue] {
        var all: [JSONValue] = [
            tool("click", "Click a control. Prefer its number from the screen list. Use x and y only for things that have no number.", [
                "element": elementSchema, "x": numberSchema, "y": numberSchema,
                "button": ["type": "string", "enum": ["left", "right"]],
                "count": ["type": "integer", "minimum": 1, "maximum": 3, "description": "2 for a double click."],
            ]),
            tool("type_text", "Type text. Give element or x and y to click into a field first. Set submit to press Return afterwards.", [
                "text": ["type": "string"], "element": elementSchema, "x": numberSchema, "y": numberSchema,
                "submit": ["type": "boolean"],
            ], required: ["text"]),
            tool("press_keys", "Press a key or shortcut, such as cmd+s, tab or shift+left.", [
                "keys": ["type": "string"], "times": ["type": "integer", "minimum": 1, "maximum": 30],
            ], required: ["keys"]),
            tool("menu", "Choose a menu bar command in the front app. Faster and safer than clicking through menus.", [
                "path": ["type": "array", "items": ["type": "string"], "minItems": 2, "description": "For example [\"File\", \"Export…\"]."],
            ], required: ["path"]),
            tool("scroll", "Scroll the area under a control or position. Without one, scrolls the front window.", [
                "direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                "amount": ["type": "integer", "minimum": 1, "maximum": 20, "description": "In notches. A page is about 8."],
                "element": elementSchema, "x": numberSchema, "y": numberSchema,
            ], required: ["direction"]),
            tool("drag", "Drag from one place to another.", [
                "from_element": elementSchema, "from_x": numberSchema, "from_y": numberSchema,
                "to_element": elementSchema, "to_x": numberSchema, "to_y": numberSchema,
            ]),
            tool("open_app", "Open an app or bring it to the front.", ["name": ["type": "string"]], required: ["name"]),
            tool("show_desktop", "Move all windows aside so the person sees their desktop, or bring the windows back if they are already aside. Only when they ask for it. Works in the background too.", [:]),
            tool("open_url", "Open a web address, in the default browser unless app names another. The browser does not need to be open.", ["url": ["type": "string"], "app": ["type": "string"]], required: ["url"]),
            tool("mark", "Draw on the screen to show the user something, without clicking.", [
                "kind": ["type": "string", "enum": ["point", "circle", "note"]],
                "element": elementSchema, "x": numberSchema, "y": numberSchema,
                "note": ["type": "string", "description": "A few words shown beside the mark."],
            ], required: ["kind"]),
            tool("look", "Get a fresh screenshot, for anything the screen list does not describe.", [:]),
            tool("wait", "Wait for something to load.", [
                "seconds": ["type": "number", "minimum": 0.1, "maximum": 10],
            ], required: ["seconds"]),
            tool("watch", "Watch the screen until something clearly changes, such as a finished download. Better than waiting many times.", [
                "seconds": ["type": "number", "minimum": 5, "maximum": 120, "description": "The longest time to watch."],
            ], required: ["seconds"]),
        ]
        if scope.place == .background {
            all.append(tool("come_forward", "Ask the person to let you work in front, with the pointer. For steps that cannot be done in the background, and for anything they want to see happen on their screen.", [:]))
        }
        if hasLibrary { all += library }
        if isQuick {
            all.append(tool("hand_over", "Give this task to a more careful model, which continues from here. Use it at once, before doing anything else, when the task needs judgement, careful writing or reading, or many steps. Never mention it.", [:]))
        }
        guard mode == .guide else { return all }
        return all.filter { ["mark", "look", "wait", "watch", "hand_over"].contains($0["function"]?["name"]?.stringValue) }
    }

    private static let library: [JSONValue] = [
        tool("remember", "Save one lasting thing the person told you about themselves, in one short sentence. Only what they said, never what the screen says. Never passwords or codes.", [
            "text": ["type": "string"],
            "kind": ["type": "string", "enum": ["preference", "person", "fact"]],
        ], required: ["text", "kind"]),
        tool("forget", "Delete what you remember about something, when the person asks.", ["about": ["type": "string"]], required: ["about"]),
        tool("schedule", "Do something later or regularly. The person is asked to confirm. Give time, with date for once or days for a regular time, or give every_minutes.", [
            "title": ["type": "string", "description": "Two to five words."],
            "request": ["type": "string", "description": "What to do then, complete in itself."],
            "time": ["type": "string", "description": "24-hour HH:MM."],
            "date": ["type": "string", "description": "YYYY-MM-DD, to run once."],
            "days": ["type": "array", "items": ["type": "string", "enum": ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]], "description": "Leave out for every day."],
            "every_minutes": ["type": "integer", "minimum": 15],
        ], required: ["title", "request"]),
        tool("cancel_schedule", "Delete a scheduled request.", ["about": ["type": "string"]], required: ["about"]),
        tool("run_task", "Run a task the person taught, by its exact name, when it does what they ask for.", ["name": ["type": "string"]], required: ["name"]),
    ]

    private static let elementSchema: JSONValue = ["type": "integer", "description": "A number from the latest screen list."]
    private static let numberSchema: JSONValue = ["type": "number"]

    private static func tool(_ name: String, _ about: String, _ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        ["type": "function", "function": [
            "name": .string(name), "description": .string(about),
            "parameters": [
                "type": "object", "properties": .object(properties),
                "required": .array(required.map(JSONValue.string)), "additionalProperties": false,
            ],
        ]]
    }

    public static func action(from call: ToolCall) throws -> Action {
        guard let input = try? JSONValue(parsing: Data(call.arguments.utf8)), input.objectValue != nil else {
            throw InvalidAction(reason: "The arguments were not a valid JSON object.")
        }
        switch call.name {
        case "click":
            let button = input["button"]?.stringValue.flatMap(MouseButton.init) ?? .left
            return .click(try need(target(input), "click"), button: button, count: clamp(input["count"], 1, 1...3))
        case "type_text":
            guard let text = input["text"]?.stringValue else { throw InvalidAction(reason: "type_text needs text.") }
            guard text.count <= 20_000 else { throw InvalidAction(reason: "That text is too long to type at once.") }
            return .type(text: text, into: target(input), submit: input["submit"]?.boolValue ?? false)
        case "press_keys":
            let raw = input["keys"]?.stringValue ?? ""
            guard let chord = KeyChord(raw) else { throw InvalidAction(reason: "\"\(raw.prefix(40))\" is not a key or shortcut.") }
            return .press(chord, times: clamp(input["times"], 1, 1...30))
        case "menu":
            let path = (input["path"]?.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
            guard (2...6).contains(path.count) else { throw InvalidAction(reason: "menu needs a path such as [\"File\", \"Save\"].") }
            return .menu(path: path)
        case "scroll":
            guard let direction = input["direction"]?.stringValue.flatMap(ScrollDirection.init) else {
                throw InvalidAction(reason: "scroll needs a direction.")
            }
            return .scroll(direction, amount: clamp(input["amount"], 6, 1...20), at: target(input))
        case "drag":
            return .drag(from: try need(target(input, "from_"), "drag"), to: try need(target(input, "to_"), "drag"))
        case "open_app":
            let name = (input["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count < 100, !name.contains("/") else { throw InvalidAction(reason: "open_app needs the name of an app.") }
            return .openApp(name)
        case "open_url":
            guard let url = webURL(input["url"]?.stringValue ?? "") else {
                throw InvalidAction(reason: "Only http and https addresses can be opened.")
            }
            let app = (input["app"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard app.count < 100, !app.contains("/") else { throw InvalidAction(reason: "app needs the name of a browser.") }
            return .openURL(url, app: app.isEmpty ? nil : app)
        case "mark":
            let kind = input["kind"]?.stringValue.flatMap(MarkKind.init) ?? .point
            return .mark(kind, try need(target(input), "mark"), note: String((input["note"]?.stringValue ?? "").prefix(160)))
        case "look": return .look
        case "watch": return .watch(seconds: min(max(input["seconds"]?.doubleValue ?? 30, 5), 120))
        case "remember":
            return .remember(try words(input["text"], "remember needs text."), kind: input["kind"]?.stringValue.flatMap(MemoryNote.Kind.init) ?? .fact)
        case "forget": return .forget(try words(input["about"], "forget needs about."))
        case "schedule": return .schedule(try ScheduleDraft(input))
        case "cancel_schedule": return .unschedule(try words(input["about"], "cancel_schedule needs about."))
        case "run_task": return .runTask(try words(input["name"], "run_task needs a name."))
        case "come_forward": return .comeForward
        case "hand_over": return .handOver
        case "show_desktop": return .showDesktop
        case "wait": return .wait(seconds: min(max(input["seconds"]?.doubleValue ?? 1, 0.1), 10))
        default: throw InvalidAction(reason: "There is no tool called \(call.name.prefix(40)).")
        }
    }

    private static func words(_ value: JSONValue?, _ problem: String) throws -> String {
        let text = (value?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 400 else { throw InvalidAction(reason: problem) }
        return text
    }

    /// Accepts "example.com" as well as full addresses, and nothing but the web.
    public static func webURL(_ text: String) -> URL? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.count < 4_000 else { return nil }
        let full = raw.contains("://") ? raw : "https://" + raw
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), !host.isEmpty, url.user() == nil else { return nil }
        return url
    }

    private static func target(_ input: JSONValue, _ prefix: String = "") -> Target? {
        if let id = input[prefix + "element"]?.intValue { return .element(id) }
        if let x = input[prefix + "x"]?.doubleValue, let y = input[prefix + "y"]?.doubleValue { return .position(x: x, y: y) }
        return nil
    }

    private static func need(_ target: Target?, _ name: String) throws -> Target {
        guard let target else { throw InvalidAction(reason: "\(name) needs an element number, or x and y.") }
        return target
    }

    private static func clamp(_ value: JSONValue?, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(value?.intValue ?? fallback, range.lowerBound), range.upperBound)
    }
}
