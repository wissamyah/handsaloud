import AppKit

// A harmless window for scripts/check.sh to look at. It changes colour every second.
@MainActor final class Practice: NSObject, NSApplicationDelegate {
    private let window = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 480, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let label = NSTextField(labelWithString: "Pressed 0 times")
    private var count = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        let field = NSTextField(string: "")
        field.placeholderString = "Notes"
        let stack = NSStackView(views: [label, NSButton(title: "Add one", target: self, action: #selector(add)), field])
        stack.orientation = .vertical
        stack.spacing = 20
        stack.edgeInsets = NSEdgeInsets(top: 30, left: 30, bottom: 30, right: 30)
        window.title = "Practice"
        window.contentView = stack
        window.orderFrontRegardless()
        var ticks = 0
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                ticks += 1
                self.window.backgroundColor = ticks.isMultiple(of: 2) ? .systemTeal : .systemOrange
                // Never stays behind if the check stops early.
                if ticks > 90 { NSApp.terminate(nil) }
            }
        }
    }

    @objc private func add() { count += 1; label.stringValue = "Pressed \(count) times" }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared, practice = Practice()
    app.delegate = practice
    app.setActivationPolicy(.regular)
    withExtendedLifetime(practice) { app.run() }
}
