import AppKit
import HandsaloudCore
import HandsaloudMac
import Observation
import os

struct Activity: Identifiable, Equatable {
    enum Kind { case request, step, reply, problem }
    enum State { case running, done, failed }
    var id = UUID()
    var kind: Kind
    var text: String
    var state = State.done
    var detail = ""
}

/// Connects the voice, the agent and the interface.
@MainActor @Observable final class AppModel {
    // MARK: What the interface shows

    private(set) var configuration: Configuration
    private(set) var isListening = false
    private(set) var isThinking = false
    private(set) var isActing = false
    private(set) var isSpeaking = false
    private(set) var problem = ""
    private(set) var approval: ApprovalRequest?
    /// Your words, as they are recognised.
    private(set) var heard = ""
    /// What Handsaloud is saying.
    private(set) var reply = ""
    private(set) var step = ""
    private(set) var activity: [Activity] = []
    private(set) var spent = 0.0
    private(set) var spentOnVoice = 0.0
    /// Why the natural voice is not being used.
    private(set) var voiceProblem = ""
    private(set) var granted: Set<Permission> = []
    private(set) var keyCheck = KeyCheck.unknown
    var shortcutWorks = true
    var isTyping = false
    /// Waiting for its name.
    private(set) var isStandingBy = false
    /// Awake until told to sleep, listening again after every reply.
    private(set) var isConversing = false
    /// Awake, but people are talking to each other, so only its name counts until then.
    private(set) var needsName = false
    /// Why it cannot wait for its name.
    private(set) var wakeProblem = ""
    /// The open page of settings, or nil when they are closed.
    var settingsPage: SettingsPage? {
        didSet { if settingsPage != .voice { stopTeaching() } }
    }
    /// A name being taught, by saying it a few times.
    private(set) var lesson: NameLesson?
    /// How the last lesson ended.
    private(set) var lessonProblem = ""

    enum KeyCheck: Equatable { case unknown, checking, valid(KeyStatus), invalid(String) }

    var phase: Phase {
        if approval != nil { .asking } else if isListening || lesson != nil || teaching != nil { .listening } else if isActing { .acting }
        else if isSpeaking { .speaking } else if isThinking { .thinking } else if !problem.isEmpty { .failed }
        else if isWaiting { .listening } else { .resting }
    }
    var isBusy: Bool { task != nil }
    /// In a conversation, and it is your turn.
    var isWaiting: Bool { isConversing && !needsName && !isBusy && !isSpeaking && !isListening && approval == nil }
    var isSetUp: Bool { configuration.isReady && granted.count == Permission.allCases.count }

    /// A task you are showing it right now.
    struct Teaching: Equatable {
        var name: String
        var steps: [RoutineStep] = []
        var leftOut = ""
    }
    private(set) var teaching: Teaching?
    /// How the last recording ended.
    private(set) var teachingProblem = ""
    var title: String { teaching != nil && approval == nil ? "Watching" : phase.title }
    /// Where the current request is being carried out.
    private(set) var workPlace = WorkPlace.front
    /// Working out of sight, so the orb does not need the middle of your screen.
    var isWorkingBehind: Bool { isBusy && workPlace == .background && approval == nil && !isListening && !isSpeaking }
    /// The name of the only app that may be used, in private mode.
    var privateAppName: String? { configuration.privateApp.isEmpty ? nil : Self.name(ofApp: configuration.privateApp) }
    /// Why other AI tools cannot connect.
    private(set) var toolProblem = ""
    let librarian: Librarian

    // MARK: Connections to windows

    @ObservationIgnored var onReach: (ScreenPoint) -> Void = { _ in }
    @ObservationIgnored var onMark: (MarkKind, ScreenPoint, ScreenRect?, String) -> Void = { _, _, _, _ in }
    @ObservationIgnored var onClearMarks: () -> Void = {}
    /// Called by name, so the orb should appear.
    @ObservationIgnored var onWake: () -> Void = {}
    @ObservationIgnored var clearWay: (ScreenPoint) async -> Void = { _ in }

    // MARK: Parts

    private static let log = Logger(subsystem: "Handsaloud", category: "speed")

    @ObservationIgnored let loader: ConfigurationLoader
    @ObservationIgnored private let ears = SpeechInput()
    @ObservationIgnored private let voice = SpeechOutput()
    @ObservationIgnored private let takeover = TakeoverMonitor()
    @ObservationIgnored private var desktop: (any Desktop)!
    @ObservationIgnored private var client: OpenRouterClient
    @ObservationIgnored private var agent: Agent?
    @ObservationIgnored private let tools = ToolHost()
    @ObservationIgnored private let watcher = RoutineWatcher()
    @ObservationIgnored private var recorder = RoutineRecorder()
    /// The request that is running, and who waits for its result.
    @ObservationIgnored private var job: Job?
    @ObservationIgnored private var due: [(item: Schedule, since: Date)] = []
    /// The way of seeing was changed during a task. It counts from the next one.
    @ObservationIgnored private var needsNewDesktop = false
    @ObservationIgnored private var throttle = Throttle()
    /// A request from another program that you have not answered yet.
    @ObservationIgnored private var waitingTicket: ToolHost.Ticket?

    private struct Job {
        var source: RequestSource
        var ticket: ToolHost.Ticket?
        var steps = 0
        var onEnd: (Outcome) -> Void = { _ in }
        /// Another program reads the answer, so it is not spoken.
        var isQuiet: Bool { ticket != nil }
    }
    private var task: Task<Void, Never>?
    @ObservationIgnored private var answer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var chunker = SentenceChunker()
    @ObservationIgnored private var recap: [Exchange] = []
    @ObservationIgnored private var appNames: Set<String> = []
    /// One more try when the name was heard but the request was not.
    @ObservationIgnored private var hasSecondChance = false
    private var vocabulary: [String] { SpeechInput.commonNames + appNames.sorted() }
    @ObservationIgnored private var prepared: (task: Task<ScreenState?, Never>, at: Date, app: pid_t?, scope: WorkScope)?
    /// Work that was called off and may not have ended yet. Nothing new touches the screen before it has.
    @ObservationIgnored private var loose: Task<Void, Never>?
    @ObservationIgnored private var previousApp: NSRunningApplication?
    @ObservationIgnored private var actingEnds: Task<Void, Never>?
    @ObservationIgnored private var lastContact = Date.distantPast
    @ObservationIgnored private var silentTries = 0
    @ObservationIgnored private var isLocked = false
    /// Things heard in a row that were not meant for Handsaloud.
    @ObservationIgnored private var ignored = 0
    @ObservationIgnored private var isLeaving = false
    /// The microphone was opened again without a click or the name.
    @ObservationIgnored private var reopened = false
    @ObservationIgnored private var conversation = Conversation.none
    @ObservationIgnored private var isRequestOverheard = false
    @ObservationIgnored private var microphoneTries = 0
    @ObservationIgnored private var microphoneRetry: Task<Void, Never>?
    /// Listening for the answer to a question it asked outside a conversation.
    @ObservationIgnored private var expectsAnswer = false
    @ObservationIgnored private var lessonTimeout: Task<Void, Never>?

    init(loader: ConfigurationLoader = ConfigurationLoader()) {
        self.loader = loader
        let configuration = loader.load()
        self.configuration = configuration
        client = OpenRouterClient(configuration: configuration)
        librarian = Librarian(folder: loader.libraryFolder)
        librarian.remembers = configuration.remembers
        desktop = makeDesktop()
        voice.configure(configuration)
        refreshPermissions()

        ears.onPartial = { [weak self] in self?.hear($0) }
        ears.onFinal = { [weak self] in self?.finishHearing($0) }
        ears.onWake = { [weak self] in self?.wokenByName() }
        ears.onSpeech = { [weak self] in self?.heardMore() }
        ears.ignoresName = { [weak self] in
            guard let self, isSpeaking else { return false }
            return configuration.wakePhrase.request(in: voice.spoken) != nil
        }
        // While it works or says goodbye, only its name or "stop" gets through, or a question it has just asked.
        ears.allowsInterruption = { [weak self] in self.map { (!$0.isBusy && !$0.isLeaving) || $0.approval != nil } ?? false }
        ears.expectsToSpeak = { [weak self] in self.map { $0.isConversing && $0.configuration.canBeInterrupted && $0.configuration.voice != .off } ?? false }
        ears.pause = { [weak self] in self?.pause(after: $0) ?? TurnTiming.pause }
        ears.onStop = { [weak self] in
            guard let self else { return }
            isStandingBy = false
            noteInterruption()
            if approval != nil { decide(false) } else { stop() }
        }
        ears.onCall = { [weak self] in self?.learn($0) }
        ears.onInterruption = { [weak self] in
            self?.isStandingBy = false
            self?.stopTeaching(because: "The microphone changed. Try again.")
            Task { try? await Task.sleep(for: .seconds(1)); self?.standBy() }
        }
        voice.onStart = { [weak self] in
            self?.isSpeaking = true
            // It should hear its name while speaking, but not itself.
            self?.standBy()
        }
        voice.onProblem = { [weak self] in
            guard let self, voiceProblem != $0 ?? "" else { return }
            voiceProblem = $0 ?? ""
            if !voiceProblem.isEmpty { activity.append(Activity(kind: .problem, text: voiceProblem, state: .failed)) }
        }
        voice.onBilled = { [weak self] in
            guard let self else { return }
            spentOnVoice += Double($0) * (self.configuration.speechPreset?.price ?? 0)
        }
        voice.onFinish = { [weak self] in self?.finishSpeaking() }
        takeover.onEscapeTwice = { [weak self] in self?.goToSleep() }
        takeover.onMouse = { [weak self] in self?.userTookOver() }
        librarian.onDue = { [weak self] items in
            guard let self else { return }
            // One run is enough, however often it came due while something else was going on.
            for item in items { due.removeAll { $0.item.id == item.id }; due.append((item, .now)) }
            runDue()
        }
        watcher.onEvent = { [weak self] in self?.record($0) }
        connectTools()
    }

    private func makeDesktop() -> MacDesktop {
        MacDesktop(isLive: configuration.vision == .live) { [weak self] point in await self?.clearWay(point) }
    }

    func start() {
        takeover.start()
        previousApp = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app, app != .current { self?.previousApp = app }
                self?.refreshPermissions()
            }
        }
        Task {
            appNames = await AppFinder.shared.names()
            // Start waiting again, now knowing the names of the apps.
            if ears.isStandingBy, lesson == nil { ears.rest(); standBy() }
        }
        // Nobody should be able to use a locked Mac by talking to it.
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isLocked = locked
                    if locked { self.cancelTeaching(); self.goToSleep() }
                    self.librarian.isPaused = locked
                    self.serveTools()
                    self.standBy()
                }
            }
        }
        if configuration.hasKey { checkKey() }
        standBy()
        librarian.start()
        serveTools()
    }

    // MARK: Waking by name

    /// Waits for the name, or stops waiting, whichever is right at the moment. Safe to call at any time.
    func standBy() {
        if !due.isEmpty { Task { runDue() } }
        guard !isListening, lesson == nil else { return }
        let canListen = configuration.isReady && !isLocked && Permission.microphone.isGranted && Permission.speech.isGranted
        let isOpen = isWaiting
        let isPrivate = SpeechInput.isPrivate(locale: configuration.locale)
        guard canListen, isOpen || configuration.wakesByVoice || (isConversing && isPrivate) else {
            ears.cancel()
            isStandingBy = false
            return
        }
        // Some languages need Apple's servers, which only take one request at a time.
        if isOpen, !isPrivate { listen(); reopened = isListening; return }
        let overVoice = isSpeaking && configuration.canBeInterrupted
        guard !ears.isStandingBy || ears.isOpen != isOpen || ears.isOverVoice != overVoice else { return }
        do {
            try ears.standBy(locale: configuration.locale, phrase: configuration.wakePhrase, vocabulary: vocabulary, isOpen: isOpen,
                             spoken: overVoice ? { [weak self] in self?.voice.spoken ?? "" } : nil)
            isStandingBy = !isOpen
            wakeProblem = ""
            microphoneTries = 0
            microphoneRetry?.cancel()
        } catch {
            isStandingBy = false
            wakeProblem = error.localizedDescription
            // A microphone can take a moment to come back after sleep or unplugging, or a whole afternoon.
            microphoneTries += 1
            microphoneRetry?.cancel()
            microphoneRetry = Task {
                try? await Task.sleep(for: .seconds(microphoneTries <= 5 ? 3 : 30))
                if !Task.isCancelled { standBy() }
            }
        }
    }

    /// Whether this name was taught before.
    func isTaught(_ name: String) -> Bool { configuration.wakeLearned.keys.contains { WakePhrase.isSame($0, name) } }

    func teach(_ name: String) {
        if isBusy || isListening { stop() }
        voice.stop()
        lessonProblem = ""
        for permission in [Permission.microphone, .speech] where !permission.isGranted {
            Task {
                await permission.request()
                refreshPermissions()
                if permission.isGranted { teach(name) }
            }
            return
        }
        do {
            try ears.standBy(locale: configuration.locale, phrase: configuration.wakePhrase, vocabulary: vocabulary, isTeaching: true)
            isStandingBy = false
            lesson = NameLesson(name: name)
            waitForCall()
        } catch {
            lessonProblem = error.localizedDescription
            standBy()
        }
    }

    func stopTeaching(because reason: String = "") {
        guard lesson != nil else { return }
        lessonTimeout?.cancel()
        lesson = nil
        lessonProblem = reason
        ears.cancel()
        standBy()
    }

    private func learn(_ call: String) {
        guard var current = lesson else { return }
        current.add(call)
        lesson = current
        if current.isComplete {
            // Only names still in use are kept.
            var learned = configuration.wakeLearned.filter { old in configuration.wakePhrase.names.contains { WakePhrase.isSame($0, old.key) } && !WakePhrase.isSame(old.key, current.name) }
            learned[current.name] = current.spellings
            stopTeaching()
            save("HANDSALOUD_WAKE_LEARNED", WakePhrase.formatLearned(learned))
        } else if current.isStuck {
            if case .tooCommon(let word) = current.lastAnswer {
                stopTeaching(because: "“\(current.name)” sounds like “\(word)”, which people say all the time. Choose a longer name.")
            } else {
                stopTeaching(because: "“\(current.name)” sounded different each time. Try again somewhere quieter, or choose another name.")
            }
        } else { waitForCall() }
    }

    private func waitForCall() {
        lessonTimeout?.cancel()
        lessonTimeout = Task {
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { stopTeaching(because: "Nothing was heard. Check the microphone, then try again.") }
        }
    }

    private func wokenByName() {
        noteInterruption()
        isStandingBy = false
        isListening = true
        voice.stop()
        problem = ""
        heard = ""
        if !isBusy { reload(); reply = ""; step = ""; onClearMarks() }
        hasSecondChance = true
        beginConversation()
        onWake()
        warmUp()
        invite()
    }

    // MARK: Conversation

    /// The model should know that its last answer was not heard to the end.
    private func noteInterruption() {
        guard isSpeaking, !isBusy, let last = recap.indices.last else { return }
        recap[last].wasCutOff = true
    }

    private func beginConversation() {
        isConversing = configuration.keepsTalking
        isLeaving = false
        ignored = 0
        needsName = false
    }

    /// Somebody spoke during the conversation. No name is needed.
    private func heardMore() {
        noteInterruption()
        isListening = true
        isStandingBy = false
        // It may have been speaking.
        voice.stop()
        problem = ""
        heard = ""
        guard !isBusy else { return }
        // Talking to it starts a conversation, also when the last request was typed.
        if !isConversing, approval == nil, teaching == nil { beginConversation() }
        reload()
        reply = ""
        step = ""
        onClearMarks()
        warmUp()
    }

    /// Ends the conversation and everything that is running.
    func goToSleep(saying words: String = "") {
        isConversing = false
        isLeaving = false
        cancelTeaching()
        stop()
        step = ""
        guard !words.isEmpty else { return }
        reply = words
        isLeaving = configuration.voice != .off
        voice.say(words)
    }

    /// A soft sound when only the name was said, so you know it is your turn without looking.
    private func invite() {
        guard configuration.voice != .off else { return }
        Task {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(100))
                guard isListening, heard.isEmpty else { return }
                if ears.meter.silence > .milliseconds(600) {
                    let sound = NSSound(named: "Tink")
                    sound?.volume = 0.5
                    sound?.play()
                    return
                }
            }
        }
    }

    /// Something was said after the name, but no words came through. Going quiet would look like being ignored.
    private func askAgain() {
        hasSecondChance = false
        reply = "Sorry, I didn’t catch that. Could you say it again?"
        // Listening starts by itself after a spoken question.
        if configuration.voice == .off { listen() } else { voice.say(reply) }
    }

    /// How to call it, for the interface.
    var howToCall: String {
        let name = configuration.wakePhrase.names[0]
        if isStandingBy { return "Say “\(name)”, then tell it what you need." }
        return shortcutWorks ? "Press Control-Option-Space from any app, then speak." : "Click the orb, then speak."
    }

    /// The sound the orb should move to.
    var sound: Sound { isListening || isWaiting || lesson != nil ? ears.meter.sound : isSpeaking ? voice.meter.sound : Sound() }

    // MARK: Listening

    func toggleListening() {
        if isListening { ears.finish() } else if isWaiting { goToSleep() } else { listen(); beginConversation() }
    }

    func listen(untilRelease: Bool = false) {
        stopTeaching()
        voice.stop()
        // Picks up edits to .env without a restart.
        if !isBusy { reload() }
        guard configuration.isReady else { fail("Add your OpenRouter key first. Open Settings, then Model."); return }
        for permission in [Permission.microphone, .speech] where !permission.isGranted {
            Task {
                await permission.request()
                refreshPermissions()
                if permission.isGranted { listen(); beginConversation() }
            }
            return
        }
        do {
            try ears.start(locale: configuration.locale, ending: untilRelease ? .manual : .pause, vocabulary: vocabulary)
        } catch {
            // Trying again at once would fail the same way.
            isConversing = false
            fail(error.localizedDescription)
            standBy()
            return
        }
        isStandingBy = false
        reopened = false
        expectsAnswer = false
        problem = ""
        heard = ""
        if !isBusy { reply = ""; step = ""; onClearMarks() }
        isListening = true
        warmUp()
    }

    func finishListening() { if isListening { ears.finish() } }
    func finishListeningAfterPause() { ears.finishAfterPause(); beginConversation() }

    private func hear(_ text: String) {
        heard = text
        // Look at the screen while the sentence is still being spoken, so the model can start sooner.
        if !isBusy { renewDesktop() }
        if !isBusy, teaching == nil, prepared == nil || Date.now.timeIntervalSince(prepared!.at) > 3 {
            let desktop = desktop!, wantsPicture = configuration.vision != .demand, scope = WorkScope(configuration), front = NSWorkspace.shared.frontmostApplication
            // Looking early must not bring the chosen app forward, or show another one.
            guard scope.onlyApp == nil || scope.onlyApp == front?.bundleIdentifier else { return }
            dropPrepared()
            let before = loose
            prepared = (Task {
                await before?.value
                guard !Task.isCancelled, (try? await desktop.begin(scope)) != nil else { return nil }
                let state = try? await desktop.observe(screenshot: wantsPicture)
                await desktop.end()
                return state
            }, .now, front?.processIdentifier, scope)
        }
    }

    private func finishHearing(_ text: String) {
        isListening = false
        defer { standBy() }
        if text.isEmpty {
            // Give a second chance to answer a question, then wait for a click.
            if approval != nil, silentTries < 1 { silentTries += 1; listen() }
            else if approval == nil, !isBusy, hasSecondChance, ears.heardVoice { askAgain() }
            return
        }
        // A yes has to be said after the question, so that no echo can ever approve anything.
        if approval != nil, ears.wasInterruption, SpokenAnswer(text) == .yes { listen(); return }
        // "Okay" may be meant for a colleague, when the question came up by itself.
        if approval != nil, let job, job.source != .person, SpokenAnswer.isCasual(text) { listen(); return }
        heard = text
        if expectsAnswer, approval == nil { beginConversation() }
        conversation = !isConversing ? .none : ears.isAddressed && !reopened ? .addressed : .overheard
        submit(text)
        conversation = .none
    }

    /// A command that is complete needs no waiting, and an unfinished sentence gets more time.
    private func pause(after text: String) -> Duration {
        if approval != nil, SpokenAnswer(text) != nil { return TurnTiming.quick }
        let isCommand = teaching == nil && InstantCommand.parse(text, names: configuration.wakePhrase.names) { [appNames] in appNames.contains($0) } != nil
        return TurnTiming.pause(after: text, isCommand: isCommand)
    }

    // MARK: Requests

    func submit(_ words: String) {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        problem = ""
        heard = text
        if teaching != nil {
            if TeachingPhrase.isDone(text) { finishTeaching() } else if TeachingPhrase.isCancel(text) { cancelTeaching() }
            return
        }
        let instant = InstantCommand.parse(text, names: configuration.wakePhrase.names) { [appNames] in appNames.contains($0) }
        if instant == .sleep { goToSleep(saying: "Okay, going to sleep."); return }

        if approval != nil {
            switch SpokenAnswer(text) {
            case .yes: decide(true)
            case .no: decide(false)
            case nil:
                // Anything longer is a change of plan, which is a no to this step.
                activity.append(Activity(kind: .request, text: text))
                if let agent { Task { [conversation] in await agent.steer(text, isOwnWords: conversation != .overheard) } }
                decide(false)
            }
            return
        }

        if instant == .stop { stop(); return }
        if !isBusy, let name = TeachingPhrase.start(text) { startTeaching(name); return }
        activity.append(Activity(kind: .request, text: text))
        if isBusy, let agent {
            Task { [conversation] in await agent.steer(text, isOwnWords: conversation != .overheard) }
            return
        }
        if case .action(let action) = instant, configuration.mode == .act {
            run(text) { await $0.perform(action) }
            return
        }
        if let (routine, changes) = librarian.library.routines.match(text) { perform(routine, changes: changes, as: text); return }
        guard configuration.isReady else { fail("Add your OpenRouter key first. Open Settings, then Model."); return }
        let scope = WorkScope(configuration, request: text)
        if scope.onlyApp == nil { librarian.used(previousApp) }
        run(text, scope: scope) { [weak self, conversation] agent in await agent.run(text, prepared: await self?.takePrepared(for: scope), conversation: conversation) }
    }

    private func run(_ request: String, scope: WorkScope? = nil, job: Job = Job(source: .person), _ work: @escaping @MainActor (Agent) async -> Outcome) {
        let scope = scope ?? WorkScope(configuration, request: request)
        self.job = job
        isRequestOverheard = conversation == .overheard
        renewDesktop()
        workPlace = scope.place
        voice.stop()
        reply = ""
        step = ""
        chunker = SentenceChunker()
        onClearMarks()
        // Events arrive from the agent in order and are shown in order.
        let (events, sender) = AsyncStream<AgentEvent>.makeStream()
        let agent = Agent(
            provider: client, desktop: desktop, configuration: configuration, recap: job.source == .person ? recap : [],
            scope: scope, source: job.source, helper: librarian,
            approve: { [weak self] in await self?.ask($0) ?? false }, onEvent: { sender.yield($0) }
        )
        self.agent = agent
        // Shown at once, before the first look at the screen.
        isThinking = true
        isActing = false
        let base = spent
        if prepared?.scope != scope { dropPrepared() }
        let before = loose, early = prepared?.task
        task = Task { [weak self] in
            // The limits of this task must be the last ones that are set.
            // Something stuck must not hold up everything after it.
            let isFree = (try? await limited(.seconds(3), or: "") { () async -> Void in await before?.value; _ = await early?.value }) != nil
            guard !Task.isCancelled else { return }
            guard isFree else { self?.startOver(request, scope: scope, job: job, work); return }
            // Something that starts by itself in the background must not move your windows.
            if job.source == .person || scope.place == .front { await self?.returnToPreviousApp() }
            let listener = Task { @MainActor [weak self] in
                for await event in events {
                    // After you stopped it, only what it cost still counts.
                    if case .usage = event {} else if self?.agent !== agent { continue }
                    self?.show(event, base: base)
                }
            }
            let outcome = await work(agent)
            sender.finish()
            await listener.value
            guard !Task.isCancelled else { return }
            self?.finish(request, outcome)
        }
        // From here on only its name interrupts the work.
        standBy()
    }

    /// The same request with fresh eyes and hands, after the old ones got stuck.
    private func startOver(_ request: String, scope: WorkScope, job: Job, _ work: @escaping @MainActor (Agent) async -> Outcome) {
        Self.log.error("The last request did not let go of the screen, so it was left behind.")
        let wasOverheard = isRequestOverheard
        loose = nil
        prepared = nil
        needsNewDesktop = true
        run(request, scope: scope, job: job, work)
        isRequestOverheard = wasOverheard
    }

    private func finish(_ request: String, _ outcome: Outcome) {
        let source = job?.source ?? .person
        task = nil
        agent = nil
        isThinking = false
        lastContact = .now
        conclude(outcome)
        // What another program asked for is not part of your conversation.
        let before = recap
        defer { if source != .person { recap = before } }
        switch outcome {
        case .finished(let text) where Conversation.signal(in: text) != nil:
            // A signal for the app, not a reply.
            if let start = activity.lastIndex(where: { $0.kind == .request }) { activity.removeSubrange(start...) }
            reply = ""
            heard = ""
            ignored += 1
            if Conversation.signal(in: text) == .sleep { goToSleep(saying: "Okay, going to sleep.") }
            // A television or a meeting would go on forever, and every sentence costs a little.
            // It stays awake, and waits for its name.
            else if ignored >= 3 { needsName = true }
        case .finished(let text):
            ignored = 0
            needsName = false
            // Text was spoken while it streamed in.
            if !text.isEmpty { recap.append(Exchange(request: request, reply: text, isOwnWords: !isRequestOverheard)) }
        case .stopped:
            recap.append(Exchange(request: request, reply: "Stopped before finishing.", isOwnWords: !isRequestOverheard))
            step = "Okay, I left it as it was."
        case .failed(let message):
            recap.append(Exchange(request: request, reply: "Not finished. \(message)", isOwnWords: !isRequestOverheard))
            fail(message)
        }
        recap = recap.suffix(6)
        standBy()
    }

    private func show(_ event: AgentEvent, base: Double) {
        switch event {
        case .thinking:
            isThinking = true
        case .text(let text):
            if activity.last?.kind != .reply || activity.last?.state != .running {
                activity.append(Activity(kind: .reply, text: "", state: .running))
                reply = ""
            }
            activity[activity.count - 1].text += text
            reply += text
            if job?.isQuiet != true { chunker.add(text).forEach(voice.say) }
        case .replyEnded:
            if let rest = chunker.finish() { voice.say(rest) }
            if let last = activity.indices.last, activity[last].kind == .reply { activity[last].state = .done }
        case .acting(let id, let summary, let point):
            isActing = true
            // In the background the mouse is yours, so moving it means nothing.
            takeover.watchesMouse = workPlace == .front
            job?.steps += 1
            if let job, let ticket = job.ticket { tools.progress(ticket, step: job.steps) }
            actingEnds?.cancel()
            step = summary
            activity.append(Activity(id: id, kind: .step, text: summary, state: .running))
            if let point { onReach(point) }
        case .acted(let id, let error):
            takeover.watchesMouse = false
            if let index = activity.lastIndex(where: { $0.id == id }) {
                activity[index].state = error == nil ? .done : .failed
                activity[index].detail = error ?? ""
            }
            // Hold the colour briefly, so quick steps do not flicker.
            actingEnds = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled { self?.isActing = false }
            }
        case .marked(let kind, let point, let frame, let note):
            step = note
            onMark(kind, point, frame, note)
            activity.append(Activity(kind: .step, text: note.isEmpty ? "Pointed something out" : note))
        case .kept(let text):
            step = text
            activity.append(Activity(kind: .step, text: text))
        case .watching:
            step = "Watching the screen"
            activity.append(Activity(kind: .step, text: step))
        case .cameForward:
            workPlace = .front
        case .timed(let time):
            // Only durations, never what was said or seen.
            func seconds(_ part: Duration) -> String { String(format: "%.2f", part / .seconds(1)) }
            let line = "model \(seconds(time.reply)) s (began after \(seconds(time.firstAnswer))), actions \(seconds(time.actions)), settling \(seconds(time.settling)), looking \(seconds(time.looking))"
            Self.log.notice("step took: \(line, privacy: .public)")
        case .usage(let usage):
            spent = base + usage.cost
        }
    }

    // MARK: Approval

    private func ask(_ request: ApprovalRequest) async -> Bool {
        guard !Task.isCancelled, approval == nil else { return false }
        // Nobody may be there to answer something that started by itself.
        var patience: Task<Void, Never>?
        if job.map({ $0.source != .person }) ?? true {
            patience = Task { [weak self] in
                try? await Task.sleep(for: .seconds(180))
                if !Task.isCancelled { self?.decide(false) }
            }
        }
        defer { patience?.cancel() }
        silentTries = 0
        // What was said before the question cannot be the answer to it.
        ears.rest()
        isListening = false
        isStandingBy = false
        if let point = request.point { onReach(point) }
        let allowed = await withCheckedContinuation { continuation in
            answer = continuation
            approval = request
            // Must not end in words that count as a yes, in case the microphone hears it.
            voice.say("\(request.reason) Is that all right with you?")
            standBy()
            if configuration.voice == .off, Permission.microphone.isGranted, Permission.speech.isGranted { listen() }
        }
        activity.append(Activity(kind: .step, text: (allowed ? "You allowed: " : "You declined: ") + request.title, state: allowed ? .done : .failed))
        return allowed
    }

    func decide(_ allowed: Bool) {
        guard let answer else { return }
        self.answer = nil
        approval = nil
        if isListening { ears.rest(); isListening = false }
        standBy()
        voice.stop()
        answer.resume(returning: allowed)
    }

    private func finishSpeaking() {
        isSpeaking = false
        guard !isListening else { return }
        if isLeaving { isLeaving = false; reply = "" }
        // Leave the microphone open when a question was asked.
        let asked = reply.trimmingCharacters(in: .whitespacesAndNewlines).last.map { "?؟".contains($0) } ?? false
        guard approval != nil || (!isConversing && !isBusy && asked && problem.isEmpty) else {
            Task {
                // Lets the last word fade, so it does not answer itself.
                try? await Task.sleep(for: .milliseconds(250))
                // Listening for interruptions ends here. Outside a conversation only its name counts again.
                standBy()
            }
            return
        }
        let question = approval
        Task {
            // The same pause as above, so its last words are never taken for an answer.
            try? await Task.sleep(for: .milliseconds(250))
            guard !isListening, !isSpeaking, approval == question, question != nil || !isBusy else { return }
            listen()
            expectsAnswer = isListening && question == nil
        }
    }

    // MARK: Stopping

    func stop() {
        let wasBusy = isBusy, wasYours = job?.source ?? .person == .person
        if let task { task.cancel(); release(task) }
        task = nil
        agent = nil
        reply = ""
        decide(false)
        conclude(.stopped)
        stopTeaching()
        ears.rest()
        isStandingBy = false
        voice.stop()
        dropPrepared()
        actingEnds?.cancel()
        takeover.watchesMouse = false
        isListening = false
        isThinking = false
        isActing = false
        problem = ""
        step = ""
        onClearMarks()
        for index in activity.indices where activity[index].state == .running { activity[index].state = .failed }
        if wasBusy, let request = activity.last(where: { $0.kind == .request })?.text {
            if wasYours { recap.append(Exchange(request: request, reply: "Stopped before finishing, because the person asked to stop.", isOwnWords: !isRequestOverheard)) }
            step = "Stopped. Say “continue” to carry on."
        }
        standBy()
    }

    private func userTookOver() {
        guard isBusy else { return }
        stop()
        step = "You took over the mouse. Say “continue” to carry on."
    }

    private func fail(_ message: String) {
        problem = message
        activity.append(Activity(kind: .problem, text: message, state: .failed))
        voice.say(message)
    }

    func clearActivity() {
        activity = []
        recap = []
    }

    // MARK: Getting ready

    /// An early look that is no longer wanted. It still has to let go of the screen.
    private func dropPrepared() {
        guard let old = prepared?.task else { return }
        prepared = nil
        old.cancel()
        release(old)
    }

    private func release<Value: Sendable>(_ task: Task<Value, Never>) {
        let before = loose
        loose = Task { await before?.value; _ = await task.value }
    }

    private func takePrepared(for scope: WorkScope) async -> ScreenState? {
        defer { prepared = nil }
        guard let prepared, prepared.scope == scope, Date.now.timeIntervalSince(prepared.at) < 6,
              prepared.app == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        return await prepared.task.value
    }

    /// Opens the connection early, which saves a few hundred milliseconds on the first reply.
    private func warmUp() {
        guard configuration.hasKey, Date.now.timeIntervalSince(lastContact) > 45 else { return }
        lastContact = .now
        let client = client
        Task { _ = try? await client.keyStatus() }
    }

    /// Requests typed in Handsaloud's own window are about the app behind it.
    private func returnToPreviousApp() async {
        guard NSApp.isActive, let previousApp, !previousApp.isTerminated else { return }
        NSApp.yieldActivation(to: previousApp)
        previousApp.activate()
        try? await Task.sleep(for: .milliseconds(220))
    }

    func refreshPermissions() {
        let now = Set(Permission.allCases.filter(\.isGranted))
        if now != granted { granted = now; standBy() }
    }

    func reload() {
        // Falling back to the defaults could leave private mode without a word.
        guard loader.isReadable else { problem = "The settings file cannot be read, so nothing was changed."; return }
        let fresh = loader.load()
        guard fresh != configuration else { return }
        let changesPrivacy = fresh.privateApp != configuration.privateApp, changesVision = fresh.vision != configuration.vision
        let changesWaking = (fresh.wakesByVoice, fresh.wakeNames, fresh.locale) != (configuration.wakesByVoice, configuration.wakeNames, configuration.locale) || fresh.isReady != configuration.isReady || fresh.wakeLearned != configuration.wakeLearned
        configuration = fresh
        if !fresh.keepsTalking { isConversing = false }
        librarian.remembers = fresh.remembers
        if changesPrivacy {
            // What was seen in other apps must not follow into private mode, or out of it.
            if isBusy { stop() }
            recap = []
            dropPrepared()
        }
        if changesVision { needsNewDesktop = true; if !isBusy { renewDesktop() } }
        serveTools()
        if changesWaking { stopTeaching(); lessonProblem = "" }
        if changesWaking, !isListening {
            ears.cancel()
            isStandingBy = false
            wakeProblem = ""
            microphoneTries = 0
            standBy()
        }
        voiceProblem = ""
        client = OpenRouterClient(configuration: fresh)
        voice.configure(fresh)
    }

    private func renewDesktop() {
        guard needsNewDesktop else { return }
        needsNewDesktop = false
        dropPrepared()
        desktop = makeDesktop()
    }

    /// Writes a setting to `.env` and applies it at once.
    func save(_ key: String, _ value: String) {
        do {
            try loader.save(key, value: value)
            reload()
        } catch {
            problem = "The settings file could not be written. \(error.localizedDescription)"
        }
    }

    func saveKey(_ key: String) {
        save("OPENROUTER_API_KEY", key.trimmingCharacters(in: .whitespacesAndNewlines))
        problem = ""
        checkKey()
    }

    func checkKey() {
        guard configuration.hasKey else { keyCheck = .unknown; return }
        keyCheck = .checking
        let client = client
        Task {
            do { keyCheck = .valid(try await client.keyStatus()) }
            catch let error as OpenRouterError { keyCheck = .invalid(error.localizedDescription) }
            catch { keyCheck = .invalid("OpenRouter could not be reached. Check your connection.") }
        }
    }

    func previewVoice() {
        voice.stop()
        voiceProblem = ""
        voice.say("Hello. This is how I sound.")
    }

    // MARK: Taught tasks

    func startTeaching(_ name: String = "") {
        guard !isBusy, lesson == nil, teaching == nil else { return }
        teachingProblem = ""
        guard Permission.accessibility.isGranted else {
            teachingProblem = "Teaching needs the Accessibility permission. Turn it on under Access."
            fail(teachingProblem)
            return
        }
        voice.stop()
        reply = ""
        problem = ""
        recorder = RoutineRecorder(onlyApp: configuration.privateApp.isEmpty ? nil : configuration.privateApp)
        teaching = Teaching(name: name.isEmpty ? newTaskName : TeachingPhrase.tidy(name))
        watcher.start()
        onWake()
        voice.say("I’m watching. Show me, then say done.")
        standBy()
    }

    private var newTaskName: String {
        let taken = Set(librarian.library.routines.items.map(\.name))
        return (["New task"] + (2...200).map { "New task \($0)" }).first { !taken.contains($0) } ?? "New task"
    }

    private func record(_ event: RoutineRecorder.Event) {
        guard teaching != nil else { return }
        recorder.add(event)
        teaching?.steps = recorder.steps
        teaching?.leftOut = recorder.leftOut
        if recorder.isFull { finishTeaching() }
    }

    func rename(_ name: String) { if !name.isEmpty { teaching?.name = TeachingPhrase.tidy(name) } }

    func finishTeaching() {
        guard teaching != nil else { return }
        Task {
            // The last click may still be on its way.
            await watcher.finish()
            guard let done = teaching else { return }
            teaching = nil
            defer { standBy() }
            guard done.steps.contains(where: { $0.kind != .open }) else {
                teachingProblem = "Nothing was recorded. Click or type something in another app after you start."
                step = teachingProblem
                return
            }
            guard librarian.save(Routine(name: done.name, steps: done.steps)) else {
                teachingProblem = "There is no room for more tasks. Delete one first."
                step = teachingProblem
                return
            }
            reply = "Learned. Say “do \(done.name.lowercased())” and I’ll repeat it."
            voice.say(reply)
        }
    }

    func cancelTeaching() {
        guard teaching != nil else { return }
        watcher.stop()
        teaching = nil
        step = "Okay, I forgot what you showed me."
        standBy()
    }

    /// Repeats a taught task, with your changes if there are any.
    func perform(_ routine: Routine, changes: String = "", as request: String? = nil) {
        guard !isBusy, teaching == nil else { return }
        guard configuration.mode != .guide else { fail("“Show me” never clicks. Choose another mode to run a task."); return }
        let text = request ?? "Do \(routine.name)"
        if request == nil { activity.append(Activity(kind: .request, text: text)) }
        run(text) { await $0.replay(routine, changes: changes) }
        librarian.ran(routine.id)
    }

    // MARK: Schedules

    /// Runs what is due, as soon as nothing else is going on.
    private func runDue() {
        guard !due.isEmpty, !isBusy, !isListening, approval == nil, teaching == nil, lesson == nil, !isLocked else { return }
        let (item, since) = due.removeFirst()
        guard Date.now.timeIntervalSince(since) <= ScheduleBook.grace else {
            librarian.finished(item.id, result: "Missed, because something else was still open.")
            return runDue()
        }
        // It may have been deleted or switched off in the meantime.
        guard librarian.library.schedules.items.contains(where: { $0.id == item.id }) else { return }
        let routine = librarian.library.routines.match(item.request)
        guard configuration.isReady || routine != nil else { librarian.finished(item.id, result: "Not run, because there is no OpenRouter key."); return }
        activity.append(Activity(kind: .request, text: "Scheduled: \(item.title)"))
        // You may be in the middle of something, so the pointer stays yours.
        var scope = WorkScope(configuration)
        scope.place = .background
        let job = Job(source: .schedule) { [weak self] outcome in
            let result = switch outcome { case .finished(let text): text.isEmpty ? "Done." : text; case .stopped: "Stopped."; case .failed(let text): text }
            self?.librarian.finished(item.id, result: result)
        }
        onWake()
        run(item.request, scope: scope, job: job) { agent in
            if let (routine, changes) = routine { return await agent.replay(routine, changes: changes) }
            return await agent.run(item.request)
        }
        voice.say("It’s time for \(item.title).")
    }

    // MARK: Other AI tools

    private func conclude(_ outcome: Outcome) {
        let ended = job
        job = nil
        ended?.onEnd(outcome)
    }

    private var toolStatus: String {
        if isBusy || approval != nil || isListening || teaching != nil || lesson != nil { return "Handsaloud is busy." }
        return configuration.isReady && granted.contains(.accessibility) ? "Handsaloud is ready." : "Handsaloud is not set up yet."
    }

    private func connectTools() {
        tools.status = { [weak self] in self?.toolStatus ?? "" }
        tools.onStart = { [weak self] in await self?.start($1, $2, ticket: $0) ?? .init(text: ToolProtocolText.gone, failed: true) }
        tools.onStop = { [weak self] ticket in
            guard let self else { return }
            if waitingTicket == ticket { decide(false) } else if job?.ticket == ticket { stop() }
        }
    }

    /// Open only while you allow it and the Mac is unlocked.
    private func serveTools() {
        guard configuration.servesTools, !isLocked else { tools.stop(); toolProblem = ""; return }
        do { try tools.start(at: loader.toolSocket); toolProblem = "" }
        catch { toolProblem = "Other tools cannot connect. \(error.localizedDescription)" }
    }

    private func start(_ client: String, _ request: String, ticket: ToolHost.Ticket) async -> ToolHost.Answer {
        let busy = ToolHost.Answer(text: "Handsaloud is busy or not set up. Try again later.", failed: true)
        guard toolStatus == "Handsaloud is ready.", due.isEmpty else { return busy }
        guard throttle.allows() else { return .init(text: "Too many requests. Wait a few minutes.", failed: true) }
        waitingTicket = ticket
        onWake()
        let question = ApprovalRequest(title: "Another program wants to use your Mac", reason: "It calls itself “\(client)”. This is what it asks for.", detail: request)
        let allowed = await ask(question)
        waitingTicket = nil
        guard allowed else { throttle.declined(); return .init(text: "The person did not allow this.", failed: true) }
        guard !isBusy, configuration.servesTools else { return busy }
        activity.append(Activity(kind: .request, text: "\(client): \(request)"))
        let outcome = await withCheckedContinuation { done in
            run(request, scope: WorkScope(configuration), job: Job(source: .tool(client), ticket: ticket) { done.resume(returning: $0) }) { await $0.run(request) }
        }
        return switch outcome {
        case .finished(let text): .init(text: text.isEmpty ? "Done." : text)
        case .stopped: .init(text: "The person stopped it before it was finished.", failed: true)
        case .failed(let text): .init(text: text, failed: true)
        }
    }

    static func name(ofApp bundleID: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
    }
}

private enum ToolProtocolText { static let gone = "Handsaloud has closed." }

#if DEBUG
extension AppModel {
    /// For the self check, which runs without any permission and never clicks.
    func pretendPermissions() { granted = Set(Permission.allCases) }

    /// Fills the model with an example, for rendering images of the interface.
    func stage(_ phase: Phase, heard: String = "", reply: String = "", step: String = "", activity: [Activity] = [], approval: ApprovalRequest? = nil, isSetUp: Bool = true, subtitles: Bool = true, wakes: Bool = false, lesson: NameLesson? = nil, spent: Double = 0,
               teaching: Teaching? = nil, library: Library = Library(), settings: [String: String] = [:]) {
        self.lesson = lesson
        self.teaching = teaching
        librarian.stage(library)
        isListening = phase == .listening
        isThinking = phase == .thinking
        isActing = phase == .acting
        isSpeaking = phase == .speaking
        problem = phase == .failed ? "You are offline. Connect to the internet, then try again." : ""
        self.heard = heard
        self.reply = reply
        self.step = step
        self.activity = activity
        self.approval = approval
        self.spent = spent
        granted = isSetUp ? Set(Permission.allCases) : [.microphone]
        configuration = Configuration(values: ["OPENROUTER_API_KEY": isSetUp ? "example" : "", "HANDSALOUD_SUBTITLES": subtitles ? "true" : "false",
                                                "HANDSALOUD_WAKE": wakes ? "true" : "false", "HANDSALOUD_WAKE_NAMES": "Jarvis, Nova", "HANDSALOUD_WAKE_LEARNED": "Jarvis:"].merging(settings) { $1 })
        keyCheck = isSetUp ? .valid(KeyStatus(usage: 0, limitRemaining: 9.4, isFreeTier: false)) : .unknown
    }
}
#endif
