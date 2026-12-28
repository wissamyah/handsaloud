import AppKit
import HandsaloudCore

/// The real screen, pointer and keyboard.
public final class MacDesktop: Desktop {
    private let reader = AccessibilityReader()
    private let capture = ScreenCapture()
    private let input = InputController()
    private let place = Locked(Place())
    private let isLive: Bool

    /// What the current task is bound to.
    private struct Place {
        var scope = WorkScope()
        /// Set in private mode and in the background.
        var app: pid_t?
        var rest: Task<Void, Never>?
    }

    /// Called before looking at or using a position, so the orb can step aside.
    private let clearWay: @Sendable (ScreenPoint) async -> Void

    /// - Parameter isLive: watches the screen without a break while a request runs.
    public init(isLive: Bool = false, clearWay: @escaping @Sendable (ScreenPoint) async -> Void = { _ in }) {
        self.isLive = isLive
        self.clearWay = clearWay
    }

    private var isBehind: Bool { place.value.scope.place == .background }

    // MARK: Where a task works

    public func begin(_ scope: WorkScope) async throws {
        place.change { $0.rest?.cancel(); $0.rest = nil; $0.scope = scope; $0.app = nil }
        // Nothing can be read until the place is certain.
        var app: NSRunningApplication?
        if let only = scope.onlyApp {
            app = NSRunningApplication.runningApplications(withBundleIdentifier: only).first
            if app == nil || (scope.place == .front && NSWorkspace.shared.frontmostApplication?.bundleIdentifier != only) {
                guard let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: only) else {
                    throw DesktopError("Private mode is on, but the chosen app is not installed any more. Choose another in the Handsaloud window.")
                }
                app = try await open(url, name: "The chosen app")
            }
        } else if scope.place == .background {
            app = await reader.currentApp().flatMap { NSRunningApplication(processIdentifier: $0) }
        }
        await bind(app)
        if isLive { capture.live.forgetSent(); _ = try? await capture.watch(view()) }
    }

    public func end() async {
        guard isLive else { return }
        // A short rest, so an answer that follows at once finds the screen ready.
        let rest = Task { [capture] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { await capture.live.stop() }
        }
        place.change { $0.rest?.cancel(); $0.rest = rest }
    }

    private func bind(_ app: NSRunningApplication?) async {
        place.change { $0.app = app?.processIdentifier }
        await reader.bind(to: app?.processIdentifier, isBehind: isBehind)
    }

    private func view() async throws -> ScreenCapture.View {
        let place = place.value
        guard let app = place.app else {
            // Private mode and background work never fall back to the whole screen.
            if place.scope.onlyApp != nil || place.scope.place == .background { throw DesktopError("There is no app to look at.") }
            return .display
        }
        return place.scope.place == .background ? .window(app, frame: await reader.windowFrame()) : .app(app)
    }

    public func bundleID(ofApp name: String) async -> String? {
        await AppFinder.shared.url(for: name).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    // MARK: Looking

    public func observe(screenshot: Bool) async throws -> ScreenState {
        async let tree = reader.snapshot()
        // Without Screen Recording it can still work from the accessibility tree.
        async let picture = screenshot ? try? await look() : nil
        let (snapshot, look) = await (tree, picture)
        if snapshot.elements.isEmpty, look?.screenshot == nil, !Permission.accessibility.isGranted {
            throw DesktopError("Handsaloud needs the Accessibility permission. Turn it on in System Settings, Privacy & Security.")
        }
        var state = ScreenState(appName: snapshot.appName, windowTitle: snapshot.windowTitle, elements: snapshot.elements, texts: snapshot.texts, screenshot: look?.screenshot)
        state.bundleID = snapshot.bundleID
        state.window = snapshot.window
        state.moments = look?.moments ?? []
        state.isUnchanged = look?.isUnchanged ?? false
        return state
    }

    private func look() async throws -> ScreenCapture.LiveLook {
        let view = try await view()
        if isLive, let look = try? await capture.liveLook(view) { return look }
        return ScreenCapture.LiveLook(screenshot: try await capture.screenshot(view), moments: [], isUnchanged: false)
    }

    public func watch(for seconds: Double) async -> Bool {
        guard let view = try? await view(), (try? await capture.watch(view)) != nil else {
            try? await Task.sleep(for: .seconds(min(seconds, 10)))
            return false
        }
        let changed = await capture.live.change(within: seconds)
        if !isLive { await capture.live.stop() }
        return changed
    }

    public func locate(_ element: ScreenElement) async -> LiveTarget? {
        if !isBehind { await clearWay(element.frame.center) }
        return await reader.locate(element)
    }
    public func inspect(_ point: ScreenPoint) async -> LiveTarget {
        if !isBehind { await clearWay(point) }
        return await reader.inspect(point)
    }
    public func focus() async -> LiveTarget { await reader.focus() }

    // MARK: Acting

    public func perform(_ command: DesktopCommand) async throws {
        switch command {
        case .menu(let path):
            try await reader.choose(menu: path)
        case .openApp(let name):
            guard let url = await AppFinder.shared.url(for: name) else { throw DesktopError("No app called \"\(name)\" is installed.") }
            let app = try await open(url, name: name)
            // In private mode only the chosen app gets this far.
            if isBehind { await bind(app) }
        case .openURL(let url, let name):
            try await open(url, in: name)
            // A page shows nothing at first, which would look finished.
            try await Task.sleep(for: .milliseconds(450))
        case .showDesktop:
            // What the F11 key does, also when that key is set to something else.
            let settings = NSWorkspace.OpenConfiguration()
            settings.arguments = ["1"]
            settings.activates = false
            settings.createsNewApplicationInstance = true
            do { _ = try await Self.launch(URL(filePath: "/System/Applications/Mission Control.app"), settings) }
            catch { throw DesktopError("The desktop could not be shown.") }
        case .comeForward:
            place.change { $0.scope.place = .front }
            // Without an app, for example when only the desktop is open, there is nothing to bring along.
            guard let app = place.value.app.flatMap({ NSRunningApplication(processIdentifier: $0) }), let url = app.bundleURL else { return }
            _ = try await open(url, name: app.localizedName ?? "The app")
        default:
            guard Permission.accessibility.isGranted else {
                throw DesktopError("Handsaloud needs the Accessibility permission to click and type.")
            }
            if isBehind { try await performBehind(command); return }
            switch command {
            case .click(let point, let button, let count): try await input.click(point, button: button, count: count)
            case .drag(let start, let end): try await input.drag(from: start, to: end)
            case .type(let text): try await input.type(text)
            case .press(let chord, let times): try await input.press(chord, times: times)
            case .scroll(let direction, let amount, let point): try await input.scroll(direction, amount: amount, at: point)
            case .menu, .openApp, .openURL, .comeForward, .showDesktop: break
            }
        }
    }

    /// The same commands without the pointer, and without anything coming to the front.
    private func performBehind(_ command: DesktopCommand) async throws {
        guard let app = place.value.app, NSRunningApplication(processIdentifier: app)?.isTerminated == false else { throw DesktopError("The app has closed.") }
        switch command {
        case .click(let point, let button, let count):
            try await reader.press(point, button: button, count: count)
        case .type(let text):
            if try await reader.insert(text) { return }
            let before = await reader.typedText()
            try await input.type(text, to: app)
            // Without this check a lost sentence would look like a written one.
            if before != nil, await !reader.hasChanged(from: before) { throw DesktopError(AccessibilityReader.needsFront) }
        case .press(let chord, let times):
            let code = await InputController.keyCode(for: chord)
            for _ in 0..<times {
                try Task.checkCancellation()
                if try await reader.shortcut(chord, code: code) { continue }
                if chord.key == "return", chord.modifiers.isEmpty, await reader.confirm() { continue }
                try await input.press(chord, times: 1, to: app)
            }
        case .scroll(let direction, let amount, let point):
            guard await reader.scroll(direction, amount: amount, at: point) else { throw DesktopError(AccessibilityReader.needsFront) }
        default: throw DesktopError(AccessibilityReader.needsFront)
        }
    }

    /// An app that hangs while it starts must not hang the request too.
    private static func launch(_ url: URL, _ settings: NSWorkspace.OpenConfiguration) async throws -> NSRunningApplication {
        let carried = Carried(settings)
        return try await limited(.seconds(20), or: "The app did not open.") { try await NSWorkspace.shared.openApplication(at: url, configuration: carried.value) }
    }

    private func open(_ url: URL, name: String) async throws -> NSRunningApplication {
        let front = NSWorkspace.shared.frontmostApplication
        let settings = NSWorkspace.OpenConfiguration()
        settings.activates = !isBehind
        let app: NSRunningApplication
        do { app = try await Self.launch(url, settings) }
        catch is CancellationError { throw CancellationError() }
        catch { throw DesktopError("\(name) could not be opened.") }
        try await arrive(app, front: front)
        return app
    }

    private func open(_ url: URL, in name: String?) async throws {
        let front = NSWorkspace.shared.frontmostApplication
        let settings = NSWorkspace.OpenConfiguration()
        settings.activates = !isBehind
        var browser: URL?
        if let name {
            guard let found = await AppFinder.shared.url(for: name) else { throw DesktopError("No app called \"\(name)\" is installed.") }
            browser = found
        }
        if let only = place.value.scope.onlyApp {
            // The default browser may be another app, which must not even be asked.
            guard let chosen = place.value.app.flatMap({ NSRunningApplication(processIdentifier: $0)?.bundleURL }) ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: only),
                  browser == nil || Bundle(url: browser!)?.bundleIdentifier == only else { throw DesktopError("Private mode is on. Only the chosen app may be used.") }
            browser = chosen
        }
        let app: NSRunningApplication
        do {
            let carried = Carried(settings), chosen = browser
            app = try await limited(.seconds(20), or: "The browser did not open.") {
                if let chosen { try await NSWorkspace.shared.open([url], withApplicationAt: chosen, configuration: carried.value) }
                else { try await NSWorkspace.shared.open(url, configuration: carried.value) }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { throw DesktopError("That address could not be opened\(name.map { " in \($0)" } ?? "").") }
        try await arrive(app, front: front)
        if isBehind { await bind(app) }
    }

    /// Look only once an app is really there, with a window. A browser can take seconds to start.
    private func arrive(_ app: NSRunningApplication, front: NSRunningApplication?) async throws {
        if isBehind { await reader.bind(to: app.processIdentifier, isBehind: true) }
        for _ in 0..<50 {
            if isBehind {
                // Some apps push themselves forward when they start. Yours comes back.
                if app.isActive, let front, front != app, let url = front.bundleURL {
                    let settings = NSWorkspace.OpenConfiguration()
                    settings.activates = true
                    _ = try? await Self.launch(url, settings)
                }
                if app.isFinishedLaunching, await reader.hasWindow() { return }
            } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier, app.isFinishedLaunching { return }
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    public func settle() async {
        if isLive, capture.live.isRunning {
            try? await Task.sleep(for: .milliseconds(60))
            await capture.live.settle()
            return
        }
        try? await Task.sleep(for: .milliseconds(90))
        guard Permission.screen.isGranted, let view = try? await view() else {
            try? await Task.sleep(for: .milliseconds(450))
            return
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(1_000)
        var previous = await capture.thumbprint(view)
        while clock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(70))
            let current = await capture.thumbprint(view)
            guard let a = previous, let b = current else { return }
            let changed = zip(a, b).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 10 ? 1 : 0) }
            // A blinking cursor or a clock is not worth waiting for.
            if changed < 12 { return }
            previous = current
        }
    }
}

/// A value that is safe to use from several threads.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func change(_ work: (inout Value) -> Void) { lock.withLock { work(&stored) } }
}

/// Knows which apps are installed.
public actor AppFinder {
    public static let shared = AppFinder()
    private var apps: [String: URL] = [:]
    private var scanned: Date?

    public func url(for name: String) -> URL? {
        scan()
        let key = Self.key(name)
        if let exact = apps[key] { return exact }
        // "Chrome" for "Google Chrome", but only when there is one candidate.
        let matches = apps.filter { $0.key.split(separator: " ").contains(Substring(key)) || $0.key.hasPrefix(key + " ") }
        return matches.count == 1 ? matches.first?.value : nil
    }

    public func names() -> Set<String> { scan(); return Set(apps.keys) }

    /// For a list to choose from, sorted by name.
    public func installed() -> [(id: String, name: String)] {
        scan()
        var seen: [String: String] = [:]
        for url in Set(apps.values) {
            guard let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier else { continue }
            seen[id] = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return seen.map { ($0.key, $0.value) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }

    private func scan() {
        if let scanned, Date.now.timeIntervalSince(scanned) < 60 { return }
        scanned = .now
        let manager = FileManager.default
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                       NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications"]
        for folder in folders {
            for file in (try? manager.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "app" {
                let shown = manager.displayName(atPath: file.path).replacingOccurrences(of: ".app", with: "")
                for name in [file.deletingPathExtension().lastPathComponent, shown] where apps[Self.key(name)] == nil { apps[Self.key(name)] = file }
            }
        }
        apps["finder"] = URL(filePath: "/System/Library/CoreServices/Finder.app")
        if let settings = apps["system settings"] { apps["settings"] = settings }
    }

    private static func key(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: ".app", with: "").trimmingCharacters(in: .whitespaces)
    }
}
