import AppKit
import HandsaloudMac

/// Windows that ignore clicks and keys made by Handsaloud, so it can never approve its own requests.
final class GuardedWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if SyntheticInput.made(event) { return }
        super.sendEvent(event)
    }
}

final class GuardedPanel: NSPanel {
    /// Takes the keyboard only while you type a request.
    var acceptsTyping = false

    override var canBecomeKey: Bool { acceptsTyping }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ event: NSEvent) {
        if SyntheticInput.made(event) { return }
        super.sendEvent(event)
    }
}
