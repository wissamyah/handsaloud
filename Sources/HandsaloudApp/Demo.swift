#if DEBUG
import AppKit
import HandsaloudCore
import HandsaloudMac
import SwiftUI
import UniformTypeIdentifiers

/// Draws the moving picture in the README: `swift run Handsaloud --render <folder> demo`.
/// The panel is the real one. The conversation beside it is an example.
@MainActor enum Demo {
    private static let size = CGSize(width: 860, height: 540), rate = 10.0, length = 14.0
    private static let request = "Tell Dana I’m running ten minutes late", message = "Running ten minutes late, sorry!"

    static func render(to folder: URL) {
        let model = AppModel(loader: ConfigurationLoader(environment: [:], bundleURL: folder, supportDirectory: folder.appending(path: "none")))
        let layout = PanelLayout()
        layout.isAsleep = false
        let count = Int(length * rate)
        guard let orb = OrbRenderer(),
              let output = CGImageDestinationCreateWithURL(folder.appending(path: "demo.gif") as CFURL, UTType.gif.identifier as CFString, count, nil) else { return }
        CGImageDestinationSetProperties(output, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        orb.radius = 0.40

        let host = NSHostingView(rootView: AnyView(EmptyView()))
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        var shown = ""
        for frame in 0..<count {
            let time = Double(frame) / rate
            let phase = phase(at: time)
            let words = request.split(separator: " "), heard = words.prefix(Int(max(time - 0.9, 0) / 0.32)).joined(separator: " ")
            // Only when something changed, so that the panel moves as it does in the app.
            let state = "\(phase)\(phase == .listening ? heard : "")\(time > 9)"
            if state != shown {
                shown = state
                switch phase {
                case .listening: model.stage(.listening, heard: heard)
                case .thinking: model.stage(.thinking, heard: request)
                case .acting: model.stage(.acting, step: time < 9 ? "Type “\(message)” in “Message”" : "Press Return")
                case .asking: model.stage(.asking, approval: ApprovalRequest(title: "Press Return", reason: "This sends a message in Messages.", detail: message, point: nil))
                case .speaking: model.stage(.speaking, reply: "Sent. Dana knows you’re ten minutes behind.")
                default: model.stage(.resting)
                }
            }
            orb.look = OrbLook(phase: phase, aim: phase == .acting ? [-0.9, -0.35] : .zero)
            let talk = Float(max(0, 0.42 + 0.34 * sin(time * 7.3) + 0.22 * sin(time * 12.1)))
            orb.sound = { [.listening, .speaking].contains(phase) ? Sound(level: talk, low: talk, mid: talk * 0.8, high: talk * 0.5) : Sound() }
            let image = orb.still(size: 600, seconds: Float(1 / rate))
            host.rootView = AnyView(Scene(model: model, layout: layout, time: time).environment(\.orbImage, image).frame(width: size.width, height: size.height))
            RunLoop.main.run(until: .now + 1 / rate)
            guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            picture.size = size
            host.cacheDisplay(in: host.bounds, to: picture)
            if let flat = picture.cgImage {
                CGImageDestinationAddImage(output, flat, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 1 / rate]] as CFDictionary)
            }
            if [20, 40, 53, 80, 100, 118].contains(frame) { try? picture.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "demo-\(frame).png")) }
        }
        window.orderOut(nil)
        CGImageDestinationFinalize(output)
    }

    private static func phase(at time: Double) -> Phase {
        switch time {
        case ..<0.7: .resting
        case ..<3.8: .listening
        case ..<4.9: .thinking
        case ..<7.0: .acting
        case ..<9.8: .asking
        case ..<10.8: .acting
        case ..<13.2: .speaking
        default: .resting
        }
    }

    private struct Scene: View {
        var model: AppModel
        var layout: PanelLayout
        var time: Double

        private var typed: String { time < 5.3 || time >= 10.2 ? "" : String(message.prefix(Int((time - 5.3) * 28))) }
        private static let orb = CGPoint(x: 658, y: 150), field = CGPoint(x: 210, y: 456)

        var body: some View {
            ZStack(alignment: .topLeading) {
                Color(hex: 0x0B1230)
                chat.frame(width: 420, height: 440).offset(x: 32, y: 50)
                HUDView(model: model, layout: layout, openWindow: {}, onDrag: { _ in }).frame(height: size.height, alignment: .top).offset(x: 472, y: 0)
                thread(since: time - 5.0)
                thread(since: time - 9.9)
            }
            .clipped()
        }

        private var chat: some View {
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { Circle().fill(Color(hex: $0)).frame(width: 11, height: 11) }
                    Spacer()
                }
                .overlay { Text("Dana").font(.system(size: 14, weight: .semibold)).foregroundStyle(.black) }
                .padding(.horizontal, 14).frame(height: 42).background(Color(hex: 0xECEEF3))
                VStack(spacing: 10) {
                    bubble("Lunch at one?", isMine: false)
                    bubble("Yes! See you at the café.", isMine: true)
                    bubble("Great, I’ll get us a table.", isMine: false)
                    if time >= 10.2 { bubble(message, isMine: true) }
                    Spacer(minLength: 0)
                }
                .padding(16)
                HStack {
                    Text(typed.isEmpty ? "Message" : typed).font(.system(size: 14)).foregroundStyle(typed.isEmpty ? Color.gray : .black)
                    Spacer()
                }
                .padding(.horizontal, 14).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 17, style: .circular).stroke(Color(hex: 0xC9CEDA), lineWidth: 1))
                .padding(.horizontal, 14).padding(.bottom, 16)
            }
            .background(.white)
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
        }

        private func bubble(_ text: String, isMine: Bool) -> some View {
            HStack {
                if isMine { Spacer() }
                Text(text).font(.system(size: 14)).foregroundStyle(isMine ? .white : .black)
                    .padding(.horizontal, 13).padding(.vertical, 8)
                    .background(isMine ? Color(hex: 0x2F6BFF) : Color(hex: 0xE8EAF0), in: .rect(cornerRadius: 17, style: .continuous))
                if !isMine { Spacer() }
            }
        }

        /// The light that travels to what is being used, a little slower than in the app so it survives ten frames a second.
        @ViewBuilder private func thread(since elapsed: Double) -> some View {
            if elapsed >= 0, elapsed < 0.95 {
                let head = min(elapsed / 0.3 + 0.35, 1), tail = max((elapsed - 0.35) / 0.55, 0)
                let path = Path { path in
                    path.move(to: Self.orb)
                    path.addCurve(to: Self.field, control1: CGPoint(x: 560, y: 60), control2: CGPoint(x: 270, y: 180))
                }
                ForEach([(12.0, 0.2), (5.0, 0.6), (2.0, 1.0)], id: \.0) { width, strength in
                    path.trimmedPath(from: min(tail, head), to: head)
                        .stroke(width == 2 ? Color(hex: 0xFFF5E0) : Theme.filament, style: StrokeStyle(lineWidth: width, lineCap: .round))
                        .opacity(strength)
                }
                if elapsed > 0.2 {
                    Circle().stroke(Theme.filament, lineWidth: 2.5).frame(width: 60, height: 60).scaleEffect(elapsed).opacity(1.1 - elapsed)
                        .position(Self.field)
                }
            }
        }
    }
}
#endif
