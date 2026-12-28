import AppKit
import HandsaloudCore
import HandsaloudMac

// Started by another AI tool. This never opens a window, and asks the running app for everything.
if CommandLine.arguments.contains("--mcp") {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    ToolBridge(socket: ConfigurationLoader().toolSocket, version: version).run()
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DEBUG
    if let index = CommandLine.arguments.firstIndex(of: "--render"), CommandLine.arguments.indices.contains(index + 1) {
        app.setActivationPolicy(.accessory)
        Snapshot.render(to: CommandLine.arguments[index + 1], part: CommandLine.arguments.indices.contains(index + 2) ? CommandLine.arguments[index + 2] : "")
        exit(0)
    }
    if let index = CommandLine.arguments.firstIndex(of: "--check"), CommandLine.arguments.indices.contains(index + 2) {
        app.setActivationPolicy(.accessory)
        Task { await SelfCheck.run(practice: CommandLine.arguments[index + 1], folder: CommandLine.arguments[index + 2]) }
        app.run()
    }
    #endif
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
