import AppKit
import HandsaloudCore
import HandsaloudMac

/// Draws the light that leaves the orb and lands on whatever is being used.
@MainActor final class ReachOverlay {
    private var windows: [CGDirectDisplayID: NSWindow] = [:]
    private var hide: Task<Void, Never>?
    private var marks: [CALayer] = []

    /// - Parameters use AppKit screen coordinates.
    func reach(from start: CGPoint, to end: CGPoint) {
        guard let (window, root) = canvas(at: end) else { return }
        let a = window.convertPoint(fromScreen: start), b = window.convertPoint(fromScreen: end)
        let isCalm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !isCalm { filament(from: a, to: b, in: root) }
        landing(at: b, in: root, delay: isCalm ? 0 : 0.15)
        scheduleHide()
    }

    func mark(_ kind: MarkKind, at point: CGPoint, frame: CGRect?, note: String, from start: CGPoint) {
        guard let (window, root) = canvas(at: point) else { return }
        clearMarks()
        hide?.cancel()
        let place = window.convertPoint(fromScreen: point)
        filament(from: window.convertPoint(fromScreen: start), to: place, in: root)
        let box = frame.map { window.convertFromScreen($0) } ?? CGRect(x: place.x - 26, y: place.y - 26, width: 52, height: 52)
        let shape = CAShapeLayer()
        let outline = box.insetBy(dx: -7, dy: -7)
        shape.path = kind == .circle
            ? CGPath(ellipseIn: outline.insetBy(dx: -4, dy: -4), transform: nil)
            : CGPath(roundedRect: outline, cornerWidth: min(10, outline.height / 2), cornerHeight: min(10, outline.height / 2), transform: nil)
        shape.fillColor = nil
        shape.strokeColor = Self.amber
        shape.lineWidth = 2.5
        glow(shape, radius: 12)
        root.addSublayer(shape)
        marks.append(shape)
        let drawing = CABasicAnimation(keyPath: "strokeEnd")
        drawing.fromValue = 0
        drawing.duration = 0.5
        drawing.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shape.add(drawing, forKey: nil)
        if !note.isEmpty { marks.append(label(note, beside: outline, in: root)) }
    }

    func clearMarks() {
        marks.forEach { $0.removeFromSuperlayer() }
        marks = []
        scheduleHide()
    }

    // MARK: Drawing

    private static let amber = CGColor(srgbRed: 1, green: 0.70, blue: 0.33, alpha: 1)

    private func filament(from a: CGPoint, to b: CGPoint, in root: CALayer) {
        let distance = hypot(b.x - a.x, b.y - a.y)
        guard distance > 40 else { return }
        // Bend gently, always upward, like a thrown line.
        let normal = CGPoint(x: -(b.y - a.y) / distance, y: (b.x - a.x) / distance)
        let side: CGFloat = normal.y >= 0 ? 1 : -1, bend = min(distance * 0.22, 170) * side
        let path = CGMutablePath()
        path.move(to: a)
        path.addCurve(to: b, control1: CGPoint(x: a.x + (b.x - a.x) * 0.25 + normal.x * bend, y: a.y + (b.y - a.y) * 0.25 + normal.y * bend),
                      control2: CGPoint(x: a.x + (b.x - a.x) * 0.75 + normal.x * bend * 0.8, y: a.y + (b.y - a.y) * 0.75 + normal.y * bend * 0.8))
        for (width, alpha, color) in [(13.0, 0.18, Self.amber), (5.0, 0.55, Self.amber), (1.8, 1.0, CGColor(srgbRed: 1, green: 0.96, blue: 0.88, alpha: 1))] {
            let line = CAShapeLayer()
            line.path = path
            line.fillColor = nil
            line.strokeColor = color.copy(alpha: alpha)
            line.lineWidth = width
            line.lineCap = .round
            glow(line, radius: width > 10 ? 14 : 5)
            line.strokeStart = 1
            root.addSublayer(line)
            // The head races ahead and the tail follows, so the light travels.
            let head = CABasicAnimation(keyPath: "strokeEnd")
            head.fromValue = 0; head.toValue = 1; head.duration = 0.17
            head.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let tail = CABasicAnimation(keyPath: "strokeStart")
            tail.fromValue = 0; tail.toValue = 1; tail.beginTime = 0.13; tail.duration = 0.42
            tail.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.2, 1)
            tail.fillMode = .both
            play([head, tail], on: line, for: 0.56)
        }
        sparks(along: path, in: root)
    }

    private func sparks(along path: CGPath, in root: CALayer) {
        for index in 0..<14 {
            let spark = CALayer()
            let size = CGFloat.random(in: 2...4.5)
            spark.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            spark.cornerRadius = size / 2
            spark.backgroundColor = Self.amber
            glow(spark, radius: 5)
            spark.opacity = 0
            root.addSublayer(spark)
            let move = CAKeyframeAnimation(keyPath: "position")
            move.path = path
            move.calculationMode = .paced
            move.isAdditive = false
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 0]
            let drift = CABasicAnimation(keyPath: "transform.translation.y")
            drift.toValue = CGFloat.random(in: -26...26)
            let length = 0.32 + Double(index) * 0.022
            [move, fade, drift].forEach { $0.duration = length }
            move.timingFunction = CAMediaTimingFunction(name: .easeOut)
            play([move, fade, drift], on: spark, for: length)
        }
    }

    private func landing(at point: CGPoint, in root: CALayer, delay: Double) {
        for index in 0..<2 {
            let ring = CAShapeLayer()
            ring.path = CGPath(ellipseIn: CGRect(x: -24, y: -24, width: 48, height: 48), transform: nil)
            ring.position = point
            ring.fillColor = nil
            ring.strokeColor = Self.amber
            ring.lineWidth = index == 0 ? 2.5 : 1.2
            ring.opacity = 0
            glow(ring, radius: 9)
            root.addSublayer(ring)
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.15; grow.toValue = index == 0 ? 1.0 : 1.7
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 0]; fade.keyTimes = [0, 0.18, 1]
            [grow, fade].forEach { $0.duration = 0.55; $0.beginTime = delay + Double(index) * 0.07; $0.timingFunction = CAMediaTimingFunction(name: .easeOut) }
            play([grow, fade], on: ring, for: 0.65 + delay)
        }
    }

    private func label(_ text: String, beside box: CGRect, in root: CALayer) -> CALayer {
        let font = NSFont.systemFont(ofSize: 14, weight: .medium)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(red: 0.92, green: 0.96, blue: 1, alpha: 1)])
        let size = string.boundingRect(with: CGSize(width: 280, height: 200), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let card = CALayer()
        card.backgroundColor = CGColor(srgbRed: 0.024, green: 0.04, blue: 0.11, alpha: 0.92)
        card.cornerRadius = 10
        let width = ceil(size.width) + 24, height = ceil(size.height) + 18
        let y = box.minY - height - 12 > 8 ? box.minY - height - 12 : box.maxY + 12
        card.frame = CGRect(x: min(max(box.midX - width / 2, 12), root.bounds.width - width - 12), y: y, width: width, height: height)
        let words = CATextLayer()
        words.string = string
        words.isWrapped = true
        words.contentsScale = 2
        words.frame = CGRect(x: 12, y: 8, width: width - 20, height: height - 16)
        card.addSublayer(words)
        root.addSublayer(card)
        return card
    }

    private func glow(_ layer: CALayer, radius: CGFloat) {
        layer.shadowColor = CGColor(srgbRed: 1, green: 0.55, blue: 0.2, alpha: 1)
        layer.shadowRadius = radius
        layer.shadowOpacity = 1
        layer.shadowOffset = .zero
    }

    /// Plays once, then removes the layer.
    private func play(_ animations: [CAAnimation], on layer: CALayer, for duration: Double) {
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        layer.add(group, forKey: nil)
        CATransaction.commit()
    }

    // MARK: Windows

    private func canvas(at point: CGPoint) -> (NSWindow, CALayer)? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
        let window = windows[id] ?? {
            let window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.level = .statusBar
            window.hidesOnDeactivate = false
            window.canHide = false
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.contentView?.wantsLayer = true
            windows[id] = window
            return window
        }()
        window.setFrame(screen.frame, display: false)
        window.orderFrontRegardless()
        OverlayWindows.ids.formUnion(windows.values.map(\.windowNumber))
        guard let layer = window.contentView?.layer else { return nil }
        return (window, layer)
    }

    private func scheduleHide() {
        hide?.cancel()
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self, self.marks.isEmpty else { return }
            self.windows.values.forEach { $0.orderOut(nil) }
        }
    }
}
