import AVFoundation
import HandsaloudCore

/// One microphone that stays open while Handsaloud changes from waiting to listening to speaking.
///
/// Closing one and opening another costs up to a second in which nobody is heard, because macOS
/// often changes the audio device in between. So only the receiver of the sound changes.
@MainActor final class OpenMicrophone {
    enum Kind: Equatable, Sendable {
        /// The one chosen in System Settings.
        case chosen
        /// The one in the Mac, because the chosen one is in Bluetooth headphones.
        case builtIn
        /// Without Handsaloud's own voice in it.
        case clean
    }

    typealias Receiver = @Sendable (AVAudioPCMBuffer) -> Void

    /// What is open, or about to be.
    private(set) var kind: Kind?
    /// macOS took the microphone away. It is closed already.
    var onLoss: () -> Void = {}
    /// Sound has been arriving for a while without trouble.
    var onSteady: () -> Void = {}

    private let line = Line()
    private let meter: SoundMeter
    private var engine: AVAudioEngine?
    private var opening: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private var watchdog: Task<Void, Never>?
    private var openedAt = ContinuousClock.now

    /// Sound arrives ten times a second, so this much without any means the microphone has stopped.
    private static let longestGap: Duration = .seconds(3)

    init(meter: SoundMeter) { self.meter = meter }

    /// Sends the sound to somebody else from now on. Nil drops it.
    func feed(_ receiver: Receiver?) { line.receiver.change { $0 = receiver } }

    /// Does nothing when the right kind is already open. The clean kind opens a moment later.
    func open(_ kind: Kind) throws {
        guard kind != self.kind else { return }
        close()
        self.kind = kind
        guard kind == .clean else {
            do { try openNow(avoidsBluetooth: kind == .builtIn) } catch { close(); throw error }
            return
        }
        // Echo cancellation takes a moment to start, which would freeze the orb on the main thread.
        opening = Task { [weak self, line, meter] in
            let engine = await Self.cleanEngine(line: line, meter: meter)
            guard !Task.isCancelled, let self else { Self.end(engine); return }
            opening = nil
            guard let engine else { lose(); return }
            self.engine = engine
            openedAt = .now
            watch(engine)
            // It may have changed before anybody was watching.
            if !engine.isRunning { lose() }
        }
    }

    func close() {
        opening?.cancel()
        opening = nil
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        watchdog?.cancel()
        watchdog = nil
        if let engine {
            // Stopping echo cancellation is slow, and nothing waits for it.
            if kind == .clean { Self.end(engine) } else {
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
            }
        }
        engine = nil
        kind = nil
    }

    private func lose() {
        close()
        onLoss()
    }

    /// A fresh engine picks up a microphone that was plugged in since last time.
    private func openNow(avoidsBluetooth: Bool) throws {
        let engine = AVAudioEngine()
        if avoidsBluetooth { Microphone.avoidBluetooth(on: engine) }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DesktopError("No microphone was found.") }
        Self.tap(engine.inputNode, format: format, line: line, meter: meter)
        self.engine = engine
        engine.prepare()
        // Before it starts, because the microphone can change in that very moment.
        watch(engine)
        do { try engine.start() } catch { throw DesktopError("The microphone could not be started.") }
        openedAt = .now
    }

    /// macOS stops the engine when a device changes. Nobody hears anything from then on, so it has to be opened again.
    private func watch(_ engine: AVAudioEngine) {
        let watched = ObjectIdentifier(engine)
        // Must not wait for the main thread, which may be starting this very engine.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.engine.map(ObjectIdentifier.init) == watched else { return }
                self.lose()
            }
        }
        // Not every loss is announced, for example after the Mac slept.
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2), tolerance: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                if max(meter.lastArrival, openedAt).duration(to: .now) > Self.longestGap { lose(); return }
                if openedAt.duration(to: .now) > .seconds(10) { onSteady() }
            }
        }
    }

    /// A running microphone without Handsaloud's own voice in it. Nil when no microphone works.
    private nonisolated static func cleanEngine(line: Line, meter: SoundMeter) async -> AVAudioEngine? {
        await withCheckedContinuation { done in
            queue.async {
                for processes in [true, false] {
                    let engine = AVAudioEngine()
                    if processes {
                        // Not every combination of devices can do it. Comparing the words still works without.
                        guard (try? engine.inputNode.setVoiceProcessingEnabled(true)) != nil else { continue }
                        // Other sounds, such as music, stay as they are.
                        engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
                    } else { Microphone.avoidBluetooth(on: engine) }
                    let format = engine.inputNode.outputFormat(forBus: 0)
                    guard format.sampleRate > 0, format.channelCount > 0 else { continue }
                    tap(engine.inputNode, format: format, line: line, meter: meter, takesFirstChannel: processes)
                    engine.prepare()
                    if (try? engine.start()) != nil { done.resume(returning: engine); return }
                    engine.inputNode.removeTap(onBus: 0)
                }
                done.resume(returning: nil)
            }
        }
    }

    private nonisolated static func end(_ engine: AVAudioEngine?) {
        guard let engine else { return }
        queue.async {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    private nonisolated static let queue = DispatchQueue(label: "app.handsaloud.microphone", qos: .userInitiated)

    /// Runs on an audio thread, so it is created outside the main actor.
    private nonisolated static func tap(_ node: AVAudioInputNode, format: AVAudioFormat, line: Line, meter: SoundMeter, takesFirstChannel: Bool = false) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            // Echo cancellation can deliver many channels, of which the first is the clean voice.
            guard let buffer = takesFirstChannel ? firstChannel(of: buffer) : buffer else { return }
            line.receiver.value?(buffer)
            meter.measure(buffer)
        }
    }

    nonisolated static func firstChannel(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.format.channelCount > 1 else { return buffer }
        guard let from = buffer.floatChannelData, let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
              let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength), let to = copy.floatChannelData else { return nil }
        copy.frameLength = buffer.frameLength
        let step = buffer.stride
        for index in 0..<Int(buffer.frameLength) { to[0][index] = from[0][index * step] }
        return copy
    }

    /// Where the sound goes. Shared with the audio thread.
    private final class Line: Sendable { let receiver = Locked<Receiver?>(nil) }
}

/// Decides which microphone is right for what comes next.
struct MicrophoneChoice: Equatable {
    /// Handsaloud is speaking and wants to hear you meanwhile, or will do so in a moment.
    var needsClean = false
    /// The microphone can hear the speakers. With headphones there is no echo.
    var hearsSpeakers = true
    var isBluetooth = false
    /// A button was pressed, so headphones that were chosen on purpose are used.
    var isPressed = false
    var current: OpenMicrophone.Kind?

    var kind: OpenMicrophone.Kind {
        // Never changed under somebody who is about to speak.
        if isPressed, needsClean || current == .clean, let current { return current }
        if needsClean, !isPressed, hearsSpeakers { return .clean }
        return isBluetooth && !isPressed ? .builtIn : .chosen
    }
}
