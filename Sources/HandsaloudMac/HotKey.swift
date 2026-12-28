import AppKit
import Carbon.HIToolbox

/// One system-wide shortcut, Control-Option-Space. It needs no permission.
@MainActor public final class HotKey {
    public var onPress: () -> Void = {}
    public var onRelease: () -> Void = {}
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    public init() {}

    /// Returns false when another app already uses the shortcut.
    public func register() -> Bool {
        var kinds = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return noErr }
            let isPress = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            // Carbon delivers these on the main thread.
            MainActor.assumeIsolated {
                let key = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
                isPress ? key.onPress() : key.onRelease()
            }
            return noErr
        }, 2, &kinds, context, &handler)
        let id = EventHotKeyID(signature: OSType(0x48414C4F), id: 1)
        return RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKey) == noErr
    }
}

/// Notices when you take over: Escape pressed twice, or a deliberate move of the mouse.
@MainActor public final class TakeoverMonitor {
    public var onEscapeTwice: () -> Void = {}
    public var onMouse: () -> Void = {}
    /// Mouse movement matters only while Handsaloud is using the pointer.
    public var watchesMouse = false { didSet { travel = 0 } }

    private var monitors: [Any] = []
    private var lastEscape = Date.distantPast
    private var travel = 0.0
    private var lastMove = Date.distantPast

    public init() {}

    public func start() {
        let kinds: NSEvent.EventTypeMask = [.keyDown, .mouseMoved, .leftMouseDragged, .leftMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) { monitors.append(local) }
    }

    private func handle(_ event: NSEvent) {
        guard !SyntheticInput.made(event) else { return }
        switch event.type {
        case .keyDown:
            guard event.keyCode == UInt16(kVK_Escape), !event.isARepeat else { return }
            if Date.now.timeIntervalSince(lastEscape) < 0.8 { lastEscape = .distantPast; onEscapeTwice() } else { lastEscape = .now }
        case .leftMouseDown:
            if watchesMouse { watchesMouse = false; onMouse() }
        default:
            guard watchesMouse else { return }
            if Date.now.timeIntervalSince(lastMove) > 0.4 { travel = 0 }
            lastMove = .now
            travel += hypot(event.deltaX, event.deltaY)
            // A nudge of the desk is not a takeover.
            if travel > 90 { watchesMouse = false; onMouse() }
        }
    }
}
