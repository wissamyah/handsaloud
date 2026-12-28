import HandsaloudMac
import MetalKit
import SwiftUI

extension EnvironmentValues {
    /// Draws one still orb, for images of the interface.
    @Entry var usesStillOrb = false
    /// A frame drawn elsewhere, for the moving picture in the README.
    @Entry var orbImage: CGImage?
}

/// The living orb.
struct OrbView: View {
    var model: AppModel
    var aim = SIMD2<Float>.zero
    var radius: Float = 0.36
    var isAsleep = false
    var isContained = false
    @Environment(\.usesStillOrb) private var usesStillOrb
    @Environment(\.orbImage) private var orbImage
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        Group {
            if let orbImage {
                Image(decorative: orbImage, scale: 2).resizable()
            } else if usesStillOrb {
                StillOrb(look: look, radius: radius)
            } else {
                MetalOrb(look: look, radius: radius, reducesMotion: reducesMotion, sound: { [weak model] in
                    MainActor.assumeIsolated { model?.sound ?? Sound() }
                })
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Handsaloud")
        .accessibilityValue(isAsleep ? "Asleep" : model.phase.title)
    }

    private var look: OrbLook { OrbLook(phase: isAsleep ? .resting : model.phase, aim: aim, isAsleep: isAsleep, isContained: isContained) }
}

private struct StillOrb: View {
    var look: OrbLook
    var radius: Float

    var body: some View {
        GeometryReader { space in
            if let image = draw(Int(space.size.width * 2)) { Image(decorative: image, scale: 2).resizable() }
        }
    }

    private func draw(_ size: Int) -> CGImage? {
        guard size > 0, let renderer = OrbRenderer() else { return nil }
        renderer.look = look
        renderer.radius = radius
        if look.phase == .speaking { renderer.sound = OrbRenderer.syllables() }
        if look.phase == .listening { renderer.sound = { Sound(level: 0.55, low: 0.6, mid: 0.5, high: 0.3) } }
        return renderer.still(size: size)
    }
}

private struct MetalOrb: NSViewRepresentable {
    var look: OrbLook
    var radius: Float
    var reducesMotion: Bool
    var sound: () -> Sound

    func makeCoordinator() -> OrbRenderer? { OrbRenderer() }

    func makeNSView(context: Context) -> MTKView {
        let view = ClickThroughMetalView(frame: .zero, device: OrbRenderer.shared)
        view.colorPixelFormat = .bgra8Unorm
        view.layer?.isOpaque = false
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        view.delegate = context.coordinator
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        guard let renderer = context.coordinator else { return }
        renderer.look = look
        renderer.radius = radius
        renderer.reducesMotion = reducesMotion
        renderer.sound = sound
        view.preferredFramesPerSecond = look.isAsleep ? 24 : look.phase == .resting || (look.isContained && look.phase == .listening) ? 30 : look.phase == .speaking ? 120 : 60
    }
}

/// Lets SwiftUI handle clicks, and stops drawing while nobody can see it.
private final class ClickThroughMetalView: MTKView {
    private var observer: NSObjectProtocol?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observer.map(NotificationCenter.default.removeObserver)
        guard let window else { isPaused = true; return }
        isPaused = false
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isPaused = self?.window?.occlusionState.contains(.visible) != true }
        }
    }
}
