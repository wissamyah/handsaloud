import Foundation

/// The control that is really under the pointer or keyboard, as reported by the system.
public struct LiveTarget: Equatable, Sendable {
    public var point: ScreenPoint
    public var frame: ScreenRect?
    public var label: String
    public var role: String
    /// What the field contains now. Always empty for password fields.
    public var value: String
    public var appName: String
    public var bundleID: String
    public var windowTitle: String
    public var isSecure: Bool
    /// The button that Return presses in this window. Only known for the control with the keyboard.
    public var defaultButton = ""
    /// Belongs to Handsaloud itself.
    public var isOwn: Bool

    public init(point: ScreenPoint, frame: ScreenRect? = nil, label: String = "", role: String = "", value: String = "",
                appName: String = "", bundleID: String = "", windowTitle: String = "",
                isSecure: Bool = false, isOwn: Bool = false) {
        self.point = point
        self.frame = frame
        self.label = label
        self.role = role
        self.value = value
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.isSecure = isSecure
        self.isOwn = isOwn
    }
}

/// An action with its positions worked out.
public enum DesktopCommand: Equatable, Sendable {
    case click(ScreenPoint, button: MouseButton, count: Int)
    case drag(from: ScreenPoint, to: ScreenPoint)
    case type(String)
    case press(KeyChord, times: Int)
    case scroll(ScrollDirection, amount: Int, at: ScreenPoint?)
    case menu([String])
    case openApp(String)
    case openURL(URL, app: String? = nil)
    /// Brings the app that was used in the background to the front.
    case comeForward
    /// Moves every window aside, or back again.
    case showDesktop
}

public struct DesktopError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The agent's eyes and hands. The Mac layer implements it, and tests use a stand-in.
public protocol Desktop: Sendable {
    /// Called once before a task, and again when its scope changes.
    func begin(_ scope: WorkScope) async throws
    /// Called once after a task, however it ended.
    func end() async
    /// The bundle identifier of an installed app, or nil when there is none.
    func bundleID(ofApp name: String) async -> String?
    /// Waits until something clearly changes. Returns false when the time ran out first.
    func watch(for seconds: Double) async -> Bool
    func observe(screenshot: Bool) async throws -> ScreenState
    /// The current state of a numbered control, or nil if it has gone.
    func locate(_ element: ScreenElement) async -> LiveTarget?
    /// Whatever is at a position right now.
    func inspect(_ point: ScreenPoint) async -> LiveTarget
    /// Whatever would receive typing right now.
    func focus() async -> LiveTarget
    func perform(_ command: DesktopCommand) async throws
    /// Returns once the screen stops changing, or after a short limit.
    func settle() async
}

public extension Desktop {
    func begin(_ scope: WorkScope) async throws {}
    func end() async {}
    func bundleID(ofApp name: String) async -> String? { nil }
    func watch(for seconds: Double) async -> Bool { false }
}
