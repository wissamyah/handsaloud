import AppKit
import Observation
import SwiftUI

/// The camera housing at the top of a MacBook screen.
struct Notch: Equatable {
    /// In AppKit screen coordinates. Its upper edge is the edge of the screen.
    let frame: CGRect

    /// Nil when no connected screen has one, for example with the lid closed.
    @MainActor static var current: Notch? {
        for screen in NSScreen.screens where screen.safeAreaInsets.top > 0 {
            guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { continue }
            let start = screen.frame.minX + left.width, end = screen.frame.maxX - right.width, height = screen.safeAreaInsets.top
            if end > start { return Notch(frame: CGRect(x: start, y: screen.frame.maxY - height, width: end - start, height: height)) }
        }
        return nil
    }

    static let wing: CGFloat = 46
    /// Beside the camera, on the left. Menu bar icons fill the right side first.
    var bed: CGPoint { CGPoint(x: frame.minX - Self.wing / 2 + 2, y: frame.midY) }
    var hitArea: CGRect { CGRect(x: frame.minX - Self.wing, y: frame.minY, width: Self.wing, height: frame.height + 1) }
}

/// Black glass that grows out of the notch, so that the sleeping orb seems to live inside it.
/// The notch itself has no pixels, so the orb rests just beside it.
@MainActor final class NotchHome {
    @MainActor @Observable final class State {
        var wing: CGFloat = 0
        var height: CGFloat = 32
    }

    private let state = State()
    private let panel: NSPanel
    private var closing: Task<Void, Never>?
    static let room: CGFloat = 40

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.title = "Handsaloud notch"
        panel.contentView = NSHostingView(rootView: NotchGlass(state: state))
    }

    func open(on notch: Notch) {
        closing?.cancel()
        state.height = notch.frame.height
        // Reaches under the camera, so there is never a gap between the two blacks.
        let left = notch.frame.minX - Notch.wing - Self.room
        panel.setFrame(CGRect(x: left, y: notch.frame.minY, width: notch.frame.midX - left, height: notch.frame.height), display: true)
        panel.orderFrontRegardless()
        move(to: Notch.wing, .spring(duration: 0.50, bounce: 0.28))
    }

    /// Leans out a little under the pointer.
    func lean(_ isLeaning: Bool) { move(to: Notch.wing + (isLeaning ? 8 : 0), .spring(duration: 0.30, bounce: 0.30)) }

    func close() {
        closing?.cancel()
        move(to: 0, .spring(duration: 0.34, bounce: 0))
        closing = Task { [panel] in
            try? await Task.sleep(for: .milliseconds(420))
            if !Task.isCancelled { panel.orderOut(nil) }
        }
    }

    private func move(to wing: CGFloat, _ animation: Animation) {
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation) { state.wing = wing }
    }
}

private struct NotchGlass: View {
    var state: NotchHome.State

    var body: some View {
        GeometryReader { space in
            // The window ends in the middle of the notch.
            WingShape(wing: state.wing, inner: space.size.width - Notch.wing - NotchHome.room).fill(.black)
        }
        .accessibilityHidden(true)
    }
}

/// Follows the outline of the camera housing: flared where it meets the edge of the screen, round below.
struct WingShape: Shape {
    var wing: CGFloat
    /// How much of the shape lies under the camera.
    var inner: CGFloat
    var animatableData: CGFloat { get { wing } set { wing = newValue } }

    func path(in rect: CGRect) -> Path {
        let wing = max(wing, 0), grown = min(wing / 24, 1)
        let left = rect.maxX - inner - wing, flare = 6 * grown, corner = 10 * grown
        var path = Path()
        path.move(to: CGPoint(x: left - flare, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.minY + flare), control: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: left, y: rect.maxY - corner))
        path.addQuadCurve(to: CGPoint(x: left + corner, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
