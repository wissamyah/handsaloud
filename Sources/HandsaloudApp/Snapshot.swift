#if DEBUG
import AppKit
import HandsaloudCore
import HandsaloudMac
import SwiftUI
import UniformTypeIdentifiers

/// Renders the interface to image files: `swift run Handsaloud --render <folder> [orb|window|settings|panel|demo]`.
@MainActor enum Snapshot {
    /// Draws only pictures whose name begins with this.
    private static var part = ""

    static func render(to folder: String, part: String = "") {
        self.part = part
        let folder = URL(filePath: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if part.isEmpty || part == "orb" { drawOrbs(folder) }
        if part.isEmpty || part == "demo" { Demo.render(to: folder) }
        if ["orb", "demo"].contains(part) { return }

        let model = AppModel(loader: ConfigurationLoader(environment: [:], bundleURL: folder, supportDirectory: folder.appending(path: "none")))
        let trail = [
            Activity(kind: .request, text: "Move my dentist appointment to Thursday at three"),
            Activity(kind: .reply, text: "Opening Calendar and looking for it."),
            Activity(kind: .step, text: "Open Calendar"), Activity(kind: .step, text: "Click “Dentist”"),
            Activity(kind: .step, text: "Type “Thursday 3 PM” in “Date”"),
            Activity(kind: .reply, text: "Done. The dentist is now on Thursday at three."),
            Activity(kind: .request, text: "Tell Dana I might be late"),
            Activity(kind: .reply, text: "I’ll write to Dana in Messages."),
            Activity(kind: .step, text: "Type “Running ten minutes late, sorry!” in “Message”"),
            Activity(kind: .step, text: "Press Return", state: .running),
        ]
        let question = ApprovalRequest(title: "Press Return", reason: "This sends a message in Messages.", detail: "Running ten minutes late, sorry!", point: nil)

        model.stage(.resting); window(model, folder, "window-ready")
        model.stage(.listening, heard: "Tell Dana I might be", activity: Array(trail.prefix(6)), spent: 0.02); window(model, folder, "window-listening")
        model.stage(.thinking, heard: "Tell Dana I might be late", activity: Array(trail.prefix(7)), spent: 0.02); window(model, folder, "window-thinking")
        model.stage(.asking, activity: trail, approval: question, spent: 0.03); window(model, folder, "window-asking")
        model.stage(.resting, isSetUp: false); window(model, folder, "window-setup")

        for page in SettingsPage.allCases {
            model.stage(.resting)
            model.settingsPage = page
            window(model, folder, "settings-\(page.rawValue.lowercased())")
        }
        var library = Library()
        _ = library.memory.remember("Dana is my dentist", kind: .person)
        _ = library.memory.remember("I like short replies", kind: .preference)
        for _ in 0..<4 { library.memory.used("Calendar", bundleID: "com.apple.iCal"); library.memory.used("Numbers", bundleID: "com.apple.Numbers") }
        func step(_ kind: RoutineStep.Kind) -> RoutineStep { RoutineStep(kind: kind, app: "Numbers", bundleID: "com.apple.Numbers") }
        let steps = [step(.open), step(.click(label: "Sales", role: "tab", button: "left", count: 1, x: 0.5, y: 0.5)), step(.menu(["File", "Export To", "PDF…"])), step(.press("return"))]
        _ = library.routines.save(Routine(name: "Weekly report", steps: steps))
        _ = library.schedules.add(Schedule(title: "Morning overview", request: "Open my calendar and tell me what’s on", rule: .weekly(hour: 9, minute: 0, days: [2, 3, 4, 5, 6])))
        model.stage(.resting, library: library)
        for (page, name) in [(SettingsPage.tasks, "settings-tasks-full"), (.memory, "settings-memory-full")] { model.settingsPage = page; window(model, folder, name) }
        model.stage(.resting, settings: ["HANDSALOUD_TOOLS": "true"]); model.settingsPage = .tools; window(model, folder, "settings-tools-on")
        model.settingsPage = nil
        let teaching = AppModel.Teaching(name: "Weekly report", steps: steps)
        model.stage(.resting, teaching: teaching); window(model, folder, "window-teaching")
        model.settingsPage = .voice
        model.stage(.resting, wakes: true); window(model, folder, "settings-names")
        var lesson = NameLesson(name: "Nova")
        lesson.add("Nova"); lesson.add("No va")
        model.stage(.resting, wakes: true, lesson: lesson); window(model, folder, "settings-lesson")
        model.stage(.resting)
        model.settingsPage = nil

        let layout = PanelLayout()
        layout.isAsleep = false
        func panel(_ name: String) {
            shoot(HUDView(model: model, layout: layout, openWindow: {}, onDrag: { _ in }), PanelLayout.size, folder, "panel-\(name)", clear: true)
        }
        model.stage(.resting); panel("ready")
        model.stage(.listening, heard: "Find the invoice from last week and"); panel("listening")
        model.stage(.speaking, reply: "I found two invoices from last week. The newest one is from Friday."); panel("speaking")
        layout.aim = [-0.8, 0.5]
        model.stage(.acting, step: "Click “Downloads”"); panel("acting")
        layout.aim = .zero
        model.stage(.asking, approval: question); panel("asking")
        model.stage(.failed); panel("failed")
        model.stage(.resting); model.isTyping = true; panel("typing"); model.isTyping = false
        model.stage(.speaking, reply: "Not shown.", subtitles: false); panel("no-subtitles")
        model.stage(.asking, approval: question, subtitles: false); panel("no-subtitles-asking")
        model.stage(.resting)
        model.stage(.resting, teaching: teaching); panel("teaching")
        model.stage(.asking, approval: ApprovalRequest(title: "Another program wants to use your Mac", reason: "It calls itself “Claude Code”. This is what it asks for.", detail: "Export the open Numbers file as a PDF to Downloads", point: nil)); panel("tool-asks")
        let long = (1...12).map { "Step \($0): open the next file and copy its first line." }.joined(separator: "\n")
        // The tallest a question can get. The buttons must still fit.
        model.stage(.asking, approval: ApprovalRequest(title: "Type “Step 1: open the next file and copy its first line, th…” in “A field with quite a long name that goes on and on”", reason: "This types a command into an app with a long name.", detail: long, point: nil)); panel("asks-long")
        model.stage(.resting)
        layout.isAsleep = true
        panel("asleep")
    }

    private static func drawOrbs(_ folder: URL) {
        for phase in Phase.allCases {
            guard let orb = OrbRenderer() else { return }
            orb.look = OrbLook(phase: phase, aim: phase == .acting ? [0.8, 0.6] : .zero)
            orb.radius = 0.46
            if phase == .speaking { orb.sound = OrbRenderer.syllables() }
            if phase == .listening { orb.sound = { Sound(level: 0.6, low: 0.6, mid: 0.5, high: 0.3) } }
            if let image = orb.still(size: 720) { save(NSBitmapImageRep(cgImage: image), folder, "orb-\(phase.rawValue)") }
        }

        animate(folder)
    }

    /// A short loop through the states, for the README.
    private static func animate(_ folder: URL) {
        let size = 400, rate = 20
        let scenes: [(Phase, Int, SIMD2<Float>)] = [(.resting, 18, .zero), (.listening, 34, .zero), (.thinking, 34, .zero), (.acting, 24, [0.9, 0.35]), (.speaking, 32, .zero), (.resting, 14, .zero)]
        let file = folder.appending(path: "orb.gif") as CFURL
        let count = scenes.reduce(0) { $0 + $1.1 }
        guard let orb = OrbRenderer(), let output = CGImageDestinationCreateWithURL(file, UTType.gif.identifier as CFString, count, nil) else { return }
        CGImageDestinationSetProperties(output, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        orb.radius = 0.46
        var frame = 0
        for (phase, length, aim) in scenes {
            orb.look = OrbLook(phase: phase, aim: aim)
            for _ in 0..<length {
                frame += 1
                let beat = Float(frame) / Float(rate)
                let talk = max(0, 0.42 + 0.34 * sin(beat * 7.3) + 0.22 * sin(beat * 12.1))
                orb.sound = { [.listening, .speaking].contains(phase) ? Sound(level: talk, low: talk, mid: talk * 0.8, high: talk * 0.5) : Sound() }
                guard let image = orb.still(size: size, seconds: 1 / Float(rate)),
                      let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
                let area = CGRect(x: 0, y: 0, width: size, height: size)
                canvas.setFillColor(CGColor(srgbRed: 0.024, green: 0.039, blue: 0.11, alpha: 1))
                canvas.fill(area)
                canvas.draw(image, in: area)
                if let flat = canvas.makeImage() {
                    CGImageDestinationAddImage(output, flat, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 1 / Double(rate)]] as CFDictionary)
                }
            }
        }
        CGImageDestinationFinalize(output)
    }

    private static func window(_ model: AppModel, _ folder: URL, _ name: String) {
        shoot(MainView(model: model), CGSize(width: 1000, height: 700), folder, name)
    }

    private static func shoot(_ view: some View, _ size: CGSize, _ folder: URL, _ name: String, clear: Bool = false) {
        guard part.isEmpty || name.hasPrefix(part) else { return }
        let host = NSHostingView(rootView: view.environment(\.usesStillOrb, true).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        if clear { window.isOpaque = false; window.backgroundColor = .clear }
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.main.run(until: .now + 0.6)
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        image.size = size
        host.cacheDisplay(in: host.bounds, to: image)
        save(image, folder, name)
        window.orderOut(nil)
    }

    private static func save(_ image: NSBitmapImageRep, _ folder: URL, _ name: String) {
        try? image.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
    }
}
#endif
