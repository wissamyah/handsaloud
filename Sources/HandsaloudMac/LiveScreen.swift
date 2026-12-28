import CoreMedia
import HandsaloudCore
import ScreenCaptureKit
import VideoToolbox

/// Watches the screen without a break, on this Mac only.
///
/// macOS sends a frame only when something changed and says which part, so a still screen costs
/// almost nothing. One full frame and a few small pictures are kept, and all of them in memory.
final class LiveScreen: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct Kept {
        let jpeg: Data
        let time: ContinuousClock.Instant
    }
    private struct State {
        var frame: CVPixelBuffer?
        /// The last change big enough to matter. Blinking cursors and clocks are not.
        var lastChange = ContinuousClock.now
        var moments: [Kept] = []
        /// How much of the screen changed since a picture was last sent, and since a moment was kept.
        var sinceSent = 1.0, sinceKept = 0.0
        /// The same, since somebody began waiting for a change.
        var sinceWatched = 0.0
        var lastKept = ContinuousClock.now
        var isRunning = false
    }

    private let lock = NSLock()
    private var state = State()
    private let queue = DispatchQueue(label: "app.handsaloud.live", qos: .userInitiated)
    private var stream: SCStream?
    private(set) var key = ""

    static let mostMoments = 3

    var isRunning: Bool { lock.withLock { state.isRunning } }

    /// - Parameter key: names what is watched, so the same place is not started twice.
    func start(_ filter: SCContentFilter, settings: SCStreamConfiguration, key: String) async throws {
        if isRunning, key == self.key { return }
        await stop()
        settings.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        settings.queueDepth = 4
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        let stream = SCStream(filter: filter, configuration: settings, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        lock.withLock { state = State(isRunning: true) }
        let carried = Carried(stream)
        do { try await limited(.seconds(4), or: "The screen could not be watched.") { try await carried.value.startCapture() } }
        catch {
            lock.withLock { state = State() }
            // It may still start later, and must not run on unseen.
            Task { try? await carried.value.stopCapture() }
            throw error
        }
        self.stream = stream
        self.key = key
        for _ in 0..<50 {
            if lock.withLock({ state.frame != nil }) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        await stop()
        throw DesktopError("The screen could not be watched.")
    }

    func stop() async {
        let old = stream
        stream = nil
        key = ""
        lock.withLock { state = State() }
        guard let old else { return }
        let carried = Carried(old)
        try? await limited(.seconds(2), or: "") { try await carried.value.stopCapture() }
    }

    /// A new request has not seen anything yet.
    func forgetSent() { lock.withLock { state.sinceSent = 1; state.moments = []; state.sinceKept = 0; state.lastKept = .now } }

    struct Look {
        var image: CGImage?
        var moments: [Moment]
        var isUnchanged: Bool
    }

    /// The newest frame, or nothing when it would be the same picture again.
    func look() -> Look? {
        let (frame, kept, changed) = lock.withLock { () -> (CVPixelBuffer?, [Kept], Double) in
            let result = (state.frame, state.moments, state.sinceSent)
            state.sinceSent = 0
            state.moments = []
            state.sinceKept = 0
            return result
        }
        guard let frame else { return nil }
        guard changed > 0.0002 else { return Look(image: nil, moments: [], isUnchanged: true) }
        guard let image = Self.image(frame) else { return nil }
        let now = ContinuousClock.now
        // The last moment before the picture is nearly the same picture.
        let moments = kept.map { Moment(jpeg: $0.jpeg, age: ($0.time.duration(to: now)) / .seconds(1)) }.filter { $0.age > 0.4 }
        return Look(image: image, moments: moments, isUnchanged: false)
    }

    /// Waits until nothing has moved for a moment.
    func settle(quiet: Duration = .milliseconds(140), limit: Duration = .milliseconds(1_100)) async {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline, !Task.isCancelled {
            let still = lock.withLock { state.lastChange }.duration(to: .now)
            if still >= quiet { return }
            try? await Task.sleep(for: min(quiet - still, .milliseconds(140)))
        }
    }

    /// Waits until something clearly changes. Sleeps in between, because frames arrive by themselves.
    func change(within seconds: Double) async -> Bool {
        let begin = ContinuousClock.now
        lock.withLock { state.sinceWatched = 0 }
        while begin.duration(to: .now) < .seconds(seconds), !Task.isCancelled, isRunning {
            if lock.withLock({ state.sinceWatched > 0.02 }) {
                await settle(quiet: .milliseconds(400), limit: .seconds(3))
                return true
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    // MARK: Frames

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let frame = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              (info[.status] as? Int).flatMap(SCFrameStatus.init) == .complete else { return }
        let whole = Double(CVPixelBufferGetWidth(frame) * CVPixelBufferGetHeight(frame))
        let part = Self.changedPart(info[.dirtyRects], of: whole)
        let now = ContinuousClock.now
        let keeps = lock.withLock { () -> Bool in
            guard state.isRunning else { return false }
            let isFirst = state.frame == nil
            state.frame = frame
            state.sinceSent = min(state.sinceSent + part, 1)
            if part > 0.002 { state.lastChange = now; state.sinceWatched += part }
            guard !isFirst else { return false }
            state.sinceKept = min(state.sinceKept + part, 1)
            guard state.sinceKept > 0.08, state.lastKept.duration(to: now) > .milliseconds(600) else { return false }
            state.sinceKept = 0
            state.lastKept = now
            return true
        }
        guard keeps, let image = Self.image(frame), let jpeg = ScreenCapture.jpeg(image, quality: 0.6, longEdge: 800) else { return }
        lock.withLock {
            state.moments.append(Kept(jpeg: jpeg, time: now))
            if state.moments.count > Self.mostMoments { state.moments.removeFirst() }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // For example when you stop the recording in the menu bar. Single pictures take over.
        lock.withLock { state = State() }
    }

    static func changedPart(_ value: Any?, of whole: Double) -> Double {
        guard let list = value as? [Any], whole > 0 else { return 1 }
        let area = list.reduce(0.0) { sum, item in
            let rect = (item as? CGRect) ?? (item as? NSValue)?.rectValue ?? CGRect(dictionaryRepresentation: item as! CFDictionary) ?? .zero
            return sum + rect.width * rect.height
        }
        return min(area / whole, 1)
    }

    private static func image(_ frame: CVPixelBuffer) -> CGImage? {
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(frame, options: nil, imageOut: &image)
        return image
    }
}
