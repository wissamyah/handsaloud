import AVFoundation
import HandsaloudCore

/// Speaks sentences in order. Each one is measured before it plays, so the orb moves with the very sound you hear.
@MainActor public final class SpeechOutput {
    public let meter = SoundMeter()
    public var onStart: () -> Void = {}
    /// Everything queued has been spoken, or speech was stopped.
    public var onFinish: () -> Void = {}
    /// The natural voice failed and the Mac voice took over. Nil when it works again.
    public var onProblem: (String?) -> Void = { _ in }
    /// Characters that were turned into speech by the natural voice.
    public var onBilled: (Int) -> Void = { _ in }
    public private(set) var isSpeaking = false

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var synthesizer = AVSpeechSynthesizer()
    private struct Line { var text: String; var natural: Task<AVAudioPCMBuffer?, Never>? }
    private var queue: AsyncStream<Line>.Continuation?
    private var fetches: [Task<AVAudioPCMBuffer?, Never>] = []
    private var worker: Task<Void, Never>?
    /// The last moment of a voice that was interrupted.
    private var fade: Task<Void, Never>?
    private var waiting = 0
    /// Lets go of the speakers after a while, so the Mac can rest.
    private var rest: Task<Void, Never>?
    /// Listing the installed voices is slow, so the choice for each language is kept.
    private var chosen: [String: AVSpeechSynthesisVoice] = [:]
    /// After one failure the rest of a reply comes from the Mac voice, instead of waiting again for every sentence.
    private var hasNaturalFailed = false
    private var configuration = Configuration()
    /// Everything said since it began to speak, for telling an echo from a person.
    public private(set) var spoken = ""
    /// Counts how often the sound system was rebuilt under us.
    private var rebuilds = 0

    public init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        // Plugging in headphones stops the engine, and so can the echo cancellation of the microphone.
        // Not on the main queue: the sound system would wait for the main thread, which may be waiting for the sound system.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            Task { @MainActor in if self?.isSpeaking == true { self?.rebuilds += 1; self?.player.stop() } }
        }
    }

    public static var voices: [(id: String, name: String)] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
            .map { voice in
                let quality = switch voice.quality { case .premium: ", premium"; case .enhanced: ", enhanced"; default: "" }
                return (voice.identifier, "\(voice.name) (\(Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language)\(quality))")
            }
    }

    public func configure(_ configuration: Configuration) {
        self.configuration = configuration
        // New voices may have been installed.
        chosen = [:]
        hasNaturalFailed = false
    }

    public func say(_ sentence: String) {
        guard configuration.voice != .off, sentence.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        rest?.cancel()
        if waiting == 0 { hasNaturalFailed = false }
        if worker == nil { startWorker() }
        waiting += 1
        if !isSpeaking { spoken = "" }
        // Only the last few sentences can still echo.
        spoken = String((spoken + " " + sentence).suffix(1_200))
        if !isSpeaking { isSpeaking = true; onStart() }
        // Fetched while the sentence before it is still playing, so there is no gap.
        let natural = wantsNatural ? fetch(sentence, after: fetches.last) : nil
        if let natural { fetches.append(natural) }
        queue?.yield(Line(text: sentence, natural: natural))
    }

    public func stop() {
        worker?.cancel()
        fetches.forEach { $0.cancel() }
        fetches = []
        worker = nil
        queue?.finish()
        queue = nil
        waiting = 0
        synthesizer.stopSpeaking(at: .immediate)
        // A stopped synthesizer can keep an old callback alive, so start clean.
        synthesizer = AVSpeechSynthesizer()
        hush()
        meter.clear()
        restSoon()
        if isSpeaking { isSpeaking = false; onFinish() }
    }

    private func restSoon() {
        rest?.cancel()
        rest = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, !self.isSpeaking else { return }
            self.engine.pause()
        }
    }

    /// Falls silent within a tenth of a second, the way a person does. Stopping dead sounds like a fault.
    private func hush() {
        guard fade == nil else { return }
        guard player.isPlaying, engine.isRunning else { player.stop(); return }
        fade = Task { [weak self, player] in
            for step in (0..<8).reversed() {
                player.volume = Float(step * step) / 64
                try? await Task.sleep(for: .milliseconds(14))
            }
            player.stop()
            player.volume = 1
            self?.fade = nil
        }
    }

    private func startWorker() {
        let (stream, continuation) = AsyncStream<Line>.makeStream()
        queue = continuation
        worker = Task { [weak self] in
            for await line in stream {
                guard let self, !Task.isCancelled else { return }
                await self.speak(line)
                guard !Task.isCancelled else { return }
                self.waiting -= 1
                if self.waiting == 0 { self.fetches = []; self.isSpeaking = false; self.restSoon(); self.onFinish() }
            }
        }
    }

    private var wantsNatural: Bool { configuration.voice == .cloud && configuration.hasKey && !configuration.speechModel.isEmpty }

    /// Fetches in order, one after another, ahead of the voice.
    private func fetch(_ sentence: String, after previous: Task<AVAudioPCMBuffer?, Never>?) -> Task<AVAudioPCMBuffer?, Never> {
        let client = OpenRouterClient(configuration: configuration)
        return Task { [weak self, format] in
            _ = await previous?.value
            guard !Task.isCancelled, self?.hasNaturalFailed != true else { return nil }
            do {
                let audio = try await limited(.seconds(10), or: "It took too long to answer.") { try await client.speech(sentence) }
                self?.onBilled(sentence.count)
                guard let buffer = await Self.decode(audio, to: format) else { throw DesktopError("The sound could not be read.") }
                self?.onProblem(nil)
                return buffer
            } catch {
                if !Task.isCancelled { self?.hasNaturalFailed = true; self?.onProblem("The natural voice did not work, so the Mac voice took over. \(error.localizedDescription)") }
                return nil
            }
        }
    }

    private func speak(_ line: Line) async {
        // The old voice ends before the new one begins.
        await fade?.value
        guard !Task.isCancelled else { return }
        do {
            if !engine.isRunning { engine.prepare(); try engine.start() }
        } catch { return }
        player.play()
        if let buffer = await line.natural?.value {
            guard !Task.isCancelled else { return }
            await play(buffer)
            return
        }
        guard !Task.isCancelled else { return }
        // The system voice is also the fallback when the natural voice fails.
        if let buffer = await render(line.text) { await play(buffer) }
    }

    private func render(_ sentence: String) async -> AVAudioPCMBuffer? {
        let utterance = AVSpeechUtterance(string: sentence)
        utterance.voice = AVSpeechSynthesisVoice(identifier: configuration.voiceName) ?? voice(for: sentence, locale: configuration.locale)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.06
        return await Self.collect(synthesizer, utterance, format: format)
    }

    private func play(_ buffer: AVAudioPCMBuffer) async {
        var rest = buffer
        for _ in 0..<4 {
            let track = await Self.measure(rest)
            guard !Task.isCancelled else { return }
            if !engine.isRunning { engine.prepare(); guard (try? engine.start()) != nil else { return } }
            player.play()
            let count = rebuilds, begin = ContinuousClock.now
            meter.follow(track, after: engine.outputNode.presentationLatency)
            // Speakers can vanish without a word, and then the end of the sentence never comes.
            let length = Double(rest.frameLength) / rest.format.sampleRate
            let patience = Task { [engine, player] in
                try? await Task.sleep(for: .seconds(length + 2.5))
                if !Task.isCancelled { engine.stop(); player.stop() }
            }
            await player.scheduleBuffer(rest, at: nil, options: [], completionCallbackType: .dataPlayedBack)
            patience.cancel()
            guard rebuilds != count, !Task.isCancelled else { return }
            // Carry on from just before the interruption, so no word is lost.
            let played = max(begin.duration(to: .now) / .seconds(1) - 0.15, 0)
            guard let tail = Self.tail(of: rest, after: played) else { return }
            rest = tail
        }
    }

    nonisolated static func tail(of buffer: AVAudioPCMBuffer, after seconds: Double) -> AVAudioPCMBuffer? {
        let start = Int(seconds * buffer.format.sampleRate), left = Int(buffer.frameLength) - start
        guard left > 0, let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(left)),
              let from = buffer.floatChannelData, let to = copy.floatChannelData else { return nil }
        copy.frameLength = AVAudioFrameCount(left)
        for channel in 0..<Int(buffer.format.channelCount) { to[channel].update(from: from[channel] + start, count: left) }
        return copy
    }

    /// Picks the best installed voice for the language the sentence is written in.
    private func voice(for text: String, locale: String) -> AVSpeechSynthesisVoice? {
        let detected = NSLinguisticTagger.dominantLanguage(for: text)
        let preferred = locale.isEmpty ? AVSpeechSynthesisVoice.currentLanguageCode() : locale.replacingOccurrences(of: "_", with: "-")
        // Short sentences are easy to misdetect, so the chosen language wins for them.
        let language = text.count > 24 ? detected ?? preferred : preferred
        if let known = chosen[language] { return known }
        let found = Self.bestVoice(language: language, preferred: preferred)
        chosen[language] = found
        return found
    }

    private static func bestVoice(language: String, preferred: String) -> AVSpeechSynthesisVoice? {
        let base = language.prefix(2)
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(base) && !$0.voiceTraits.contains(.isNoveltyVoice) }
        let best = candidates.max { ($0.quality.rawValue, $0.language == preferred ? 1 : 0) < ($1.quality.rawValue, $1.language == preferred ? 1 : 0) }
        if let best, best.quality != .default { return best }
        return AVSpeechSynthesisVoice(language: language.hasPrefix(preferred.prefix(2)) ? preferred : language) ?? best
    }

    private nonisolated static func measure(_ buffer: AVAudioPCMBuffer) async -> [Sound] {
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        return SoundAnalyzer().track(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)), sampleRate: buffer.format.sampleRate, isWhole: true)
    }

    /// Collects a whole sentence. The synthesizer runs many times faster than speech.
    private nonisolated static func collect(_ synthesizer: AVSpeechSynthesizer, _ utterance: AVSpeechUtterance, format: AVAudioFormat) async -> AVAudioPCMBuffer? {
        let box = Collector(format: format)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                box.begin(done)
                synthesizer.write(utterance) { buffer in box.add(buffer) }
            }
        } onCancel: { box.end() }
    }

    private nonisolated static func decode(_ audio: Data, to format: AVAudioFormat) async -> AVAudioPCMBuffer? {
        let file = FileManager.default.temporaryDirectory.appending(path: "handsaloud-\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? audio.write(to: file)) != nil, let source = try? AVAudioFile(forReading: file),
              let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length)),
              (try? source.read(into: buffer)) != nil else { return nil }
        return Collector.convert(buffer, to: format)
    }
}

/// Gathers synthesizer output, which arrives on another thread, and always answers exactly once.
private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private let format: AVAudioFormat
    private var pieces: [AVAudioPCMBuffer] = []
    private var done: CheckedContinuation<AVAudioPCMBuffer?, Never>?
    private var hasEnded = false

    init(format: AVAudioFormat) { self.format = format }

    func begin(_ continuation: CheckedContinuation<AVAudioPCMBuffer?, Never>) {
        let isLate = lock.withLock { if !hasEnded { done = continuation }; return hasEnded }
        if isLate { continuation.resume(returning: nil); return }
        // Some voices never report the end when they cannot be loaded.
        DispatchQueue.global().asyncAfter(deadline: .now() + 12) { [weak self] in self?.end() }
    }

    func add(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else { end(); return }
        lock.withLock { if !hasEnded { pieces.append(pcm) } }
    }

    func end() {
        let (waiting, all) = lock.withLock {
            defer { done = nil; hasEnded = true; pieces = [] }
            return (done, pieces)
        }
        waiting?.resume(returning: Self.join(all).flatMap { Self.convert($0, to: format) })
    }

    /// Joins before converting. Converting each small piece alone would add clicks between them.
    private static func join(_ pieces: [AVAudioPCMBuffer]) -> AVAudioPCMBuffer? {
        guard let format = pieces.first?.format,
              let whole = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: pieces.reduce(0) { $0 + $1.frameLength }) else { return nil }
        let frameSize = Int(format.streamDescription.pointee.mBytesPerFrame)
        let output = UnsafeMutableAudioBufferListPointer(whole.mutableAudioBufferList)
        for piece in pieces where piece.format == format {
            for (from, to) in zip(UnsafeMutableAudioBufferListPointer(piece.mutableAudioBufferList), output) {
                guard let source = from.mData, let target = to.mData else { continue }
                memcpy(target + Int(whole.frameLength) * frameSize, source, Int(piece.frameLength) * frameSize)
            }
            whole.frameLength += piece.frameLength
        }
        return whole
    }

    static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var isUsed = false
        var problem: NSError?
        converter.convert(to: output, error: &problem) { _, status in
            if isUsed { status.pointee = .endOfStream; return nil }
            isUsed = true
            status.pointee = .haveData
            return buffer
        }
        return problem == nil && output.frameLength > 0 ? output : nil
    }
}
