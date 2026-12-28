import Foundation

public struct ScreenPoint: Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// A rectangle in global screen points, with the origin at the top left of the main display.
public struct ScreenRect: Equatable, Hashable, Sendable {
    public var x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var center: ScreenPoint { .init(x: x + width / 2, y: y + height / 2) }
    public func contains(_ point: ScreenPoint) -> Bool {
        point.x >= x && point.x < x + width && point.y >= y && point.y < y + height
    }
}

/// One control the model can refer to by number.
public struct ScreenElement: Equatable, Sendable {
    public var id: Int
    public var role: String
    public var label: String
    public var value: String
    public var frame: ScreenRect
    public var isFocused: Bool
    public var isEnabled: Bool
    public var isSecure: Bool

    public init(id: Int, role: String, label: String, value: String = "", frame: ScreenRect,
                isFocused: Bool = false, isEnabled: Bool = true, isSecure: Bool = false) {
        self.id = id
        self.role = role
        self.label = label
        self.value = value
        self.frame = frame
        self.isFocused = isFocused
        self.isEnabled = isEnabled
        self.isSecure = isSecure
    }
}

public struct Screenshot: Equatable, Sendable {
    public var jpeg: Data
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// The part of the screen it shows.
    public var region: ScreenRect

    public init(jpeg: Data, pixelWidth: Int, pixelHeight: Int, region: ScreenRect) {
        self.jpeg = jpeg
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.region = region
    }
}

/// A smaller picture of something that happened on the way to the latest one.
public struct Moment: Equatable, Sendable {
    public var jpeg: Data
    /// Seconds before the latest picture.
    public var age: Double
    public init(jpeg: Data, age: Double) { self.jpeg = jpeg; self.age = age }
}

/// What the screen looked like at one moment.
public struct ScreenState: Equatable, Sendable {
    public var appName: String
    public var windowTitle: String
    public var elements: [ScreenElement]
    /// Text on screen that is not a control.
    public var texts: [String]
    public var screenshot: Screenshot?
    /// What changed since the last look, oldest first. Only while the screen is watched live.
    public var moments: [Moment] = []
    /// Watched live, and nothing worth a new picture has happened.
    public var isUnchanged = false
    public var bundleID = ""
    /// The frame of the window the controls belong to.
    public var window: ScreenRect?

    var pictures: [Data] { moments.map(\.jpeg) + (screenshot.map { [$0.jpeg] } ?? []) }

    public init(appName: String = "", windowTitle: String = "", elements: [ScreenElement] = [],
                texts: [String] = [], screenshot: Screenshot? = nil) {
        self.appName = appName
        self.windowTitle = windowTitle
        self.elements = elements
        self.texts = texts
        self.screenshot = screenshot
    }

    public func element(_ id: Int) -> ScreenElement? { elements.first { $0.id == id } }

    /// Too few labelled controls to work from text alone.
    public var isThin: Bool { elements.filter { !$0.label.isEmpty }.count < 8 }

    func description(space: CoordinateSpace) -> String {
        var lines = ["<screen>", "App: \(Self.clean(appName, 80))"]
        if !windowTitle.isEmpty { lines.append("Window: \(Self.clean(windowTitle, 120))") }
        for element in elements {
            var line = "[\(element.id)] \(element.role)"
            if !element.label.isEmpty { line += " \"\(Self.clean(element.label, 90))\"" }
            if element.isSecure { line += " (password field)" }
            else if !element.value.isEmpty { line += " = \"\(Self.clean(element.value, 120))\"" }
            if element.isFocused { line += " (focused)" }
            if !element.isEnabled { line += " (disabled)" }
            lines.append(line)
        }
        if elements.isEmpty { lines.append("No controls were found. Use the screenshot, or call look.") }
        if !texts.isEmpty {
            lines.append("Text:")
            lines += texts.map { "- " + Self.clean($0, 200) }
        }
        lines.append("</screen>")
        if !moments.isEmpty {
            let ages = moments.map { String(format: "%.1f", $0.age) }.joined(separator: ", ")
            lines.append("The first \(moments.count == 1 ? "picture shows" : "\(moments.count) pictures show") what happened on the way, \(ages) seconds earlier. The last picture is the screen now.")
        }
        if let screenshot {
            lines.append((moments.isEmpty ? "The screenshot shows the same moment. " : "") + space.explanation(for: screenshot))
        } else if isUnchanged {
            lines.append("The screen looks the same as in the last picture.")
        }
        return lines.joined(separator: "\n")
    }

    /// Keeps screen text on one line and unable to close the wrapper it sits in.
    public static func clean(_ text: String, _ limit: Int) -> String {
        let flat = text.replacing(/\s+/, with: " ")
            .replacing("<", with: "‹").replacing(">", with: "›").replacing("\"", with: "'")
            .trimmingCharacters(in: .whitespaces)
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }
}

/// How a model family expresses positions in a picture.
public enum CoordinateSpace: Equatable, Sendable {
    case pixels
    /// Both axes run from 0 to 1000.
    case thousandths

    public init(model: String) {
        let name = model.lowercased()
        self = name.contains("gemini") || name.contains("qwen") ? .thousandths : .pixels
    }

    func explanation(for shot: Screenshot) -> String {
        switch self {
        case .pixels:
            "It is \(shot.pixelWidth) by \(shot.pixelHeight) pixels. Give x and y in those pixels, from the top left."
        case .thousandths:
            "Give x and y from 0 to 1000 across its width and height, from the top left."
        }
    }

    /// Converts a position in the picture to a position on screen, or nil if it is outside.
    public func screenPoint(x: Double, y: Double, in shot: Screenshot) -> ScreenPoint? {
        let (width, height): (Double, Double) = switch self {
        case .pixels: (Double(shot.pixelWidth), Double(shot.pixelHeight))
        case .thousandths: (1000, 1000)
        }
        guard width > 0, height > 0, (0...width).contains(x), (0...height).contains(y) else { return nil }
        return ScreenPoint(
            x: shot.region.x + min(x / width, 0.9999) * shot.region.width,
            y: shot.region.y + min(y / height, 0.9999) * shot.region.height
        )
    }
}
