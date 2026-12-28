import AppKit
import HandsaloudCore

/// Follows what you do while you teach a task. Runs only between "start" and "done".
@MainActor public final class RoutineWatcher {
    public var onEvent: (RoutineRecorder.Event) -> Void = { _ in }

    private enum Raw: Sendable {
        case down(ScreenPoint, MouseButton, count: Int)
        case up(ScreenPoint)
        case text(String)
        case key(KeyChord)
        case scroll(ScrollDirection, amount: Int, ScreenPoint)
    }

    private let reader = AccessibilityReader()
    private var monitor: Any?
    private var pipe: AsyncStream<Raw>.Continuation?
    private var work: Task<Void, Never>?
    private var travel = CGSize.zero

    public init() {}

    public var isRunning: Bool { monitor != nil }

    public func start() {
        stop()
        // What you do in Handsaloud's own windows never arrives here.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated { self?.note(event) }
        }
        let (stream, pipe) = AsyncStream.makeStream(of: Raw.self)
        self.pipe = pipe
        work = Task { [weak self, reader] in
            var wasOpening = false
            // One at a time, so the steps keep their order.
            for await raw in stream {
                guard let event = await Self.resolve(raw, with: reader, wasOpening: &wasOpening) else { continue }
                self?.onEvent(event)
            }
        }
    }

    /// Finishes what has already happened, then ends.
    public func finish() async {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pipe?.finish()
        await work?.value
        work = nil
    }

    public func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pipe?.finish()
        work?.cancel()
        work = nil
        travel = .zero
    }

    private func note(_ event: NSEvent) {
        guard !SyntheticInput.made(event), let place = event.cgEvent?.location else { return }
        let point = ScreenPoint(x: place.x, y: place.y)
        switch event.type {
        case .leftMouseDown: pipe?.yield(.down(point, .left, count: min(max(event.clickCount, 1), 3)))
        case .rightMouseDown: pipe?.yield(.down(point, .right, count: 1))
        case .leftMouseUp: pipe?.yield(.up(point))
        case .scrollWheel:
            travel.width += event.scrollingDeltaX
            travel.height += event.scrollingDeltaY
            let isVertical = abs(travel.height) >= abs(travel.width), distance = isVertical ? travel.height : travel.width
            let steps = Int(abs(distance) / 80)
            guard steps > 0 else { return }
            travel = .zero
            pipe?.yield(.scroll(isVertical ? (distance > 0 ? .up : .down) : (distance > 0 ? .left : .right), amount: steps, point))
        case .keyDown:
            if let raw = Self.key(event) { pipe?.yield(raw) }
        default: break
        }
    }

    private static func key(_ event: NSEvent) -> Raw? {
        var modifiers: Set<KeyChord.Modifier> = []
        let flags = event.modifierFlags
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        let written = event.characters ?? ""
        // Arrows and function keys report characters from a private range.
        let isWriting = !written.isEmpty && written.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) }
        if modifiers.isEmpty, isWriting { return .text(written) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        let letter = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if letter.count == 1, letter != "+", isWriting || !modifiers.isEmpty, KeyChord(letter) != nil { return .key(KeyChord(key: letter, modifiers: modifiers)) }
        return KeyChord.name(of: event.keyCode).map { .key(KeyChord(key: $0, modifiers: modifiers)) }
    }

    /// Finds out what was under the pointer. `wasOpening` remembers a menu that is being held open.
    private nonisolated static func resolve(_ raw: Raw, with reader: AccessibilityReader, wasOpening: inout Bool) async -> RoutineRecorder.Event? {
        switch raw {
        case .down(let point, let button, let count):
            switch await reader.menu(at: point) {
            case .opening: wasOpening = true; return nil
            case .command(let path): wasOpening = false; return .menu(path, await reader.focus())
            case .none: break
            }
            wasOpening = false
            let (target, window) = await reader.clicked(point)
            return .click(target, button: button, count: count, window: window)
        case .up(let point):
            // Pressing on a menu, sliding to a command and letting go is one choice.
            guard wasOpening, case .command(let path) = await reader.menu(at: point) else { return nil }
            wasOpening = false
            return .menu(path, await reader.focus())
        case .text(let text): return .text(text, await reader.focus())
        case .key(let chord): return .key(chord, await reader.focus())
        case .scroll(let direction, let amount, let point): return .scroll(direction, amount: amount, await reader.inspect(point))
        }
    }
}
