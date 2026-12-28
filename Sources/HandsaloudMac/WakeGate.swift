import Accelerate
import AVFoundation
import Speech

/// Stands between the microphone and speech recognition while Handsaloud waits for its name.
///
/// In a quiet room it only measures loudness, which costs almost nothing. When
/// somebody speaks, it opens and passes on the sound, starting one second earlier
/// so the first word is complete. Sound that is not passed on is forgotten.
final class WakeGate: @unchecked Sendable {
    enum Event { case opened(SFSpeechAudioBufferRecognitionRequest), closed }

    private let lock = NSLock()
    private let makeRequest: @Sendable () -> SFSpeechAudioBufferRecognitionRequest
    private let onEvent: @Sendable (Event) -> Void
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recent: [AVAudioPCMBuffer] = []
    private var detector = VoiceDetector()
    private var loudFor = 0.0, quietFor = 0.0, openFor = 0.0
    private var isHeld = false
    /// How long a silence ends the recognition.
    private let quietEnd: Double

    private static let memory = 1.0
    /// Constant talk, such as a television, starts afresh now and then to keep recognition light.
    private static let longest = 25.0

    init(quietEnd: Double = 1.3, makeRequest: @escaping @Sendable () -> SFSpeechAudioBufferRecognitionRequest, onEvent: @escaping @Sendable (Event) -> Void) {
        self.quietEnd = quietEnd
        self.makeRequest = makeRequest
        self.onEvent = onEvent
    }

    /// The name was heard, so everything passes until recording stops.
    /// Returns a new request when the gate had already closed behind the name.
    func hold() -> SFSpeechAudioBufferRecognitionRequest? {
        lock.withLock {
            isHeld = true
            guard request == nil else { return nil }
            request = makeRequest()
            return request
        }
    }

    /// Whether somebody is talking right now, so that recognition runs.
    var isPassing: Bool { lock.withLock { request != nil } }

    /// Called on the audio thread.
    func process(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        let level = 20 * log10(vDSP.rootMeanSquare(samples) + 1e-7)
        let length = Double(buffer.frameLength) / buffer.format.sampleRate

        let events = lock.withLock { () -> [Event] in
            if isHeld { request?.append(buffer); return [] }
            let isLoud = detector.isVoice(decibels: level, seconds: length)
            loudFor = isLoud ? loudFor + length : 0
            quietFor = isLoud ? 0 : quietFor + length
            remember(buffer)

            guard let request else { return loudFor >= 0.04 ? [open()] : [] }
            request.append(buffer)
            openFor += length
            if quietFor > quietEnd {
                request.endAudio()
                self.request = nil
                return [.closed]
            }
            if openFor > Self.longest {
                request.endAudio()
                return [open()]
            }
            return []
        }
        events.forEach(onEvent)
    }

    private func open() -> Event {
        let next = makeRequest()
        recent.forEach(next.append)
        request = next
        openFor = 0
        return .opened(next)
    }

    private func remember(_ buffer: AVAudioPCMBuffer) {
        // The engine reuses its buffers, so keep a copy.
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength), let from = buffer.floatChannelData, let to = copy.floatChannelData else { return }
        copy.frameLength = buffer.frameLength
        for channel in 0..<Int(buffer.format.channelCount) { to[channel].update(from: from[channel], count: Int(buffer.frameLength)) }
        recent.append(copy)
        var kept = recent.reduce(0.0) { $0 + Double($1.frameLength) / $1.format.sampleRate }
        while kept > Self.memory, recent.count > 1 { kept -= Double(recent.removeFirst().frameLength) / buffer.format.sampleRate }
    }
}
