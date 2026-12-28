import AVFoundation
import HandsaloudCore
import os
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
    /// The microphone is gone, and trying again a few times did not bring it back.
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
    /// Whether Handsaloud will soon speak and wants to be interrupted. Its own voice is then filtered out
    /// from the start, so the microphone never has to change between a reply and your answer.
    public var expectsToSpeak: () -> Bool = { false }
    /// How long a pause ends the request, given the words so far.
    public var pause: (String) -> Duration = { _ in TurnTiming.pause }
    /// Somebody started talking while it was open.
    public var onSpeech: () -> Void = {}
    /// The words began with the name, or a button was pressed for them.
    public private(set) var isAddressed = false
    /// Somebody spoke after the name, whether or not it was understood.
    public private(set) var heardVoice = false

    private let microphone: OpenMicrophone
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timer: Task<Void, Never>?
    private var text = ""
    private var session = 0
    private var ending = Ending.pause
    private var gate: WakeGate?
    private var phrase: WakePhrase?
    private var call: WakePhrase.Call?
    private var activeRecognizer: SFSpeechRecognizer?
    /// Brings the microphone back after macOS took it away.
    private var recovery: Task<Void, Never>?
    private var recoveries = 0
    /// What was said before the microphone came back. The recogniser starts over, so this stays in front.
    private var kept = ""
    private var isTeaching = false
    private var spoken: (() -> String)?
    /// What was being said when somebody interrupted, to keep it out of their words.
    private var echo: EchoFilter?
    private var vocabulary: [String] = []
    private var voicedBefore = 0.0
    /// The end of what Handsaloud said, while words that began over it are still arriving.
    private var tail: EchoFilter?

    private static let patience: Duration = .seconds(8)
    /// Recognition runs a little behind, so a voice that is still going gets this much longer.
    private static let longestLag: Duration = .milliseconds(2_500)
    /// Filtering takes some power and can change how music sounds, so it stops after this much silence.
    private static let longestIdle: Duration = .seconds(90)
    private static let mostRecoveries = 6
    private static let log = Logger(subsystem: "Handsaloud", category: "microphone")

    public init() {
        microphone = OpenMicrophone(meter: meter)
        microphone.onLoss = { [weak self] in self?.recover() }
        microphone.onSteady = { [weak self] in self?.settle() }
    }

    /// Names people often say to a computer that a recogniser may not expect.
    public static let commonNames = ["GitHub", "Chrome", "Safari", "YouTube", "Gmail", "Google", "WhatsApp", "LinkedIn", "Instagram", "Facebook", "Netflix", "Spotify", "ChatGPT", "Claude", "Slack", "Notion", "Figma", "Wikipedia"]

    /// Whether speech in this language stays on the Mac.
    public static func isPrivate(locale: String) -> Bool {
        // Asked all the time, and slow to find out. A language never stops working on this Mac.
        if onDevice.contains(locale) { return true }
        guard recognizer(locale)?.supportsOnDeviceRecognition == true else { return false }
        onDevice.insert(locale)
        return true
    }
    private static var onDevice: Set<String> = []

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
        rest()
        guard let recognizer = Self.recognizer(locale), recognizer.isAvailable else {
            cancel()
            throw DesktopError("Speech recognition is not available for this language right now.")
        }
        activeRecognizer = recognizer
        self.vocabulary = vocabulary
        do { try record(with: recognizer) } catch { cancel(); throw error }
        self.ending = ending
        isListening = true
        isAddressed = true
        voicedBefore = meter.voicedSeconds
        wasInterruption = false
        wait(Self.patience)
    }

    /// Opens the microphone for a request that has already begun.
    private func record(with recognizer: SFSpeechRecognizer, isPressed: Bool = true) throws {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = Array(vocabulary.prefix(100))
        // Runs on the audio thread, so it is created outside the main actor.
        microphone.feed(Self.receiver(request))
        try microphone.open(choice(isPressed: isPressed))
        recognize(request, recognizer)
    }

    private func choice(isPressed: Bool = false) -> OpenMicrophone.Kind {
        MicrophoneChoice(needsClean: isOverVoice || (!isTeaching && expectsToSpeak()), hearsSpeakers: Microphone.hearsSpeakers, isBluetooth: Microphone.isBluetooth,
                         isPressed: isPressed, current: microphone.kind).kind
    }

    /// Waits for the name. Recognition runs on this Mac only, so this fails for languages that need a server.
    /// - Parameter isTeaching: reports every call to `onCall` instead of waking. It listens in
    ///   exactly the same way, so what is learned is what will be heard later.
    ///   - vocabulary: names worth recognising in the request that follows.
    ///   - isOpen: takes anything that is said as a request.
    ///   - spoken: what Handsaloud is saying right now. Anything else that is said interrupts it.
    public func standBy(locale: String, phrase: WakePhrase, vocabulary: [String] = [], isTeaching: Bool = false, isOpen: Bool = false, spoken: (() -> String)? = nil) throws {
        // Somebody began to talk just before the voice ended. Starting over would lose their first words.
        if isStandingBy, isOverVoice, isOpen, spoken == nil, !isTeaching, recovery == nil, gate?.isPassing == true {
            tail = self.spoken.map { EchoFilter(spoken: $0()) }
            self.spoken = nil
            self.isOpen = true
            isOverVoice = false
            self.phrase = phrase
            self.vocabulary = vocabulary
            if !text.isEmpty { checkForName(text) }
            return
        }
        rest()
        wasInterruption = false
        guard let recognizer = Self.recognizer(locale), recognizer.supportsOnDeviceRecognition else {
            cancel()
            throw DesktopError("Waking by voice needs a language that this Mac can recognise by itself.")
        }
        activeRecognizer = recognizer
        self.phrase = phrase
        self.vocabulary = vocabulary
        self.spoken = spoken
        isOverVoice = spoken != nil
        self.isTeaching = isTeaching
        self.isOpen = isOpen
        // Without this it would look as if it were waiting, and never be started again.
        do { try waitForVoice() } catch { cancel(); throw error }
    }

    private func waitForVoice() throws {
        guard let activeRecognizer, let phrase else { return }
        let gate = makeGate(activeRecognizer, phrase)
        microphone.feed { gate.process($0) }
        try microphone.open(choice())
    }

    // MARK: Keeping the microphone

    /// All is well for a while, so the next loss is handled quickly again. Long silences need no filter.
    private func settle() {
        recoveries = 0
        guard microphone.kind == .clean, isStandingBy, !isOverVoice, gate?.isPassing != true, meter.silence > Self.longestIdle, let activeRecognizer, let phrase else { return }
        let gate = makeGate(activeRecognizer, phrase)
        microphone.feed { gate.process($0) }
        do { try microphone.open(Microphone.isBluetooth ? .builtIn : .chosen) } catch { recover() }
    }

    private func recover() {
        // Closed already. Whoever listens next opens it again.
        guard isListening || isStandingBy, recovery == nil else { return }
        timer?.cancel()
        microphone.feed(nil)
        microphone.close()
        // Results of the old recording must not end the new one.
        session += 1
        task?.cancel()
        task = nil
        gate = nil
        tail = nil
        guard recoveries < Self.mostRecoveries else { giveUp(); return }
        let pause = Self.pause(beforeRecovery: recoveries)
        recoveries += 1
        recovery = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled, let self else { return }
            recovery = nil
            reopen()
        }
    }

    /// Short at first, because somebody may be talking. Devices that keep changing get more time.
    nonisolated static func pause(beforeRecovery count: Int) -> Duration { .milliseconds(min(150 << min(count, 4), 2_000)) }

    private func reopen() {
        do {
            if isListening {
                guard let activeRecognizer else { return }
                kept = text
                call = nil
                echo = nil
                isOverVoice = false
                try record(with: activeRecognizer, isPressed: !expectsToSpeak())
                text = kept
                wait(kept.isEmpty ? Self.patience : Self.longestLag)
            } else { try waitForVoice() }
            Self.log.notice("The microphone changed and was opened again, try \(self.recoveries, privacy: .public)")
        } catch {
            recover()
        }
    }

    private func giveUp() {
        // Whatever was understood so far still counts.
        if isListening { complete(session: session) } else { cancel(); onInterruption() }
    }

    nonisolated static func join(_ before: String, _ after: String) -> String {
        before.isEmpty ? after : after.isEmpty ? before : before + " " + after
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
        isStandingBy = true
        return gate
    }

    private func handle(_ event: WakeGate.Event, _ recognizer: SFSpeechRecognizer) {
        guard isStandingBy, recovery == nil else { return }
        switch event {
        case .opened(let request):
            // The next call came before the last one was finished.
            if isTeaching { reportCall() }
            guard isStandingBy else { return }
            tail = nil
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
            rest()
            onStop()
            closeIfUnused()
        case .speech(let words):
            guard allowsInterruption() else { return }
            echo = filter
            wasInterruption = true
            call = nil
            begin(words, isAddressed: false)
        }
    }

    private func checkForName(_ heard: String) {
        var heard = heard
        if let tail {
            // It began while Handsaloud was still speaking, so its own words may be in front.
            switch tail.judge(heard) {
            case .speech(let words): heard = words
            case .stop: heard = tail.strip(heard)
            case .echo: if SpokenAnswer(heard) == nil { return }
            }
        }
        let named = phrase?.call(in: heard)
        let call = isOpen ? named.flatMap { $0.isAtStart ? $0 : nil } : named
        guard isOpen ? !heard.isEmpty : call != nil, !ignoresName() else { return }
        let words = call?.request ?? heard
        self.call = call
        if isOverVoice || tail != nil { wasInterruption = true }
        echo = tail ?? echo
        begin(words, isAddressed: call != nil)
    }

    /// Somebody is talking to it. Everything from here on is their request.
    private func begin(_ words: String, isAddressed: Bool) {
        self.isAddressed = isAddressed
        let speaksFreely = isOpen || !isAddressed
        if let fresh = gate?.hold(), let activeRecognizer { recognize(fresh, activeRecognizer) }
        isStandingBy = false
        isListening = true
        voicedBefore = meter.voicedSeconds
        ending = .pause
        text = words
        if speaksFreely { onSpeech() } else { onWake() }
        // Whoever answered may have decided otherwise.
        guard isListening else { return }
        if !words.isEmpty { onPartial(words) }
        wait(words.isEmpty ? Self.patience : pause(words))
    }

    /// Stops recording and returns what was said.
    public func finish() {
        guard isListening else { return }
        stopRecording()
        request?.endAudio()
        guard !text.isEmpty || !kept.isEmpty || meter.voicedSeconds - voicedBefore > 0.2 else { complete(session: session); return }
        // Recognition normally answers at once. Do not hang if it does not.
        let current = session, isSudden = ending == .manual
        timer = Task { [weak self] in
            // After a pause everything has been understood already. Letting go of a key can be sudden.
            try? await Task.sleep(for: isSudden ? .milliseconds(900) : .milliseconds(450))
            if !Task.isCancelled { self?.complete(session: current) }
        }
    }

    /// Turns push-to-talk into normal listening without missing a word.
    public func finishAfterPause() {
        guard isListening, ending == .manual else { return }
        ending = .pause
        wait(text.isEmpty ? Self.patience : pause(text))
    }

    /// Stops everything and closes the microphone.
    public func cancel() {
        rest()
        microphone.close()
    }

    /// Forgets what was said and stops listening. The microphone stays open for whatever comes next.
    public func rest() {
        session += 1
        timer?.cancel()
        stopRecording()
        gate = nil
        tail = nil
        phrase = nil
        call = nil
        kept = ""
        recoveries = 0
        isTeaching = false
        isOpen = false
        isOverVoice = false
        spoken = nil
        echo = nil
        task?.cancel()
        task = nil
        request = nil
    }

    private func closeIfUnused() { if !isListening, !isStandingBy { microphone.close() } }

    private func receive(_ heard: String?, isFinal: Bool, failure: String?, session: Int) {
        guard session == self.session else { return }
        if isStandingBy {
            if isTeaching {
                if let heard, !heard.isEmpty { text = heard }
                if isFinal || failure != nil { reportCall() }
            } else if let heard {
                text = heard
                isOverVoice ? checkForInterruption(heard) : checkForName(heard)
            }
            return
        }
        // After a pause the recogniser may start over, without the name in front.
        if let heard, let phrase, phrase.call(in: heard)?.isAtStart == true { isAddressed = true }
        let words = heard.flatMap { Self.words(in: $0, phrase: phrase, call: call, isFinal: isFinal) }.map { Self.join(kept, echo?.strip($0) ?? $0) }
        if let words, words != text {
            text = words
            onPartial(words)
            if isListening, ending == .pause { wait(words.isEmpty ? Self.patience : pause(words)) }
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
            while !Task.isCancelled, let self, meter.silence < min(duration, TurnTiming.pause), .now < limit {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !Task.isCancelled { self?.finish() }
        }
    }

    private func complete(session: Int) {
        guard session == self.session else { return }
        let result = text
        heardVoice = meter.voicedSeconds - voicedBefore > 0.5
        rest()
        onFinal(result)
        closeIfUnused()
    }

    private func stopRecording() {
        isListening = false
        isStandingBy = false
        recovery?.cancel()
        recovery = nil
        microphone.feed(nil)
    }

    private nonisolated static func receiver(_ request: SFSpeechAudioBufferRecognitionRequest) -> OpenMicrophone.Receiver { { request.append($0) } }

    private nonisolated static func recognize(
        _ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
        _ handler: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, result?.isFinal ?? false, error?.localizedDescription)
        }
    }
}
