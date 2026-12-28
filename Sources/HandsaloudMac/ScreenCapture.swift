import AppKit
import HandsaloudCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Hands over a system object that is only ever used in one place at a time.
struct Carried<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Takes pictures of what a task may see, always without Handsaloud's own windows.
actor ScreenCapture {
    /// What a picture may show.
    enum View: Equatable {
        /// The display that is worked on.
        case display
        /// The same display with one app on it. Everything else stays black.
        case app(pid_t)
        /// One window, even when others cover it.
        case window(pid_t, frame: CGRect?)
    }

    private struct Target {
        var filter: SCContentFilter
        var region: CGRect
        var key: String
    }

    private var content: SCShareableContent?
    private var fetched = ContinuousClock.now - .seconds(60)
    let live = LiveScreen()

    func screenshot(_ view: View, longEdge: Int = 1440) async throws -> Screenshot {
        let target = try await target(view)
        let image = try await Self.image(target, longEdge: longEdge)
        return try Self.screenshot(image, region: target.region)
    }

    /// The system can leave a request unanswered, for example after sleep.
    private static func image(_ target: Target, longEdge: Int) async throws -> CGImage {
        let request = Carried((target.filter, settings(target.region, longEdge: longEdge)))
        return try await limited(.seconds(4), or: "The screen could not be read.") {
            Carried(try await SCScreenshotManager.captureImage(contentFilter: request.value.0, configuration: request.value.1))
        }.value
    }

    private static func screenshot(_ image: CGImage, region: CGRect) throws -> Screenshot {
        guard let jpeg = jpeg(image, quality: 0.72) else { throw DesktopError("The screenshot could not be prepared.") }
        return Screenshot(jpeg: jpeg, pixelWidth: image.width, pixelHeight: image.height, region: ScreenRect(region))
    }

    struct LiveLook {
        var screenshot: Screenshot?
        var moments: [Moment]
        var isUnchanged: Bool
    }

    /// Starts watching, or moves to another display or window when the work has moved.
    func watch(_ view: View, longEdge: Int = 1440) async throws -> CGRect {
        let target = try await target(view)
        try await live.start(target.filter, settings: Self.settings(target.region, longEdge: longEdge), key: target.key)
        return target.region
    }

    /// What is on the screen now, and what happened since the last look.
    func liveLook(_ view: View) async throws -> LiveLook {
        let region = try await watch(view)
        guard let look = live.look() else { throw DesktopError("The screen could not be read.") }
        return LiveLook(screenshot: try look.image.map { try Self.screenshot($0, region: region) }, moments: look.moments, isUnchanged: look.isUnchanged)
    }

    /// A tiny greyscale picture, for noticing whether anything is still moving.
    func thumbprint(_ view: View) async -> [UInt8]? {
        guard let target = try? await target(view),
              let image = try? await Self.image(target, longEdge: 96) else { return nil }
        var pixels = [UInt8](repeating: 0, count: 96 * 60)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 96, height: 60, bitsPerComponent: 8, bytesPerRow: 96,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 96, height: 60))
            return true
        }
        return drawn ? pixels : nil
    }

    private func target(_ view: View) async throws -> Target {
        guard CGPreflightScreenCaptureAccess() else {
            throw DesktopError("Handsaloud needs the Screen Recording permission. Turn it on in System Settings, Privacy & Security.")
        }
        switch view {
        case .window(let pid, _), .app(let pid):
            if let app = NSRunningApplication(processIdentifier: pid), SafetyGate.isProtected(bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? "") { throw DesktopError("This app holds passwords, so Handsaloud does not look at it.") }
        case .display: break
        }
        if case .window(let pid, let frame) = view {
            guard let found = Self.window(of: pid, near: frame) else { throw DesktopError("The app shows no window.") }
            // A new window is not in the list yet.
            if content?.windows.contains(where: { $0.windowID == found.id }) != true { try await refresh() }
            guard let window = content?.windows.first(where: { $0.windowID == found.id }) else { throw DesktopError("The window could not be read.") }
            return Target(filter: SCContentFilter(desktopIndependentWindow: window), region: found.frame, key: "window \(found.id) \(found.frame.size)")
        }

        // Listing windows is slow, and the list only matters for telling apps apart.
        // An app that just came to the front is not in an older list, and it could be one that holds passwords.
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let isNew = front.map { pid in content?.applications.contains { $0.processID == pid } != true } ?? false
        if content == nil || ContinuousClock.now - fetched > (isNew ? .milliseconds(300) : .seconds(5)) { try await refresh() }
        guard let content else { throw DesktopError("The screen could not be read.") }
        var only: pid_t?
        if case .app(let pid) = view { only = pid }
        let point = Self.workingPoint(only)
        guard let display = content.displays.first(where: { $0.frame.contains(point) }) ?? content.displays.first else {
            throw DesktopError("No display was found.")
        }
        guard let only else {
            // Apps that hold passwords are never in a picture.
            let hidden = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier || SafetyGate.isProtected(bundleID: $0.bundleIdentifier, name: $0.applicationName) }
            let key = hidden.map { "\($0.processID)" }.sorted().joined(separator: " ")
            return Target(filter: SCContentFilter(display: display, excludingApplications: hidden, exceptingWindows: []), region: display.frame, key: "display \(display.displayID) without \(key)")
        }
        // Without the app there is no picture at all, never a picture of everything.
        if !content.applications.contains(where: { $0.processID == only }) { try await refresh() }
        guard let app = self.content?.applications.first(where: { $0.processID == only }) else { throw DesktopError("The chosen app shows no window.") }
        let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        if #available(macOS 14.2, *) { filter.includeMenuBar = false }
        return Target(filter: filter, region: display.frame, key: "display \(display.displayID) app \(only)")
    }

    private func refresh() async throws {
        content = try await limited(.seconds(4), or: "The screen could not be read.") {
            Carried(try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false))
        }.value
        fetched = .now
    }

    private static func settings(_ region: CGRect, longEdge: Int) -> SCStreamConfiguration {
        let scale = min(Double(longEdge) / max(region.width, region.height), 2)
        let settings = SCStreamConfiguration()
        settings.width = max(Int(region.width * scale), 1)
        settings.height = max(Int(region.height * scale), 1)
        settings.showsCursor = false
        settings.captureResolution = .best
        return settings
    }

    private static func windows(_ options: CGWindowListOption, of pid: pid_t) -> [(id: CGWindowID, frame: CGRect)] {
        (CGWindowListCopyWindowInfo([options, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid, window[kCGWindowLayer as String] as? Int == 0,
                  let id = window[kCGWindowNumber as String] as? CGWindowID, let box = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: box), rect.width > 40, rect.height > 40 else { return nil }
            return (id, rect)
        }
    }

    /// The window that is worked in, or the biggest one.
    private static func window(of pid: pid_t, near frame: CGRect?) -> (id: CGWindowID, frame: CGRect)? {
        let all = windows(.optionAll, of: pid)
        if let frame, let same = all.first(where: { abs($0.frame.minX - frame.minX) < 3 && abs($0.frame.minY - frame.minY) < 3 && abs($0.frame.width - frame.width) < 3 }) { return same }
        return windows(.optionOnScreenOnly, of: pid).max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// The middle of the window that is worked in, which says which display is in use.
    private static func workingPoint(_ only: pid_t?) -> CGPoint {
        if let pid = only ?? NSWorkspace.shared.frontmostApplication?.processIdentifier, let window = windows(.optionOnScreenOnly, of: pid).first {
            return CGPoint(x: window.frame.midX, y: window.frame.midY)
        }
        return CGEvent(source: nil)?.location ?? .zero
    }

    static func jpeg(_ image: CGImage, quality: Double, longEdge: Int? = nil) -> Data? {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let longEdge { options[kCGImageDestinationImageMaxPixelSize] = longEdge }
        CGImageDestinationAddImage(output, image, options as CFDictionary)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }
}
