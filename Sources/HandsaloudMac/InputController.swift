import AppKit
import Carbon.HIToolbox
import HandsaloudCore

/// Marks input made by Handsaloud, so the app can tell it apart from yours.
public enum SyntheticInput {
    static let tag: Int64 = 0x48_41_4C_4F // "HALO"

    public static func made(_ event: NSEvent) -> Bool { event.cgEvent.map(made) ?? false }
    static func made(_ event: CGEvent) -> Bool { event.getIntegerValueField(.eventSourceUserData) == tag }
}

/// Moves the pointer and presses keys.
actor InputController {
    private let source: CGEventSource? = {
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.userData = SyntheticInput.tag
        return source
    }()

    func click(_ point: ScreenPoint, button: MouseButton, count: Int) async throws {
        let place = CGPoint(x: point.x, y: point.y)
        try await glide(to: place)
        let (down, up, name): (CGEventType, CGEventType, CGMouseButton) = button == .left
            ? (.leftMouseDown, .leftMouseUp, .left) : (.rightMouseDown, .rightMouseUp, .right)
        for number in 1...count {
            try Task.checkCancellation()
            post(mouse: down, at: place, button: name, clicks: number)
            // Always release, even if cancelled in between.
            try? await Task.sleep(for: .milliseconds(24))
            post(mouse: up, at: place, button: name, clicks: number)
            if number < count { try await Task.sleep(for: .milliseconds(60)) }
        }
    }

    func drag(from start: ScreenPoint, to end: ScreenPoint) async throws {
        let (a, b) = (CGPoint(x: start.x, y: start.y), CGPoint(x: end.x, y: end.y))
        try await glide(to: a)
        post(mouse: .leftMouseDown, at: a)
        var last = a
        for step in 1...24 {
            if Task.isCancelled { break }
            let t = Self.ease(Double(step) / 24)
            last = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            post(mouse: .leftMouseDragged, at: last)
            try? await Task.sleep(for: .milliseconds(12))
        }
        try? await Task.sleep(for: .milliseconds(80))
        post(mouse: .leftMouseUp, at: last)
        try Task.checkCancellation()
    }

    func scroll(_ direction: ScrollDirection, amount: Int, at point: ScreenPoint?) async throws {
        if let point { try await glide(to: CGPoint(x: point.x, y: point.y)) }
        let (dy, dx): (Int32, Int32) = switch direction {
        case .up: (1, 0)
        case .down: (-1, 0)
        case .left: (0, 1)
        case .right: (0, -1)
        }
        // Small pixel steps look smooth and work in apps that ignore line scrolling.
        for _ in 0..<(amount * 4) {
            try Task.checkCancellation()
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: dy * 20, wheel2: dx * 20, wheel3: 0)
            event?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(7))
        }
    }

    /// - Parameter app: sends the keys to this app only, wherever it is.
    func press(_ chord: KeyChord, times: Int, to app: pid_t? = nil) async throws {
        let code = await Self.keyCode(for: chord)
        for _ in 0..<times {
            try Task.checkCancellation()
            key(CGKeyCode(code), flags: Self.flags(chord.modifiers), to: app)
            try await Task.sleep(for: .milliseconds(28))
        }
    }

    /// Types with Unicode events, so any language works on any keyboard layout.
    func type(_ text: String, to app: pid_t? = nil) async throws {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            if index > 0 { key(CGKeyCode(kVK_Return), flags: [], to: app); try await Task.sleep(for: .milliseconds(20)) }
            let characters = Array(line)
            for start in stride(from: 0, to: characters.count, by: 12) {
                try Task.checkCancellation()
                let units = Array(String(characters[start..<min(start + 12, characters.count)]).utf16)
                for isDown in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                    event?.flags = []
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    send(event, to: app)
                }
                try await Task.sleep(for: .milliseconds(9))
            }
        }
    }

    // MARK: Events

    private func glide(to end: CGPoint) async throws {
        let start = CGEvent(source: nil)?.location ?? end
        let distance = hypot(end.x - start.x, end.y - start.y)
        let steps = max(Int(min(distance / 40, 16)), 1)
        for step in 1...steps {
            try Task.checkCancellation()
            let t = Self.ease(Double(step) / Double(steps))
            post(mouse: .mouseMoved, at: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
            try await Task.sleep(for: .milliseconds(8))
        }
    }

    private static func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    private func post(mouse type: CGEventType, at point: CGPoint, button: CGMouseButton = .left, clicks: Int = 1) {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        // Ignore modifiers the person happens to be holding.
        event?.flags = []
        event?.post(tap: .cghidEventTap)
    }

    private func send(_ event: CGEvent?, to app: pid_t?) {
        if let app { event?.postToPid(app) } else { event?.post(tap: .cghidEventTap) }
    }

    private func key(_ code: CGKeyCode, flags: CGEventFlags, to app: pid_t? = nil) {
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
            event?.flags = flags
            send(event, to: app)
        }
    }

    private static func flags(_ modifiers: Set<KeyChord.Modifier>) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }

    /// Finds the key that produces a character on the current layout, so Command-A works on AZERTY too.
    /// macOS answers questions about the layout only on the main thread, and stops the app otherwise.
    @MainActor static func keyCode(for chord: KeyChord) -> UInt16 {
        guard chord.key.count == 1, let wanted = chord.key.first, wanted.isLetter || wanted.isPunctuation || wanted.isSymbol,
              let layout = layoutMap()[wanted] else { return chord.keyCode }
        return layout
    }

    @MainActor private static func layoutMap() -> [Character: UInt16] {
        guard let input = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var map: [Character: UInt16] = [:]
        data.withUnsafeBytes { raw in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for code in UInt16(0)..<51 {
                var dead: UInt32 = 0, length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters)
                if status == noErr, length == 1, let scalar = UnicodeScalar(characters[0]) {
                    let character = Character(scalar)
                    if map[character] == nil { map[character] = code }
                }
            }
        }
        return map
    }
}
