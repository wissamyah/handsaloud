import AVFoundation
import HandsaloudCore
import Speech

/// Listens and turns speech into text, on the Mac itself whenever the language allows it.
@MainActor public final class SpeechInput {
    public enum Ending: Equatable, Sendable {
        /// Finishes by itself after a pause.
        case pause
        /// Continues until `finish()`, for push-to-talk.
        case manual
    }

    public let meter = SoundMeter()
    public var onPartial: (String) -> Void = { _ in }
    /// The final text, which is empty when nothing was heard.
    public var onFinal: (String) -> Void = { _ in }
    public var onFailure: (String) -> Void = { _ in }
    /// Somebody said the name. Listening has already begun, with the words that followed it.
    public var onWake: () -> Void = {}
    /// Return true to ignore the name, for example while Handsaloud says it itself.
    public var ignoresName: () -> Bool = { false }
    /// While teaching a name: what one call sounded like.
    public var onCall: (String) -> Void = { _ in }
    /// The microphone changed while waiting for the name.
    public var onInterruption: () -> Void = {}
    public private(set) var isListening = false
    public private(set) var isStandingBy = false
    /// Waiting for anything at all, in the middle of a conversation, instead of only for the name.
    public private(set) var isOpen = false
    /// Listening while Handsaloud speaks, so you can interrupt it.
    public private(set) var isOverVoice = false
    /// Whether talking over it without its name counts, for example not while it is working.
    public var allowsInterruption: () -> Bool = { true }
    /// Somebody said "stop" while Handsaloud was speaking.
    public var onStop: () -> Void = {}
    /// These words began while Handsaloud was still speaking.
    public private(set) var wasInterruption = false
    /// Somebody started talking while it was open.
    public var onSpeech: () -> Void = {}
    /// The words began with the name, or a button was pressed for them.
    public private(set) var isAddressed = false
    /// Somebody spoke after the name, whether or not it was understood.
    public private(set) var heardVoice = false

    private var engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timer: Task<Void, Never>?
    private var text = ""
    private var session = 0
    private var ending = Ending.pause
    private var gate: WakeGate?
    private var phrase: WakePhrase?
    private var call: WakePhrase.Call?
    private var standbyRecognizer: SFSpeechRecognizer?
    private var observer: NSObjectProtocol?
    private var isTeaching = false
    private var spoken: (() -> String)?
    /// What was being said when somebody interrupted, to keep it out of their words.
    private var echo: EchoFilter?
    private var vocabulary: [String] = []
    private var voicedBefore = 0.0

    private static let pauseAfterSpeech: Duration = .milliseconds(1_150)
    private static let patience: Duration = .seconds(8)
    /// Recognition runs a little behind, so a voice that is still going gets this much longer.
    private static let longestLag: Duration = .milliseconds(2_500)

    public init() {}

    /// Names people often say to a computer that a recogniser may not expect.
    public static let commonNames = ["GitHub", "Chrome", "Safari", "YouTube", "Gmail", "Google", "WhatsApp", "LinkedIn", "Instagram", "Facebook", "Netflix", "Spotify", "ChatGPT", "Claude", "Slack", "Notion", "Figma", "Wikipedia"]

    /// Whether speech in this language stays on the Mac.
    public static func isPrivate(locale: String) -> Bool { recognizer(locale)?.supportsOnDeviceRecognition ?? false }

    public static var languages: [(id: String, name: String)] {
        SFSpeechRecognizer.supportedLocales()
            .map { ($0.identifier, Locale.current.localizedString(forIdentifier: $0.identifier) ?? $0.identifier) }
            .sorted { $0.1.localizedCompare($1.1) == .orderedAscending }
            .map { (id: $0.0, name: $0.1) }
    }

    private static func recognizer(_ locale: String) -> SFSpeechRecognizer? {
        locale.isEmpty ? SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")) : SFSpeechRecognizer(locale: Locale(identifier: locale))
    }

    /// - Parameter vocabulary: names worth recognising, such as installed apps.
    public func start(locale: String, ending: Ending, vocabulary: [String] = []) throws {
        cancel()
        guard let recognizer = Self.recognizer(locale), recognizer.isAvailable else {
            throw DesktopError("Speech recognition is not available for this language right now.")
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = Array(vocabulary.prefix(100))

        // A fresh engine picks up a microphone that was plugged in since last time.
        engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DesktopError("No microphone was found.") }
        Self.tap(engine.inputNode, format: format, request: request, meter: meter)
        engine.prepare()
        do { try engine.start() } catch { throw DesktopError("The microphone could not be started.") }

        session += 1
        let current = session
        self.request = request
        self.ending = ending
        text = ""
        isListening = true
        isAddressed = true
        voicedBefore = meter.voicedSeconds
        wasInterruption = false
        task = Self.recognize(recognizer, request) { [weak self] text, isFinal, failure in
            Task { @MainActor in self?.receive(text, isFinal: isFinal, failure: failure, session: current) }
        }
        wait(Self.patience)
    }

    /// Waits for the name. Recognition runs on this Mac only, so this fails for languages that need a server.
    /// - Parameter isTeaching: reports every call to `onCall` instead of waking. It listens in
    ///   exactly the same way, so what is learned is what will be heard later.
    ///   - vocabulary: names worth recognising in the request that follows.
    ///   - isOpen: takes anything that is said as a request.
    ///   - spoken: what Handsaloud is saying right now. Anything else that is said interrupts it.
    public func standBy(locale: String, phrase: WakePhrase, vocabulary: [String] = [], isTeaching: Bool = false, isOpen: Bool = false, spoken: (() -> String)? = nil) throws {
        cancel()
        wasInterruption = false
        guard let recognizer = Self.recognizer(locale), recognizer.supportsOnDeviceRecognition else {
            throw DesktopError("Waking by voice needs a language that this Mac can recognise by itself.")
        }
        if let spoken {
            self.spoken = spoken
            self.vocabulary = vocabulary
            isOverVoice = true
            let gate = makeGate(recognizer, phrase), current = session
            // Echo cancellation takes a moment to start, which would freeze the orb on the main thread.
            Task { [weak self, meter] in
                let engine = await Self.engine(removesEcho: Microphone.hearsSpeakers, gate: gate, meter: meter)
                guard let self, self.session == current, self.gate === gate, isStandingBy else { Self.end(engine); return }
                guard let engine else { cancel(); onInterruption(); return }
                self.engine = engine
                watchForChanges()
            }
            return
        }
        engine = AVAudioEngine()
        Microphone.avoidBluetooth(on: engine)
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DesktopError("No microphone was found.") }
        self.isTeaching = isTeaching
        self.isOpen = isOpen
        self.vocabulary = vocabulary
        let gate = makeGate(recognizer, phrase)
        Self.tap(engine.inputNode, format: format, gate: gate, meter: meter)
        engine.prepare()
        // Without this it would look as if it were waiting, and never be started again.
        do { try engine.start() } catch { cancel(); throw DesktopError("The microphone could not be started.") }
        watchForChanges()
    }

    private func watchForChanges() {
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isStandingBy == true { self?.cancel(); self?.onInterruption() } }
        }
    }

    private func makeGate(_ recognizer: SFSpeechRecognizer, _ phrase: WakePhrase) -> WakeGate {
        let expected = Array((phrase.names + phrase.names.map { "Hey \($0)" } + vocabulary).prefix(100))
        let gate = WakeGate(quietEnd: isTeaching ? 1 : 1.3) {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.requiresOnDeviceRecognition = true
            request.addsPunctuation = true
            request.taskHint = .dictation
            request.contextualStrings = expected
            return request
        } onEvent: { [weak self] event in
            Task { @MainActor in self?.handle(event, recognizer) }
        }
        self.gate = gate
        self.phrase = phrase
        standbyRecognizer = recognizer
        isStandingBy = true
        return gate
    }

    private func handle(_ event: WakeGate.Event, _ recognizer: SFSpeechRecognizer) {
        guard isStandingBy else { return }
        switch event {
        case .opened(let request):
            // The next call came before the last one was finished.
            if isTeaching { reportCall() }
            guard isStandingBy else { return }
            recognize(request, recognizer)
        case .closed: break // The last words can still arrive, so the task is left to finish.
        }
    }

    private func recognize(_ request: SFSpeechAudioBufferRecognitionRequest, _ recognizer: SFSpeechRecognizer) {
        task?.cancel()
        session += 1
        let current = session
        self.request = request
        text = ""
        task = Self.recognize(recognizer, request) { [weak self] text, isFinal, failure in
            Task { @MainActor in self?.receive(text, isFinal: isFinal, failure: failure, session: current) }
        }
    }

    private func reportCall() {
        let call = text
        text = ""
        if !call.isEmpty { onCall(call) }
    }

    /// Decides whether something heard while Handsaloud speaks is a person.
    private func checkForInterruption(_ heard: String) {
        guard let spoken else { return }
        if phrase?.call(in: heard) != nil, !ignoresName() { checkForName(heard); return }
        let filter = EchoFilter(spoken: spoken())
        switch filter.judge(heard) {
        case .echo: break
        case .stop:
            cancel()
            onStop()
        case .speech(let words):
            guard allowsInterruption() else { return }
            echo = filter
            wasInterruption = true
            call = nil
            begin(words, isAddressed: false)
        }
    }

    private func checkForName(_ heard: String) {
        let named = phrase?.call(in: heard)
        let call = isOpen ? named.flatMap { $0.isAtStart ? $0 : nil } : named
        guard isOpen ? !heard.isEmpty : call != nil, !ignoresName() else { return }
        let words = call?.request ?? heard
        self.call = call
        if isOverVoice { wasInterruption = true }
        begin(words, isAddressed: call != nil)
    }

    /// Somebody is talking to it. Everything from here on is their request.
    private func begin(_ words: String, isAddressed: Bool) {
        self.isAddressed = isAddressed
        let speaksFreely = isOpen || !isAddressed
        if let fresh = gate?.hold(), let standbyRecognizer { recognize(fresh, standbyRecognizer) }
        isStandingBy = false
        isListening = true
        voicedBefore = meter.voicedSeconds
        ending = .pause
        text = words
        if speaksFreely { onSpeech() } else { onWake() }
        // Whoever answered may have decided otherwise.
        guard isListening else { return }
        if !words.isEmpty { onPartial(words) }
        wait(words.isEmpty ? Self.patience : Self.pauseAfterSpeech)
    }

    /// Stops recording and returns what was said.
    public func finish() {
        guard isListening else { return }
        stopRecording()
        request?.endAudio()
        // Recognition normally answers at once. Do not hang if it does not.
        let current = session
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { self?.complete(session: current) }
        }
    }

    /// Turns push-to-talk into normal listening without missing a word.
    public func finishAfterPause() {
        guard isListening, ending == .manual else { return }
        ending = .pause
        wait(text.isEmpty ? Self.patience : Self.pauseAfterSpeech)
    }

    public func cancel() {
        session += 1
        timer?.cancel()
        if isListening || isStandingBy { stopRecording() }
        gate = nil
        phrase = nil
        call = nil
        isTeaching = false
        isOpen = false
        isOverVoice = false
        spoken = nil
        echo = nil
        task?.cancel()
        task = nil
        request = nil
    }

    private func receive(_ heard: String?, isFinal: Bool, failure: String?, session: Int) {
        guard session == self.session else { return }
        if isStandingBy {
            if isTeaching {
                if let heard, !heard.isEmpty { text = heard }
                if isFinal || failure != nil { reportCall() }
            } else if let heard { isOverVoice ? checkForInterruption(heard) : checkForName(heard) }
            return
        }
        // After a pause the recogniser may start over, without the name in front.
        if let heard, let phrase, phrase.call(in: heard)?.isAtStart == true { isAddressed = true }
        let words = heard.flatMap { Self.words(in: $0, phrase: phrase, call: call, isFinal: isFinal) }.map { echo?.strip($0) ?? $0 }
        if let words, words != text {
            text = words
            onPartial(words)
            if isListening, ending == .pause { wait(words.isEmpty ? Self.patience : Self.pauseAfterSpeech) }
        }
        if isFinal || failure != nil {
            if let failure, text.isEmpty, isListening { NSLog("Handsaloud: speech recognition ended: %@", failure) }
            complete(session: session)
        }
    }

    /// The request in what was heard, or nil when there is nothing new to learn from it.
    nonisolated static func words(in heard: String, phrase: WakePhrase?, call: WakePhrase.Call?, isFinal: Bool) -> String? {
        // The recogniser sometimes ends with nothing at all. That must not erase what was said.
        guard !heard.isEmpty else { return nil }
        guard let phrase else { return heard }
        // In a conversation the name is optional, and may only be recognised a moment later.
        guard let request = call.map({ phrase.request(in: heard, after: $0) }) ?? phrase.call(in: heard).flatMap({ $0.isAtStart ? $0.request : nil }) else { return heard }
        // Only the name so far: an earlier word was a first guess at the name itself.
        return request.isEmpty && isFinal ? nil : request
    }

    private func wait(_ duration: Duration) {
        guard ending == .pause else { return }
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: duration)
            let limit = ContinuousClock.now + Self.longestLag
            while !Task.isCancelled, let self, meter.silence < Self.pauseAfterSpeech, .now < limit {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !Task.isCancelled { self?.finish() }
        }
    }

    private func complete(session: Int) {
        guard session == self.session else { return }
        let result = text
        heardVoice = meter.voicedSeconds - voicedBefore > 0.5
        cancel()
        onFinal(result)
    }

    private func stopRecording() {
        isListening = false
        isStandingBy = false
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        if isOverVoice {
            // Stopping echo cancellation is slow too, and nothing waits for it.
            Self.end(engine)
            engine = AVAudioEngine()
        } else {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    /// A running microphone without Handsaloud's own voice in it. Nil when no microphone works.
    private nonisolated static func engine(removesEcho: Bool, gate: WakeGate, meter: SoundMeter) async -> AVAudioEngine? {
        await withCheckedContinuation { done in
            audioQueue.async {
                for processes in removesEcho ? [true, false] : [false] {
                    let engine = AVAudioEngine()
                    if processes {
                        // Not every combination of devices can do it. Comparing the words still works without.
                        guard (try? engine.inputNode.setVoiceProcessingEnabled(true)) != nil else { continue }
                        // Other sounds, such as music, stay as they are.
                        engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
                    } else { Microphone.avoidBluetooth(on: engine) }
                    let format = engine.inputNode.outputFormat(forBus: 0)
                    guard format.sampleRate > 0, format.channelCount > 0 else { continue }
                    tap(engine.inputNode, format: format, gate: gate, meter: meter, takesFirstChannel: processes)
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
        audioQueue.async {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    private nonisolated static let audioQueue = DispatchQueue(label: "app.handsaloud.microphone", qos: .userInitiated)

    // These callbacks run on audio and recognition threads, so they are created outside the main actor.
    private nonisolated static func tap(_ node: AVAudioInputNode, format: AVAudioFormat, request: SFSpeechAudioBufferRecognitionRequest, meter: SoundMeter) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            meter.measure(buffer)
        }
    }

    private nonisolated static func tap(_ node: AVAudioInputNode, format: AVAudioFormat, gate: WakeGate, meter: SoundMeter, takesFirstChannel: Bool = false) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            // Echo cancellation can deliver many channels, of which the first is the clean voice.
            guard let buffer = takesFirstChannel ? firstChannel(of: buffer) : buffer else { return }
            gate.process(buffer)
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

    private nonisolated static func recognize(
        _ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
        _ handler: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, result?.isFinal ?? false, error?.localizedDescription)
        }
    }
}
