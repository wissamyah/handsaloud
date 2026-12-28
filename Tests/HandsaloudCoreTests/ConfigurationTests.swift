import Foundation
import Testing
@testable import HandsaloudCore

@Suite struct ConfigurationTests {
    @Test func readsEnvSyntax() {
        let env = EnvFile(parsing: """
        # comment
        OPENROUTER_API_KEY=sk-or-abc # trailing note
        export HANDSALOUD_MODEL="openai/gpt-6.1-terra"
        SINGLE='has # hash'
        EMPTY=
        EMPTY_WITH_NOTE=   # nothing here
        bad key=1
        URL=https://example.com/#part
        """)
        #expect(env.values["OPENROUTER_API_KEY"] == "sk-or-abc")
        #expect(env.values["HANDSALOUD_MODEL"] == "openai/gpt-6.1-terra")
        #expect(env.values["SINGLE"] == "has # hash")
        #expect(env.values["EMPTY"] == "")
        #expect(env.values["EMPTY_WITH_NOTE"] == "")
        #expect(env.values["bad key"] == nil)
        #expect(env.values["URL"] == "https://example.com/#part")
    }

    @Test func savingKeepsCommentsAndTightensPermissions() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = folder.appending(path: ".env")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "# mine\nOPENROUTER_API_KEY=\nOTHER=1\n".write(to: file, atomically: true, encoding: .utf8)
        try EnvFile.write("OPENROUTER_API_KEY", value: "k\ney", to: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "# mine\nOPENROUTER_API_KEY=key\nOTHER=1\n")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        try EnvFile.write("NEW", value: "a b", to: file)
        #expect(try EnvFile(contentsOf: file).values["NEW"] == "a b")
    }

    @Test func oneSettingNeverCostsYouTheOthers() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = folder.appending(path: ".env"), link = folder.appending(path: "link")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // "café" as an older editor saves it.
        try (Data("# caf".utf8) + Data([0xE9]) + Data("\nOPENROUTER_API_KEY=key\n".utf8)).write(to: file)
        #expect(try EnvFile(contentsOf: file).values["OPENROUTER_API_KEY"] == "key")
        try EnvFile.write("HANDSALOUD_SUBTITLES", value: "false", to: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "# café\nOPENROUTER_API_KEY=key\nHANDSALOUD_SUBTITLES=false\n")
        // A link stays a link.
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try EnvFile.write("NEW", value: "1", to: link)
        #expect(try EnvFile(contentsOf: file).values["NEW"] == "1")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == file.path)
        // A file that cannot be read is left alone.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        #expect(throws: (any Error).self) { try EnvFile.write("NEW", value: "2", to: file) }
        let loader = ConfigurationLoader(environment: ["HANDSALOUD_ENV_FILE": file.path], bundleURL: folder, supportDirectory: folder)
        #expect(!loader.isReadable)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(loader.isReadable)
        #expect(try EnvFile(contentsOf: file).values["OPENROUTER_API_KEY"] == "key")
    }

    @Test func keyIsNeverSentOverPlainHTTPToAnotherMachine() {
        #expect(Configuration(values: ["HANDSALOUD_BASE_URL": "http://evil.example/v1"]).baseURL.host() == "openrouter.ai")
        #expect(Configuration(values: ["HANDSALOUD_BASE_URL": "http://localhost:11434/v1"]).baseURL.port == 11434)
        #expect(Configuration(values: ["HANDSALOUD_BASE_URL": "http://localhost:1/v1"]).isReady)
        #expect(!Configuration(values: [:]).isReady)
    }

    @Test func limitsAreClamped() {
        let config = Configuration(values: ["HANDSALOUD_MAX_STEPS": "9999", "HANDSALOUD_MAX_COST_PER_TASK": "-4", "HANDSALOUD_MODE": "nonsense"])
        #expect(config.maxSteps == 200)
        #expect(config.maxCostPerTask == 0)
        #expect(config.mode == .act)
    }

    @Test func loaderIgnoresUnrelatedEnvFilesAndPrefersTheEnvironment() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let build = root.appending(path: "project/build")
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        try "HANDSALOUD_MODEL=a/file\nOPENROUTER_API_KEY=file\n".write(to: root.appending(path: "project/.env"), atomically: true, encoding: .utf8)
        var loader = ConfigurationLoader(environment: [:], bundleURL: build.appending(path: "Handsaloud.app"), supportDirectory: root.appending(path: "support"))
        #expect(loader.file == nil)
        try FileManager.default.createDirectory(at: root.appending(path: "project/Sources/HandsaloudCore"), withIntermediateDirectories: true)
        #expect(loader.load().model == "a/file")
        loader.environment = ["HANDSALOUD_MODEL": "b/env"]
        #expect(loader.load().model == "b/env")
        #expect(loader.load().apiKey == "file")
    }

    @Test func voicesFollowTheirModel() {
        #expect(Configuration(values: [:]).chosenVoice == "sarah")
        #expect(Configuration(values: ["HANDSALOUD_TTS_VOICE": "george"]).chosenVoice == "george")
        // A voice from another model would be refused by the server.
        #expect(Configuration(values: ["HANDSALOUD_TTS_MODEL": "hexgrad/kokoro-82m", "HANDSALOUD_TTS_VOICE": "george"]).chosenVoice == "af_heart")
        #expect(Configuration(values: ["HANDSALOUD_TTS_MODEL": "other/voice", "HANDSALOUD_TTS_VOICE": "x"]).chosenVoice == "x")
    }

    @Test func wordsStayOnScreenWithoutSpeech() {
        #expect(!Configuration(values: ["HANDSALOUD_SUBTITLES": "false"]).needsText)
        #expect(Configuration(values: ["HANDSALOUD_SUBTITLES": "false", "HANDSALOUD_VOICE": "off"]).needsText)
    }
}

@Suite struct PriorityTests {
    @Test func isOffUntilSwitchedOnAndCanBeSwitchedBack() throws {
        #expect(!Configuration().usesPriority)
        #expect(!Configuration(values: [:]).usesPriority)
        let file = FileManager.default.temporaryDirectory.appending(path: "handsaloud-\(UUID().uuidString).env")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("HANDSALOUD_REASONING=low\n".utf8).write(to: file)
        let loader = ConfigurationLoader(environment: ["HANDSALOUD_ENV_FILE": file.path])
        #expect(!loader.load().usesPriority)
        try loader.save("HANDSALOUD_PRIORITY", value: "true")
        #expect(loader.load().usesPriority)
        try loader.save("HANDSALOUD_PRIORITY", value: "false")
        #expect(!loader.load().usesPriority)
        #expect(loader.load().reasoningEffort == "low")
    }
}

@Test func floatsUnlessTheNotchIsChosen() {
    #expect(Configuration(values: [:]).sleepPlace == .floating)
    #expect(Configuration(values: ["HANDSALOUD_SLEEP_PLACE": "notch"]).sleepPlace == .notch)
    #expect(Configuration(values: ["HANDSALOUD_SLEEP_PLACE": "roof"]).sleepPlace == .floating)
}
