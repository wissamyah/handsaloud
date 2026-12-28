import AppKit
import ApplicationServices
import HandsaloudCore

/// Handsaloud's click-through windows, which hit testing must look past.
public enum OverlayWindows {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: Set<Int> = []
    public static var ids: Set<Int> {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Reads controls from the macOS accessibility tree.
///
/// Calls go to other apps and can block, so this runs on its own actor with short timeouts.
actor AccessibilityReader {
    private var handles: [Int: AXUIElement] = [:]
    private var prepared: Set<pid_t> = []
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private var lastOther: pid_t?
    /// The app a background or private task belongs to. Nil means whatever is in front.
    private var bound: pid_t?
    /// Working from behind: windows may be covered, and nothing may come forward.
    private var isBehind = false
    /// The app the numbered controls were read from.
    private var readPID: pid_t = 0
    /// The control that was checked last, so the one that is used is the one that was judged.
    private var checked: (point: ScreenPoint, node: AXUIElement)?

    /// Counts for every control. A limit on an app alone would not cover its windows, where the system waits for seconds.
    init() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25) }

    private static let maxElements = 160
    private static let maxTexts = 50
    private static let maxVisited = 4_000
    private static let budget: Duration = .milliseconds(700)

    struct Snapshot { var appName = "", bundleID = "", windowTitle = "", window: ScreenRect?, elements: [ScreenElement] = [], texts: [String] = [] }

    func bind(to pid: pid_t?, isBehind: Bool) {
        bound = pid
        self.isBehind = isBehind
        handles = [:]
        checked = nil
    }

    private func readingApp() -> NSRunningApplication? {
        guard let bound else { return frontApp() }
        // Once the chosen app has quit there is nothing to read. Another app is never a substitute.
        return NSRunningApplication(processIdentifier: bound).flatMap { $0.isTerminated ? nil : $0 }
    }

    /// Whoever would receive the keys.
    private func typingApp() -> NSRunningApplication? { isBehind ? readingApp() : frontApp() }

    /// The app that is worked in now, to stay with it in the background.
    func currentApp() -> pid_t? { frontApp()?.processIdentifier }

    // MARK: Reading the front window

    func snapshot() async -> Snapshot {
        handles = [:]
        checked = nil
        guard let app = readingApp() else { return Snapshot() }
        readPID = app.processIdentifier
        // Not even its window titles are read.
        if SafetyGate.isProtected(bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? "") {
            return Snapshot(appName: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "", texts: ["This app holds passwords, so nothing in it is shown to you."])
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        if prepared.insert(app.processIdentifier).inserted {
            // Electron apps build their tree only when asked.
            if AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
                try? await Task.sleep(for: .milliseconds(150))
            }
        }

        var result = Snapshot(appName: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "")
        guard let window = Self.window(of: root) else { return result }
        result.window = Self.frame(window).map(ScreenRect.init)
        result.windowTitle = Self.string(window, kAXTitleAttribute)
        let bounds = Self.frame(window) ?? .infinite
        let focused = Self.element(root, kAXFocusedUIElementAttribute)

        var queue: [AXUIElement] = [window]
        // An open menu or pop-up sits outside the window.
        if let focused, let menu = Self.enclosingMenu(of: focused) { queue.insert(menu, at: 0) }
        var next = 0
        let clock = ContinuousClock()
        let deadline = clock.now + Self.budget
        while next < queue.count, next < Self.maxVisited, result.elements.count < Self.maxElements, clock.now < deadline {
            let node = queue[next]
            next += 1
            let info = Self.read(node)
            let isVisible = info.frame.map { $0.width >= 3 && $0.height >= 3 && ($0.intersects(bounds) || info.role == "AXMenuItem") } ?? true
            if !isVisible { continue }

            if let frame = info.frame, let role = Self.roles[info.role] ?? (info.isPressable ? "button" : nil) {
                let label = Self.label(info, node)
                // Unlabelled groups are noise, but unlabelled fields and buttons are still useful.
                let id = result.elements.count + 1
                handles[id] = node
                let isSecure = info.subrole == kAXSecureTextFieldSubrole
                result.elements.append(ScreenElement(
                    id: id, role: info.subrole == "AXSearchField" ? "search field" : role, label: label,
                    value: isSecure || info.value == label ? "" : info.value,
                    frame: ScreenRect(frame), isFocused: focused.map { CFEqual($0, node) } ?? false,
                    isEnabled: info.isEnabled, isSecure: isSecure
                ))
                // Their children repeat the same label.
                if ["AXButton", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXSlider"].contains(info.role) { continue }
            } else if info.role == "AXStaticText" || info.role == "AXHeading" {
                let text = info.value.isEmpty ? info.title : info.value
                if text.count > 1, result.texts.count < Self.maxTexts { result.texts.append(text) }
                if info.role == "AXStaticText" { continue }
            }
            queue += info.children
        }
        return result
    }

    // MARK: Checking one control

    func locate(_ element: ScreenElement) -> LiveTarget? {
        guard let node = handles[element.id] else { return nil }
        let info = Self.read(node)
        guard !info.role.isEmpty, let frame = info.frame, frame.width > 0 else { return nil }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if isBehind {
            let live = target(node, info: info, point: center, pid: readPID)
            checked = (live.point, node)
            return live
        }
        // Another window may be covering it, in which case a click would land there instead.
        checked = nil
        let hit = describe(at: center)
        // Web content runs in a helper process, but belongs to the app it was read from.
        let pid = readPID
        if let hitPID = hit.pid, hitPID != pid {
            let app = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            // Web content runs in helper processes without an identity of their own. A different app is really in the way.
            let isCovered = !hit.target.isOwn && !app.isEmpty && !hit.target.bundleID.isEmpty && hit.target.bundleID != app
            return isCovered ? nil : hit.target
        }
        var live = target(node, info: info, point: center, pid: pid)
        // A sheet or pop-up of the same app may be on top. Both names count then, because the click goes to the upper one.
        if let top = checked?.node, !Self.isRelated(top, node), !hit.target.label.isEmpty, hit.target.label != live.label {
            live.label = live.label.isEmpty ? hit.target.label : "\(hit.target.label), over \(live.label)"
            if !["button", "link", "menu item"].contains(live.role) { live.role = hit.target.role }
            live.isSecure = live.isSecure || hit.target.isSecure
            if live.isSecure { live.value = "" }
        }
        return live
    }

    /// Whether one is inside the other, such as the text in a button.
    private static func isRelated(_ a: AXUIElement, _ b: AXUIElement) -> Bool {
        func isInside(_ inner: AXUIElement, _ outer: AXUIElement) -> Bool {
            var node: AXUIElement? = inner
            for _ in 0..<12 {
                guard let current = node else { return false }
                if CFEqual(current, outer) { return true }
                node = element(current, kAXParentAttribute)
            }
            return false
        }
        return isInside(a, b) || isInside(b, a)
    }

    func inspect(_ point: ScreenPoint) -> LiveTarget { describe(at: CGPoint(x: point.x, y: point.y)).target }

    func focus() -> LiveTarget {
        guard let app = typingApp() else { return LiveTarget(point: .init(x: 0, y: 0)) }
        var pid = app.processIdentifier, node: AXUIElement?
        if !isBehind, let holder = keyboardHolder(front: app) { (node, pid) = holder }
        if node == nil {
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.25)
            node = Self.element(root, kAXFocusedUIElementAttribute)
        }
        guard let node else { return blank(at: .zero, pid: pid) }
        let info = Self.read(node)
        let point = info.frame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
        var live = target(node, info: info, point: point, pid: pid)
        if live.role == "text", ["AXTable", "AXOutline", "AXList", "AXBrowser"].contains(info.role) { live.role = "list" }
        // A sheet counts before the window it belongs to.
        if let window = Self.element(node, kAXTopLevelUIElementAttribute) ?? Self.element(node, kAXWindowAttribute), let button = Self.element(window, kAXDefaultButtonAttribute) {
            live.defaultButton = Self.label(Self.read(button), button)
        }
        return live
    }

    /// Spotlight and similar panels take the keyboard without coming to the front.
    private func keyboardHolder(front: NSRunningApplication) -> (AXUIElement?, pid_t)? {
        guard let node = Self.element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(node, &pid) == .success, pid != ownPID else { return nil }
        if pid == front.processIdentifier { return (node, pid) }
        // A helper process, such as the one that draws web pages, stands for the app in front.
        let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        if id.isEmpty || id.hasPrefix("com.apple.WebKit") || front.bundleIdentifier.map({ id.hasPrefix($0) }) == true { return (node, front.processIdentifier) }
        return (node, pid)
    }

    private func describe(at point: CGPoint) -> (target: LiveTarget, pid: pid_t?) {
        var found: AXUIElement?
        var pid: pid_t = 0
        if isBehind {
            // Only the bound app is asked, however much covers it.
            guard let app = readingApp() else { return (LiveTarget(point: .init(x: point.x, y: point.y)), nil) }
            pid = app.processIdentifier
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.25)
            AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &found)
            return describe(found, at: point, pid: pid)
        }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        if AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, let found { AXUIElementGetPid(found, &pid) }
        if found == nil || pid == ownPID {
            // Either the app offers no accessibility, or the light trail is in the way.
            let owner = Self.windowOwner(at: point)
            guard let owner, owner != ownPID else { return (blank(at: point, pid: owner), owner) }
            let root = AXUIElementCreateApplication(owner)
            AXUIElementSetMessagingTimeout(root, 0.25)
            found = nil
            pid = owner
            AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &found)
        }
        // A helper process, such as the one that draws web pages, stands for the app that owns the window.
        let identity = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        if identity.isEmpty || identity.hasPrefix("com.apple.WebKit"), let owner = Self.windowOwner(at: point) { pid = owner }
        return describe(found, at: point, pid: pid)
    }

    private func describe(_ found: AXUIElement?, at point: CGPoint, pid: pid_t) -> (target: LiveTarget, pid: pid_t?) {
        guard var node = found else { return (blank(at: point, pid: pid), pid) }
        // A button often reports the text or image inside it. Walk up to the thing that reacts.
        var info = Self.read(node)
        for _ in 0..<4 where !(info.isPressable || Self.roles[info.role] != nil) {
            guard let parent = Self.element(node, kAXParentAttribute) else { break }
            let parentInfo = Self.read(parent)
            if parentInfo.isPressable || Self.roles[parentInfo.role] != nil { node = parent; info = parentInfo; break }
            if ["AXWindow", "AXWebArea", "AXScrollArea"].contains(parentInfo.role) { break }
            node = parent
        }
        let live = target(node, info: info, point: point, pid: pid)
        checked = (live.point, node)
        return (live, pid)
    }

    private func target(_ node: AXUIElement, info: Info, point: CGPoint, pid: pid_t) -> LiveTarget {
        var target = blank(at: point, pid: pid)
        target.frame = info.frame.map(ScreenRect.init)
        target.label = Self.label(info, node)
        target.role = info.subrole == "AXSearchField" ? "search field" : Self.roles[info.role] ?? (info.isPressable ? "button" : "text")
        target.isSecure = info.subrole == kAXSecureTextFieldSubrole
        if !target.isSecure, info.value != target.label { target.value = info.value }
        target.windowTitle = Self.element(node, kAXWindowAttribute).map { Self.string($0, kAXTitleAttribute) } ?? ""
        return target
    }

    private func blank(at point: CGPoint, pid: pid_t?) -> LiveTarget {
        let app = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        return LiveTarget(
            point: ScreenPoint(x: point.x, y: point.y), appName: app?.localizedName ?? "",
            bundleID: app?.bundleIdentifier ?? "", isOwn: pid == ownPID
        )
    }

    // MARK: Menus

    func choose(menu path: [String]) async throws {
        guard let app = typingApp() else { throw DesktopError("No app is in front.") }
        if let bound, app.processIdentifier != bound { throw DesktopError("Private mode is on, and another app is in front.") }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        guard let bar = Self.element(root, kAXMenuBarAttribute) else { throw DesktopError("\(app.localizedName ?? "This app") has no menu bar.") }
        var level = bar
        for (depth, name) in path.enumerated() {
            let items = Self.children(level).flatMap { Self.role($0) == kAXMenuRole ? Self.children($0) : [$0] }
            let titles = items.map { Self.string($0, kAXTitleAttribute) }
            guard let index = Self.bestMatch(name, in: titles) else {
                // History and window menus hold titles that web pages chose, so they are marked like everything on the screen.
                let options = titles.filter { !$0.isEmpty && $0 != "Apple" }.prefix(30).map { ScreenState.clean($0, 60) }.joined(separator: ", ")
                throw DesktopError("There is no \"\(name)\" there. The choices are: <screen>\(options)</screen>")
            }
            if depth == path.count - 1 {
                guard Self.bool(items[index], kAXEnabledAttribute) != false else { throw DesktopError("\"\(ScreenState.clean(titles[index], 60))\" is not available right now.") }
                let status = AXUIElementPerformAction(items[index], kAXPressAction as CFString)
                // Commands that open a dialog often time out although they worked.
                guard status == .success || status == .cannotComplete else { throw DesktopError("\"\(ScreenState.clean(titles[index], 60))\" could not be chosen.") }
                return
            }
            level = items[index]
        }
    }

    static func bestMatch(_ name: String, in titles: [String]) -> Int? {
        func key(_ text: String) -> String {
            text.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces)
        }
        let wanted = key(name)
        return titles.firstIndex { key($0) == wanted }
    }

    // MARK: Using controls from behind

    static let needsFront = "This cannot be done in the background. Try another control or a menu command, or use come_forward."

    /// Uses a control without the pointer.
    func press(_ point: ScreenPoint, button: MouseButton, count: Int) throws {
        if checked?.point != point { _ = describe(at: CGPoint(x: point.x, y: point.y)) }
        guard isBehind, let node = checked?.node, button == .left else { throw DesktopError(Self.needsFront) }
        let info = Self.read(node), actions = Self.actions(node)
        guard info.isEnabled else { throw DesktopError("That control is not available right now.") }
        AXUIElementSetMessagingTimeout(node, 1)
        if count > 1 {
            guard actions.contains("AXOpen") else { throw DesktopError(Self.needsFront) }
            try Self.act(node, "AXOpen")
        } else if Self.textRoles.contains(info.role) {
            guard AXUIElementSetAttributeValue(node, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { throw DesktopError(Self.needsFront) }
        } else if actions.contains(kAXPressAction) {
            try Self.act(node, kAXPressAction)
        } else {
            // Lists have rows to select rather than buttons to press.
            var row: AXUIElement? = node
            for _ in 0..<4 {
                guard let candidate = row else { break }
                if Self.role(candidate) == kAXRowRole, AXUIElementSetAttributeValue(candidate, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success { return }
                row = Self.element(candidate, kAXParentAttribute)
            }
            throw DesktopError(Self.needsFront)
        }
    }

    /// Puts text at the cursor. Returns false when the app offers no way, so keys can be tried.
    func insert(_ text: String) async throws -> Bool {
        guard let node = focusedNode() else { return false }
        let info = Self.read(node)
        guard info.subrole != kAXSecureTextFieldSubrole else { throw DesktopError("That is a password field. Ask the user to fill it in.") }
        let before = Self.wholeText(node)
        AXUIElementSetMessagingTimeout(node, 1)
        for attribute in [kAXSelectedTextAttribute, kAXValueAttribute] {
            // Replacing the whole value is safe only when there is nothing to lose.
            if attribute == kAXValueAttribute, before?.isEmpty != true { continue }
            var canSet: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(node, attribute as CFString, &canSet) == .success, canSet.boolValue,
                  AXUIElementSetAttributeValue(node, attribute as CFString, text as CFString) == .success else { continue }
            // Some apps say yes and do nothing.
            if before == nil { return true }
            if await hasChanged(from: before) { return true }
        }
        return false
    }

    /// The text of the field with the cursor, for checking that typing arrived.
    func typedText() -> String? { focusedNode().flatMap(Self.wholeText) }

    func hasChanged(from before: String?) async -> Bool {
        for _ in 0..<8 {
            if typedText() != before { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    /// Presses Return in a field the way the app itself would. False when it has no such action.
    func confirm() -> Bool {
        guard let node = focusedNode(), Self.actions(node).contains(kAXConfirmAction) else { return false }
        return (try? Self.act(node, kAXConfirmAction)) != nil
    }

    /// Chooses the menu command that belongs to a shortcut. False when there is none.
    func shortcut(_ chord: KeyChord, code: UInt16) throws -> Bool {
        guard chord.modifiers.contains(.command), let app = readingApp() else { return false }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        guard let bar = Self.element(root, kAXMenuBarAttribute) else { return false }
        // How menus describe modifiers: Command is assumed, the others are added.
        let wanted = (chord.modifiers.contains(.shift) ? 1 : 0) + (chord.modifiers.contains(.option) ? 2 : 0) + (chord.modifiers.contains(.control) ? 4 : 0)
        var queue = Self.children(bar), next = 0
        let deadline = ContinuousClock.now + .milliseconds(1_500)
        while next < queue.count, next < 1_500, ContinuousClock.now < deadline, !Task.isCancelled {
            let item = queue[next]
            next += 1
            queue += Self.children(item)
            guard Self.role(item) == kAXMenuItemRole, (Self.copy(item, kAXMenuItemCmdModifiersAttribute) as? Int) == wanted else { continue }
            let isSame = chord.key.count == 1 ? Self.string(item, kAXMenuItemCmdCharAttribute).lowercased() == chord.key
                : (Self.copy(item, kAXMenuItemCmdVirtualKeyAttribute) as? Int) == Int(code)
            guard isSame else { continue }
            guard Self.bool(item, kAXEnabledAttribute) != false else { throw DesktopError("\"\(ScreenState.clean(Self.string(item, kAXTitleAttribute), 60))\" is not available right now.") }
            try Self.act(item, kAXPressAction)
            return true
        }
        return false
    }

    /// Moves a scroll bar. False when the app shows none.
    func scroll(_ direction: ScrollDirection, amount: Int, at point: ScreenPoint?) -> Bool {
        var start = point.flatMap { point -> AXUIElement? in
            _ = describe(at: CGPoint(x: point.x, y: point.y))
            return checked?.node
        } ?? focusedNode()
        while let node = start, Self.role(node) != kAXScrollAreaRole { start = Self.element(node, kAXParentAttribute) }
        guard let area = start ?? readingApp().flatMap({ Self.window(of: AXUIElementCreateApplication($0.processIdentifier)) }).flatMap(Self.firstScrollArea) else { return false }
        let isVertical = direction == .up || direction == .down
        guard let bar = Self.element(area, isVertical ? kAXVerticalScrollBarAttribute : kAXHorizontalScrollBarAttribute),
              let value = Self.copy(bar, kAXValueAttribute) as? Double, let visible = Self.frame(area) else { return false }
        let contents = Self.children(area).compactMap(Self.frame).map { isVertical ? $0.height : $0.width }.max() ?? 0
        let hidden = max(contents - (isVertical ? visible.height : visible.width), 1)
        let step = min(Double(amount) * 80 / hidden, 1) * (direction == .down || direction == .right ? 1 : -1)
        return AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, min(max(value + step, 0), 1) as CFNumber) == .success
    }

    /// Whether the bound app has opened a window yet.
    func hasWindow() -> Bool { readingApp().map { Self.window(of: AXUIElementCreateApplication($0.processIdentifier)) != nil } ?? false }

    /// The frame of the window that is worked in, for taking its picture.
    func windowFrame() -> CGRect? { readingApp().flatMap { Self.window(of: AXUIElementCreateApplication($0.processIdentifier)) }.flatMap(Self.frame) }

    private func focusedNode() -> AXUIElement? {
        guard let app = typingApp() else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        return Self.element(root, kAXFocusedUIElementAttribute)
    }

    private static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]

    private static func act(_ node: AXUIElement, _ action: String) throws {
        let status = AXUIElementPerformAction(node, action as CFString)
        // Actions that open a dialog often time out although they worked.
        guard status == .success || status == .cannotComplete else { throw DesktopError(needsFront) }
    }

    private static func actions(_ node: AXUIElement) -> [String] {
        var names: CFArray?
        return AXUIElementCopyActionNames(node, &names) == .success ? names as? [String] ?? [] : []
    }

    private static func wholeText(_ node: AXUIElement) -> String? { copy(node, kAXValueAttribute) as? String }

    private static func window(of root: AXUIElement) -> AXUIElement? {
        element(root, kAXFocusedWindowAttribute) ?? element(root, kAXMainWindowAttribute) ?? (copy(root, kAXWindowsAttribute) as? [AXUIElement])?.first
    }

    private static func firstScrollArea(in window: AXUIElement) -> AXUIElement? {
        var queue = [window], next = 0
        while next < queue.count, next < 200 {
            let node = queue[next]
            next += 1
            if role(node) == kAXScrollAreaRole { return node }
            queue += children(node)
        }
        return nil
    }

    // MARK: What you did, while teaching a task

    /// The control under a click, and its window.
    func clicked(_ point: ScreenPoint) -> (target: LiveTarget, window: ScreenRect?) {
        let live = describe(at: CGPoint(x: point.x, y: point.y)).target
        return (live, checked.flatMap { Self.element($0.node, kAXWindowAttribute) }.flatMap(Self.frame).map(ScreenRect.init))
    }

    enum MenuPlace: Equatable { case none, opening, command([String]) }

    /// Whether a point is on a menu command, and how to reach it by name.
    func menu(at point: ScreenPoint) -> MenuPlace {
        var found: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, let node = found else { return .none }
        let kind = Self.role(node)
        if kind == kAXMenuBarItemRole { return .opening }
        guard kind == kAXMenuItemRole else { return .none }
        // An item that only opens a submenu is not a step of its own.
        if !Self.children(node).isEmpty { return .opening }
        var path = [Self.string(node, kAXTitleAttribute)], current = node
        for _ in 0..<12 {
            guard let parent = Self.element(current, kAXParentAttribute) else { return .none }
            let role = Self.role(parent)
            if role == kAXMenuBarRole { return path.contains("") ? .none : .command(path.reversed()) }
            if role == kAXMenuItemRole || role == kAXMenuBarItemRole { path.append(Self.string(parent, kAXTitleAttribute)) }
            current = parent
        }
        return .none
    }

    // MARK: Low-level access

    struct Info {
        var role = "", subrole = "", title = "", description = "", value = "", help = "", placeholder = ""
        var frame: CGRect?
        var isEnabled = true
        var children: [AXUIElement] = []
        var isPressable = false
    }

    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
        kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXChildrenAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute,
    ]

    /// One round trip for everything, which is far faster than asking for each attribute.
    private static func read(_ node: AXUIElement) -> Info {
        var info = Info()
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, attributes as CFArray, AXCopyMultipleAttributeOptions(), &raw) == .success,
              let values = raw as? [AnyObject], values.count == attributes.count else { return info }
        info.role = values[0] as? String ?? ""
        info.subrole = values[1] as? String ?? ""
        info.title = values[2] as? String ?? ""
        info.description = values[3] as? String ?? ""
        info.value = text(values[4])
        if let position = point(values[5]), let size = size(values[6]) { info.frame = CGRect(origin: position, size: size) }
        info.isEnabled = values[7] as? Bool ?? true
        info.children = values[8] as? [AXUIElement] ?? []
        info.help = values[9] as? String ?? ""
        info.placeholder = values[10] as? String ?? ""
        if roles[info.role] == nil, ["AXGroup", "AXImage", "AXStaticText", "AXUnknown"].contains(info.role) {
            var names: CFArray?
            if AXUIElementCopyActionNames(node, &names) == .success { info.isPressable = (names as? [String])?.contains(kAXPressAction) ?? false }
        }
        return info
    }

    private static func label(_ info: Info, _ node: AXUIElement) -> String {
        for text in [info.title, info.description, info.placeholder] where !text.isEmpty { return text }
        if let titled = element(node, kAXTitleUIElementAttribute) {
            let text = string(titled, kAXValueAttribute)
            if !text.isEmpty { return text }
        }
        if ["AXRow", "AXCell", "AXLink", "AXGroup", "AXButton"].contains(info.role) {
            let inside = innerText(info.children, depth: 0)
            if !inside.isEmpty { return inside }
        }
        if ["AXStaticText", "AXPopUpButton"].contains(info.role), !info.value.isEmpty { return info.value }
        return info.help
    }

    private static func innerText(_ children: [AXUIElement], depth: Int) -> String {
        guard depth < 3 else { return "" }
        var parts: [String] = []
        for child in children.prefix(6) {
            let info = read(child)
            let own = [info.value, info.title, info.description].first { !$0.isEmpty } ?? ""
            let text = own.isEmpty ? innerText(info.children, depth: depth + 1) : own
            if !text.isEmpty { parts.append(text) }
            if parts.joined().count > 100 { break }
        }
        return parts.joined(separator: ", ")
    }

    private static func enclosingMenu(of node: AXUIElement) -> AXUIElement? {
        var current = node
        for _ in 0..<4 {
            if role(current) == kAXMenuRole { return current }
            guard let parent = element(current, kAXParentAttribute) else { return nil }
            current = parent
        }
        return nil
    }

    private static func copy(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success ? value : nil
    }
    private static func element(_ node: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = copy(node, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    private static func string(_ node: AXUIElement, _ name: String) -> String { copy(node, name) as? String ?? "" }
    private static func bool(_ node: AXUIElement, _ name: String) -> Bool? { copy(node, name) as? Bool }
    private static func role(_ node: AXUIElement) -> String { string(node, kAXRoleAttribute) }
    private static func children(_ node: AXUIElement) -> [AXUIElement] { copy(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private static func frame(_ node: AXUIElement) -> CGRect? { read(node).frame }

    private static func text(_ value: AnyObject) -> String {
        if let string = value as? String { return String(string.prefix(400)) }
        if CFGetTypeID(value) != AXValueGetTypeID(), let number = value as? NSNumber { return number.stringValue }
        return ""
    }
    private static func point(_ value: AnyObject) -> CGPoint? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var result = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &result) ? result : nil
    }
    private static func size(_ value: AnyObject) -> CGSize? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var result = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &result) ? result : nil
    }

    /// The app being worked in. When Handsaloud's own window is in front, that is the app behind it.
    private func frontApp() -> NSRunningApplication? {
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            lastOther = front.processIdentifier
            return front
        }
        return lastOther.flatMap { NSRunningApplication(processIdentifier: $0) }
    }

    /// The app whose window is on top at a point, for apps without accessibility.
    static func windowOwner(at point: CGPoint) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in list {
            guard let box = window[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: box),
                  rect.contains(point), (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let id = window[kCGWindowNumber as String] as? Int, !OverlayWindows.ids.contains(id),
                  // The system draws a few invisible windows across the whole screen.
                  window[kCGWindowOwnerName as String] as? String != "Window Server" else { continue }
            return window[kCGWindowOwnerPID as String] as? pid_t
        }
        return nil
    }

    private static let roles: [String: String] = [
        "AXButton": "button", "AXLink": "link", "AXTextField": "text field", "AXTextArea": "text area", "AXSearchField": "search field",
        "AXCheckBox": "checkbox", "AXRadioButton": "radio button", "AXPopUpButton": "pop-up button", "AXMenuButton": "menu button",
        "AXMenuItem": "menu item", "AXComboBox": "combo box", "AXSlider": "slider", "AXTab": "tab", "AXRow": "row", "AXCell": "cell",
        "AXDisclosureTriangle": "disclosure", "AXIncrementor": "stepper", "AXSwitch": "switch", "AXDockItem": "dock item", "AXColorWell": "color well",
    ]
}

extension ScreenRect {
    init(_ rect: CGRect) { self.init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height) }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
