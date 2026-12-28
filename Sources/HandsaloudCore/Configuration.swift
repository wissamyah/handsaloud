import Foundation

public enum WorkingMode: String, CaseIterable, Codable, Sendable {
    /// Acts, and asks before risky steps.
    case act
    /// Asks before every action.
    case step
    /// Never clicks or types. Points and explains.
    case guide
}

public enum VisionPolicy: String, CaseIterable, Codable, Sendable {
    /// A screenshot first, then only when the accessibility tree is not enough.
    case auto
    case always
    /// Only when the model asks to look.
    case demand
    /// Watches without a break on this Mac, and sends the moments that changed.
    case live
}

public enum VoiceOutput: String, CaseIterable, Codable, Sendable {
    /// Natural voices through OpenRouter. Billed to your key.
    case cloud
    /// macOS voices. Free and offline.
    case system
    case off
}

/// Where the orb goes when nobody needs it.
public enum SleepPlace: String, CaseIterable, Codable, Sendable {
    /// Small, at the top of the screen or wherever it was dragged.
    case floating
    /// Beside the camera of a MacBook. Without a notch it floats.
    case notch
}

public struct ModelPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let note: String
    /// The least thinking it accepts, for when it is the quick model.
    public var leastEffort = "none"

    /// Fast and cheap, for the first steps of a task.
    public static let quick = "anthropic/claude-haiku-5.5"

    public static let all: [ModelPreset] = [
        .init(id: "openai/gpt-6.1-terra", name: "GPT-6.1 Terra", note: "Balanced. The default."),
        .init(id: "anthropic/claude-haiku-5.5", name: "Claude Haiku 5.5", note: "Lowest cost, for simple tasks."),
        .init(id: "anthropic/claude-sonnet-5.6", name: "Claude Sonnet 5.6", note: "More careful on long tasks."),
        .init(id: "anthropic/claude-opus-5.6", name: "Claude Opus 5.6", note: "For the hardest tasks. Costs more."),
        .init(id: "google/gemini-3.8-flash", name: "Gemini 3.8 Flash", note: "Quick, with strong vision.", leastEffort: "low"),
    ]
}

/// A natural voice. All of these are listed by OpenRouter with zero data retention.
public struct SpeechPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let note: String
    /// The first is the default.
    public let voices: [String]
    /// US dollars for each character, for the running total.
    public let price: Double

    public static let all: [SpeechPreset] = [
        .init(id: "elevenlabs/eleven-v4-turbo", name: "ElevenLabs", note: "Most expressive. 4¢ per 1,000 characters.",
              voices: ["sarah", "george", "adam", "alice", "bella", "bill", "brian", "callum", "charlie", "chris", "daniel", "eric", "harry", "jessica", "laura", "liam", "lily", "matilda", "river", "roger", "will"],
              price: 0.00004),
        .init(id: "inworld/inworld-tts-2-flash", name: "Inworld", note: "Natural. 1.5¢ per 1,000 characters.",
              voices: ["Ashley", "Alex", "Craig", "Deborah", "Dennis", "Edward", "Mark", "Olivia", "Ronald", "Sarah", "Theodore", "Timothy", "Wendy"], price: 0.000015),
        .init(id: "hexgrad/kokoro-82m", name: "Kokoro", note: "Simple. 0.1¢ per 1,000 characters.",
              voices: ["af_heart", "af_bella", "af_nicole", "af_sarah", "am_adam", "am_michael", "am_puck", "bf_emma", "bf_isabella", "bm_george", "bm_fable", "ff_siwis", "ef_dora", "if_sara", "pf_dora", "jf_alpha", "zf_xiaoxiao", "hf_alpha"],
              price: 0.00000099),
    ]
}

/// Everything read from the environment and `.env`.
public struct Configuration: Equatable, Sendable {
    public var apiKey = ""
    public var baseURL = URL(string: "https://openrouter.ai/api/v1")!
    public var model = "openai/gpt-6.1-terra"
    public var fallbackModels: [String] = []
    /// Starts every task, and hands over to `model` when it gets hard. Empty means `model` does everything.
    public var quickModel = ""
    /// Unknown models may refuse to work without thinking.
    var quickEffort: String { ModelPreset.all.first { $0.id == quickModel }?.leastEffort ?? "low" }
    public var reasoningEffort = "low"
    /// Served first by providers that offer it, for about twice the price.
    public var usesPriority = false
    public var mode = WorkingMode.act
    public var vision = VisionPolicy.auto
    public var voice = VoiceOutput.cloud
    public var voiceName = ""
    public var speechModel = SpeechPreset.all[0].id
    /// Empty means the default voice of the model.
    public var speechVoice = ""
    /// Waits for its name through the microphone.
    public var wakesByVoice = false
    /// One or more names, separated by commas.
    public var wakeNames = "Handsaloud"
    /// Other ways those names were heard while teaching them.
    public var wakeLearned: [String: [String]] = [:]
    public var wakePhrase: WakePhrase { WakePhrase(wakeNames, learned: wakeLearned) }
    /// Stays awake after a reply and listens for more, until told to sleep.
    public var keepsTalking = true
    /// Hears you while it speaks, so you can interrupt it.
    public var canBeInterrupted = true
    public var sleepPlace = SleepPlace.floating
    public var workPlace = WorkPlace.front
    /// The bundle identifier of the only app that may be seen and used. Empty means private mode is off.
    public var privateApp = ""
    /// Remembers what you tell it about yourself.
    public var remembers = true
    /// Lets other AI tools on this Mac ask for things. Every request is shown first.
    public var servesTools = false
    /// Shows what Handsaloud says beside the orb.
    public var showsSubtitles = true
    public var locale = ""
    public var maxSteps = 40
    /// Stops a task once it has cost this much, in US dollars.
    public var maxCostPerTask = 0.50
    /// Ask OpenRouter to use only providers that do not collect prompts.
    public var denyDataCollection = true
    public var zeroDataRetention = false

    public init() {}

    public var hasKey: Bool { !apiKey.isEmpty }

    public var speechPreset: SpeechPreset? { SpeechPreset.all.first { $0.id == speechModel } }

    /// The voice to ask for. A voice left over from another model is ignored.
    public var chosenVoice: String {
        guard let speechPreset else { return speechVoice }
        return speechPreset.voices.contains(speechVoice) ? speechVoice : speechPreset.voices[0]
    }

    /// Without speech, the words have to be on screen.
    public var needsText: Bool { showsSubtitles || voice == .off }

    /// Local servers do not need a key.
    public var isReady: Bool { hasKey || Self.isLoopback(baseURL) }

    public init(values: [String: String]) {
        self.init()
        func text(_ name: String) -> String? {
            values[name].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func flag(_ name: String, _ fallback: Bool) -> Bool {
            guard let value = text(name)?.lowercased() else { return fallback }
            return ["1", "true", "yes", "on"].contains(value)
        }
        apiKey = text("OPENROUTER_API_KEY") ?? ""
        // The key travels to this address, so plain http is accepted for this Mac only.
        if let raw = text("HANDSALOUD_BASE_URL"), let url = URL(string: raw),
           url.scheme == "https" || (url.scheme == "http" && Self.isLoopback(url)) {
            baseURL = url
        }
        model = text("HANDSALOUD_MODEL") ?? model
        fallbackModels = (text("HANDSALOUD_FALLBACK_MODELS") ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        quickModel = text("HANDSALOUD_QUICK_MODEL") ?? quickModel
        reasoningEffort = text("HANDSALOUD_REASONING") ?? reasoningEffort
        usesPriority = flag("HANDSALOUD_PRIORITY", usesPriority)
        mode = text("HANDSALOUD_MODE").flatMap(WorkingMode.init) ?? mode
        vision = text("HANDSALOUD_VISION").flatMap(VisionPolicy.init) ?? vision
        voice = text("HANDSALOUD_VOICE").flatMap(VoiceOutput.init) ?? voice
        voiceName = text("HANDSALOUD_VOICE_NAME") ?? ""
        speechModel = text("HANDSALOUD_TTS_MODEL") ?? speechModel
        speechVoice = text("HANDSALOUD_TTS_VOICE") ?? ""
        wakesByVoice = flag("HANDSALOUD_WAKE", wakesByVoice)
        wakeNames = text("HANDSALOUD_WAKE_NAMES") ?? wakeNames
        wakeLearned = WakePhrase.parseLearned(text("HANDSALOUD_WAKE_LEARNED") ?? "")
        keepsTalking = flag("HANDSALOUD_CONVERSATION", keepsTalking)
        canBeInterrupted = flag("HANDSALOUD_INTERRUPT", canBeInterrupted)
        workPlace = text("HANDSALOUD_WORK_PLACE").flatMap(WorkPlace.init) ?? workPlace
        privateApp = text("HANDSALOUD_PRIVATE_APP") ?? ""
        remembers = flag("HANDSALOUD_MEMORY", remembers)
        servesTools = flag("HANDSALOUD_TOOLS", servesTools)
        sleepPlace = text("HANDSALOUD_SLEEP_PLACE").flatMap(SleepPlace.init) ?? sleepPlace
        showsSubtitles = flag("HANDSALOUD_SUBTITLES", showsSubtitles)
        locale = text("HANDSALOUD_LOCALE") ?? ""
        maxSteps = min(max(text("HANDSALOUD_MAX_STEPS").flatMap(Int.init) ?? maxSteps, 1), 200)
        maxCostPerTask = max(text("HANDSALOUD_MAX_COST_PER_TASK").flatMap(Double.init) ?? maxCostPerTask, 0)
        denyDataCollection = flag("HANDSALOUD_DENY_DATA_COLLECTION", denyDataCollection)
        zeroDataRetention = flag("HANDSALOUD_ZDR", zeroDataRetention)
    }

    static func isLoopback(_ url: URL) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host()?.lowercased() ?? "")
    }
}

/// Finds the `.env` file and merges it with the process environment.
public struct ConfigurationLoader: Sendable {
    public var environment: [String: String]
    public var bundleURL: URL
    public var supportDirectory: URL

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleURL: URL = Bundle.main.bundleURL,
        supportDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Handsaloud")
    ) {
        self.environment = environment
        self.bundleURL = bundleURL
        self.supportDirectory = supportDirectory
    }

    /// Where a new `.env` goes when none exists.
    public var defaultFile: URL { supportDirectory.appending(path: ".env") }

    /// Where memory, taught tasks and schedules are kept. A separate settings file gets a separate folder.
    public var libraryFolder: URL {
        guard let path = environment["HANDSALOUD_ENV_FILE"], !path.isEmpty else { return supportDirectory }
        let file = URL(filePath: (path as NSString).expandingTildeInPath)
        return file.deletingLastPathComponent().appending(path: file.lastPathComponent + ".library")
    }

    /// Where other AI tools on this Mac reach the app.
    public var toolSocket: URL { libraryFolder.appending(path: "tools.sock") }

    /// Search order: explicit path, the checkout this build came from, then Application Support.
    public var file: URL? {
        let manager = FileManager.default
        if let path = environment["HANDSALOUD_ENV_FILE"], !path.isEmpty {
            return URL(filePath: (path as NSString).expandingTildeInPath)
        }
        // Only a folder that is this project counts, so an unrelated .env is never picked up.
        var directory = bundleURL.deletingLastPathComponent()
        for _ in 0..<6 {
            let candidate = directory.appending(path: ".env")
            if manager.fileExists(atPath: candidate.path),
               manager.fileExists(atPath: directory.appending(path: "Sources/HandsaloudCore").path) {
                return candidate
            }
            directory.deleteLastPathComponent()
        }
        return manager.fileExists(atPath: defaultFile.path) ? defaultFile : nil
    }

    /// False when there is a settings file that cannot be read. Then what is in use must stay in use.
    public var isReadable: Bool { file.map { !FileManager.default.fileExists(atPath: $0.path) || (try? EnvFile(contentsOf: $0)) != nil } ?? true }

    public func load() -> Configuration {
        var values = file.flatMap { try? EnvFile(contentsOf: $0) }?.values ?? [:]
        // Real environment variables win over the file.
        for (key, value) in environment where key.hasPrefix("HANDSALOUD_") || key == "OPENROUTER_API_KEY" {
            values[key] = value
        }
        return Configuration(values: values)
    }

    public func save(_ key: String, value: String) throws {
        try EnvFile.write(key, value: value, to: file ?? defaultFile)
    }
}
