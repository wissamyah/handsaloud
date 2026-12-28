import Accelerate
import AVFoundation
import simd

/// How loud the sound is right now, in three bands. Every value is between 0 and 1.
public struct Sound: Equatable, Sendable {
    public var level: Float = 0, low: Float = 0, mid: Float = 0, high: Float = 0
    public init(level: Float = 0, low: Float = 0, mid: Float = 0, high: Float = 0) {
        self.level = level; self.low = low; self.mid = mid; self.high = high
    }
}

/// Tells a voice from the noise of the room by how much louder it is.
struct VoiceDetector {
    private var floor: Float = -50

    mutating func isVoice(decibels level: Float, seconds: Double) -> Bool {
        // A microphone starts with a moment of complete silence, which says nothing about the room.
        guard level > -90 else { return false }
        // Falls at once and rises slowly, so it settles on the noise of the room.
        floor = level < floor ? level : min(floor + Float(seconds) * 1.5, -30)
        return level > max(floor + 9, -58)
    }
}

/// Turns a stretch of samples into the numbers the orb moves to.
struct SoundAnalyzer {
    static let size = 512
    /// Steps in a second. Syllables start within a few milliseconds, so ten a second would smear them.
    static let rate = 100.0
    private let fft = vDSP.FFT(log2n: 9, radix: .radix2, ofType: DSPSplitComplex.self)!
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)

    /// - Parameter isWhole: a finished recording, measured against its own loudest moments. A fixed
    ///   scale would sit at the top through a loud sentence and hide every syllable in it.
    func track(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double, isWhole: Bool = false) -> [Sound] {
        let hop = max(Int(sampleRate / Self.rate), 1)
        let steps = stride(from: 0, to: samples.count, by: hop).map { start in
            decibels(UnsafeBufferPointer(rebasing: samples[start..<min(start + Self.size, samples.count)]), sampleRate: sampleRate)
        }
        var top = SIMD4<Float>(-14, 8, 8, 8), range = SIMD4<Float>(34, 46, 46, 46)
        if isWhole, !steps.isEmpty {
            range = SIMD4(20, 24, 24, 26)
            for band in 0..<4 { top[band] = max(steps.map { $0[band] }.sorted()[steps.count * 95 / 100], top[band] - 34) }
        }
        return steps.map { step in
            let part = simd_clamp((step - top) / range + 1, .zero, .one)
            return Sound(level: part[0], low: part[1], mid: part[2], high: part[3])
        }
    }

    private func decibels(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double) -> SIMD4<Float> {
        let loudness = vDSP.rootMeanSquare(samples)
        var frame = [Float](repeating: 0, count: Self.size)
        for index in samples.indices { frame[index] = samples[index] }
        frame = vDSP.multiply(frame, window)
        var real = [Float](repeating: 0, count: Self.size / 2), imaginary = real, power = real
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                frame.withUnsafeBytes { raw in
                    vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(Self.size / 2))
                }
                fft.forward(input: split, output: &split)
                vDSP.squareMagnitudes(split, result: &power)
            }
        }
        let width = sampleRate / Double(Self.size)
        func band(_ from: Double, _ to: Double) -> Float {
            let start = max(Int(from / width), 1), end = min(max(Int(to / width), start + 1), power.count)
            guard start < end else { return 0 }
            let mean = vDSP.mean(power[start..<end]) / Float(Self.size)
            return 10 * log10(mean + 1e-9)
        }
        return SIMD4(20 * log10(loudness + 1e-7), band(80, 350), band(350, 1_800), band(1_800, 6_000))
    }
}

/// Knows how loud the sound is at this moment, for the renderer.
///
/// macOS hands over a tenth of a second at a time, so each piece is cut into steps and played back in order.
public final class SoundMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var track: [Sound] = []
    private var began = ContinuousClock.now
    private var voiced = ContinuousClock.now
    private var voicedTotal = 0.0
    private var arrived = ContinuousClock.now

    /// Seconds of voice so far.
    var voicedSeconds: Double { lock.withLock { voicedTotal } }
    /// When the microphone last delivered anything, even silence.
    var lastArrival: ContinuousClock.Instant { lock.withLock { arrived } }
    /// How long nobody has spoken.
    public var silence: Duration { lock.withLock { ContinuousClock.now - voiced } }

    // Used only by the audio thread.
    private var detector = VoiceDetector()
    private let analyzer = SoundAnalyzer()

    public init() {}

    public var sound: Sound {
        lock.withLock {
            let step = Int((ContinuousClock.now - began) / .seconds(1 / SoundAnalyzer.rate))
            // Pieces can arrive a little late, so the last step holds for a moment.
            return track.isEmpty || step < 0 || step >= track.count + 5 ? Sound() : track[min(step, track.count - 1)]
        }
    }

    /// Follows sound that is known in advance, starting after the delay of the speakers.
    func follow(_ track: [Sound], after delay: Double) {
        guard !track.isEmpty else { return }
        lock.withLock { self.track = track; began = .now + .seconds(delay) }
    }

    func clear() { lock.withLock { track = [] } }

    func measure(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        let seconds = Double(samples.count) / buffer.format.sampleRate
        let isVoice = detector.isVoice(decibels: 20 * log10(vDSP.rootMeanSquare(samples) + 1e-7), seconds: seconds)
        let track = analyzer.track(samples, sampleRate: buffer.format.sampleRate)
        lock.withLock {
            self.track = track
            began = .now
            arrived = .now
            if isVoice { voiced = .now; voicedTotal += seconds }
        }
    }
}
