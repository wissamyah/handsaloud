import AppKit
import HandsaloudCore
import Observation
import SwiftUI

/// Where things are inside the floating panel.
@MainActor @Observable final class PanelLayout {
    /// Text goes above the orb when there is no room below it.
    var isFlipped = false
    var aim = SIMD2<Float>.zero
    var isHovering = false
    /// Small, in its resting place. In the notch it can still be listening or working.
    var isAsleep = true
    /// Asleep beside the camera instead of floating.
    var isInNotch = false
    /// Arrived there, so its glow stays inside the black.
    var isTucked = false
    /// With subtitles off, the orb is alone unless it needs you or you point at it.
    func showsCard(_ model: AppModel) -> Bool {
        !isAsleep && (model.configuration.needsText || isHovering || model.isTyping || model.approval != nil || model.teaching != nil || model.phase == .failed)
    }
    /// Nothing is going on. In the notch its colour says otherwise.
    func isIdle(_ model: AppModel) -> Bool { isAsleep && (!isInNotch || [.resting, .failed].contains(model.phase)) }
    static let orb: CGFloat = 300
    static let size = CGSize(width: 372, height: 640)
}

/// The floating orb. It stays above other apps without taking focus from them.
@MainActor final class OrbPanelController {
    let layout = PanelLayout()
    private let panel: GuardedPanel
    private let notchHome = NotchHome()
    private var tuck: Task<Void, Never>?
    private var restingPlace: SleepPlace
    private let model: AppModel
    private var monitors: [Any] = []
    private var dragOffset: CGPoint?
    private var aimEnds: Task<Void, Never>?
    private var nap: Task<Void, Never>?
    private var lastProblem = ""
    /// Since when it has been working out of sight without either of you speaking.
    private var behindSince: Date?
    /// Where the orb is, or is on its way to, in AppKit coordinates.
    private(set) var center = CGPoint.zero
    private static let positionKey = "orbSleeps"

    init(model: AppModel, openWindow: @escaping () -> Void) {
        self.model = model
        restingPlace = model.configuration.sleepPlace
        panel = GuardedPanel(contentRect: CGRect(origin: .zero, size: PanelLayout.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above the black of the notch.
        panel.level = NSWindow.Level(NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.title = "Handsaloud"
        panel.contentView = NSHostingView(rootView: HUDView(model: model, layout: layout, openWindow: openWindow, onDrag: { [weak self] in self?.drag($0) }))

        rest(on: NSScreen.main, animated: false)
        watchPointer()
        watchTyping()
        watchActivity()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.layout.isAsleep { self.rest(on: NSScreen.main, animated: false); return }
                // Its screen may be gone.
                let isOnScreen = NSScreen.screens.contains { $0.frame.contains(self.center) }
                let main = NSScreen.main?.visibleFrame ?? .zero
                self.place(center: isOnScreen ? self.center : CGPoint(x: main.midX, y: main.midY + 90), animated: false)
            }
        }
    }

    var isVisible: Bool { panel.isVisible }
    func show() {
        let wasHidden = !panel.isVisible
        panel.orderFrontRegardless()
        if wasHidden, layout.isAsleep { rest(on: NSScreen.main, animated: false) }
    }
    func hide() { panel.orderOut(nil); notchHome.close() }

    // MARK: Sleeping and waking

    /// Comes to the middle of the screen you are using.
    private func wake() {
        guard layout.isAsleep else { return }
        layout.isAsleep = false
        leaveNotch()
        let pointer = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main)?.visibleFrame ?? .zero
        // A little above the middle, which leaves room for the words underneath.
        place(center: CGPoint(x: screen.midX, y: max(screen.midY + 90, screen.minY + 380)), animated: true)
    }

    private func sleep() {
        layout.isAsleep = true
        layout.aim = .zero
        rest(on: NSScreen.screens.first { $0.frame.contains(center) }, animated: true)
        updateHover()
    }

    /// Goes to its resting place: into the notch if you chose that and there is one, otherwise floating.
    private func rest(on screen: NSScreen?, animated: Bool) {
        guard restingPlace == .notch, let notch = Notch.current else {
            leaveNotch()
            place(center: bed(on: screen), animated: animated)
            return
        }
        layout.isInNotch = true
        place(center: notch.bed, animated: animated)
        if panel.isVisible { notchHome.open(on: notch) }
        tuck?.cancel()
        tuck = Task { [layout] in
            if animated { try? await Task.sleep(for: .milliseconds(430)) }
            if !Task.isCancelled { layout.isTucked = true }
        }
    }

    private func leaveNotch() {
        tuck?.cancel()
        guard layout.isInNotch else { return }
        layout.isTucked = false
        layout.isInNotch = false
        notchHome.close()
    }

    /// The top of the screen, or wherever you dragged the sleeping orb.
    private func bed(on screen: NSScreen?) -> CGPoint {
        if let saved = UserDefaults.standard.string(forKey: Self.positionKey).map(NSPointFromString), NSScreen.screens.contains(where: { $0.frame.contains(saved) }) { return saved }
        let area = (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: area.midX, y: area.maxY)
    }

    private func watchActivity() {
        withObservationTracking {
            _ = (model.phase, model.isBusy, model.workPlace, model.teaching == nil, model.approval == nil, model.isConversing, model.isTyping, model.reply, model.step, model.problem, layout.isHovering, model.configuration.sleepPlace)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.settle()
                self?.watchActivity()
            }
        }
    }

    /// In the middle while there is something to do, then at rest once you have had time to read.
    private func settle() {
        if restingPlace != model.configuration.sleepPlace {
            restingPlace = model.configuration.sleepPlace
            // Shown at once, also while the settings are open, so you can see what you chose.
            if layout.isAsleep { panel.orderFrontRegardless(); rest(on: NSScreen.main, animated: true) }
        }
        // A lesson happens in the window, so the orb can stay asleep.
        let isActive = (![.resting, .failed].contains(model.phase) && model.lesson == nil) || model.isConversing || model.isBusy || model.isTyping
        // Work in the background leaves the middle of the screen to you.
        let isOutOfSight = model.isWorkingBehind && !model.isTyping
        behindSince = isOutOfSight ? behindSince ?? .now : nil
        // If you chose the notch, it leaves only to show you something.
        let staysInNotch = OrbTiming.staysInNotch(rests: restingPlace, hasNotch: Notch.current != nil, needsText: model.configuration.needsText,
                                                  isTyping: model.isTyping, isAsking: model.approval != nil, isTeaching: model.teaching != nil)
        let needsMiddle = isActive && !isOutOfSight && !staysInNotch
        let hasNews = !model.problem.isEmpty && model.problem != lastProblem
        lastProblem = model.problem
        if needsMiddle || hasNews { wake() }
        nap?.cancel()
        guard !layout.isAsleep, !needsMiddle, !layout.isHovering, dragOffset == nil else { return }
        let words = model.problem.isEmpty ? (model.reply.isEmpty ? model.step : model.reply) : model.problem
        let pause = OrbTiming.wait(words: words.count, workedBehind: behindSince.map { Date.now.timeIntervalSince($0) }, isConversing: model.isConversing)
        nap = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pause))
            if !Task.isCancelled { self?.sleep() }
        }
    }

    // MARK: Position

    private func place(center: CGPoint, animated: Bool, duration: Double = 0.5) {
        let screen = (NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main)?.visibleFrame ?? .zero
        var center = center
        let margin: CGFloat = layout.isAsleep ? 26 : 90
        if !layout.isInNotch {
            center.x = min(max(center.x, screen.minX + margin), screen.maxX - margin)
            center.y = min(max(center.y, screen.minY + margin), screen.maxY - margin)
        }
        let isFlipped = !layout.isAsleep && center.y - screen.minY < 380
        if isFlipped != layout.isFlipped {
            // Keep the orb still while the words change sides.
            layout.isFlipped = isFlipped
            panel.setFrame(frame(around: self.center), display: true)
        }
        self.center = center
        let frame = frame(around: center)
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func frame(around center: CGPoint) -> CGRect {
        let y = layout.isFlipped ? center.y - PanelLayout.orb / 2 : center.y + PanelLayout.orb / 2 - PanelLayout.size.height
        return CGRect(x: center.x - PanelLayout.size.width / 2, y: y, width: PanelLayout.size.width, height: PanelLayout.size.height)
    }

    private func drag(_ isMoving: Bool) {
        // The notch stays where it is. The floating place is kept for when you switch back.
        if layout.isInNotch { return }
        let pointer = NSEvent.mouseLocation
        guard isMoving else {
            dragOffset = nil
            // Dragging it while it sleeps moves its resting place.
            if layout.isAsleep { UserDefaults.standard.set(NSStringFromPoint(center), forKey: Self.positionKey) }
            settle()
            return
        }
        let offset = dragOffset ?? CGPoint(x: center.x - pointer.x, y: center.y - pointer.y)
        dragOffset = offset
        place(center: CGPoint(x: pointer.x + offset.x, y: pointer.y + offset.y), animated: false)
    }

    /// Steps aside when a target is underneath.
    func clear(_ point: ScreenPoint) async {
        let place = Self.flip(point)
        guard panel.isVisible, !layout.isInNotch, occupied.contains(place) else { return }
        let screen = (NSScreen.screens.first { $0.frame.contains(place) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let x = place.x > screen.midX ? screen.minX + 200 : screen.maxX - 200
        self.place(center: CGPoint(x: x, y: center.y), animated: true, duration: 0.16)
        try? await Task.sleep(for: .milliseconds(190))
    }

    /// Leans the orb towards a target for a moment.
    func aim(at point: CGPoint) {
        let delta = CGPoint(x: point.x - center.x, y: point.y - center.y), length = max(hypot(delta.x, delta.y), 1)
        layout.aim = SIMD2(Float(delta.x / length), Float(delta.y / length))
        aimEnds?.cancel()
        aimEnds = Task { [layout] in
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { layout.aim = .zero }
        }
    }

    /// Screen coordinates from the system start at the top left; AppKit starts at the bottom left.
    static func flip(_ point: ScreenPoint) -> CGPoint {
        CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
    }

    // MARK: Clicks pass through the glow

    private var occupied: CGRect {
        let orb = CGRect(x: center.x - 100, y: center.y - 100, width: 200, height: 200)
        if layout.isAsleep { return CGRect(x: center.x - 24, y: center.y - 24, width: 48, height: 48) }
        guard layout.showsCard(model) else { return orb }
        let text = CGRect(x: center.x - 170, y: layout.isFlipped ? center.y + 100 : center.y - 100 - textHeight, width: 340, height: textHeight)
        return orb.union(text)
    }
    private var textHeight: CGFloat { model.approval == nil ? 190 : 330 }

    private func watchPointer() {
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.updateHover() }
            return event
        }) { monitors.append(local) }
    }

    private func updateHover() {
        // The end of a drag can get lost. Without a pressed button there is none.
        if dragOffset != nil, NSEvent.pressedMouseButtons == 0 { drag(false) }
        guard dragOffset == nil else { return }
        let pointer = NSEvent.mouseLocation
        let isInside = layout.isInNotch ? Notch.current?.hitArea.contains(pointer) == true : hypot(pointer.x - center.x, pointer.y - center.y) < (layout.isAsleep ? 24 : 92) || (!layout.isAsleep && occupied.contains(pointer))
        if panel.ignoresMouseEvents == isInside { panel.ignoresMouseEvents = !isInside }
        if layout.isHovering != isInside {
            layout.isHovering = isInside
            if layout.isInNotch { notchHome.lean(isInside) }
        }
    }

    private func watchTyping() {
        withObservationTracking { _ = model.isTyping } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateTyping()
                self?.watchTyping()
            }
        }
    }

    private func updateTyping() {
        panel.acceptsTyping = model.isTyping
        if model.isTyping {
            panel.orderFrontRegardless()
            panel.makeKey()
        } else if panel.isKeyWindow {
            // Give the keyboard back to the app underneath.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }
}
