import Foundation
import HandsaloudCore
@testable import HandsaloudMac
import Testing

@Suite struct InputTests {
    /// macOS stops the app when the keyboard layout is read away from the main thread, which is where the agent runs.
    @Test(arguments: ["cmd+t", "cmd+l", "cmd+c", "cmd+["])
    func findsKeysFromAnyThread(chord: String) async throws {
        let chord = try #require(KeyChord(chord))
        let code = await Task.detached { await InputController.keyCode(for: chord) }.value
        #expect(code < 51)
    }
}

@Suite struct HearingTests {
    private let phrase = WakePhrase("Handsaloud")

    @Test func aBlankEndingKeepsTheWords() throws {
        let call = try #require(phrase.call(in: "Handsaloud"))
        #expect(SpeechInput.words(in: "Handsaloud select all", phrase: phrase, call: call, isFinal: false) == "select all")
        #expect(SpeechInput.words(in: "", phrase: phrase, call: call, isFinal: true) == nil)
        #expect(SpeechInput.words(in: "", phrase: phrase, call: call, isFinal: false) == nil)
        #expect(SpeechInput.words(in: "Handsaloud", phrase: phrase, call: call, isFinal: true) == nil)
        // A first guess at the name is taken back.
        #expect(SpeechInput.words(in: "Handsaloud", phrase: phrase, call: call, isFinal: false) == "")
        #expect(SpeechInput.words(in: "hello", phrase: nil, call: nil, isFinal: true) == "hello")
    }

    @Test func theNameIsOptionalInAConversation() {
        func words(_ heard: String) -> String? { SpeechInput.words(in: heard, phrase: phrase, call: nil, isFinal: false) }
        #expect(words("open Safari") == "open Safari")
        #expect(words("Hey Handsaloud, open Safari") == "open Safari")
        #expect(words("I like the name Handsaloud") == "I like the name Handsaloud")
    }

    /// The recogniser starts over with a new microphone, and must not take back what was said before.
    @Test func wordsSurviveANewMicrophone() {
        #expect(SpeechInput.join("open the invoice", "from last week") == "open the invoice from last week")
        #expect(SpeechInput.join("", "open Safari") == "open Safari")
        #expect(SpeechInput.join("open Safari", "") == "open Safari")
    }

    @Test func theMicrophoneStaysTheSameDuringAConversation() {
        // Asleep, the ordinary one. While it works, speaks and waits for your answer, the one without its voice.
        #expect(MicrophoneChoice().kind == .chosen)
        #expect(MicrophoneChoice(needsClean: true, current: .chosen).kind == .clean)
        #expect(MicrophoneChoice(needsClean: true, isPressed: true, current: .clean).kind == .clean)
        // A question outside a conversation is answered into the microphone that is already open.
        #expect(MicrophoneChoice(isPressed: true, current: .clean).kind == .clean)
        // Not changed in the moment somebody presses the button to speak.
        #expect(MicrophoneChoice(needsClean: true, isPressed: true, current: .chosen).kind == .chosen)
    }

    @Test func headphonesNeedNoFilterAndKeepTheirSound() {
        #expect(MicrophoneChoice(needsClean: true, hearsSpeakers: false).kind == .chosen)
        #expect(MicrophoneChoice(needsClean: true, hearsSpeakers: false, isBluetooth: true).kind == .builtIn)
        #expect(MicrophoneChoice(isBluetooth: true, isPressed: true, current: .builtIn).kind == .chosen)
    }

    @Test func aLostMicrophoneIsBackQuickly() {
        #expect(SpeechInput.pause(beforeRecovery: 0) <= .milliseconds(200))
        #expect(SpeechInput.pause(beforeRecovery: 3) > SpeechInput.pause(beforeRecovery: 0))
        #expect(SpeechInput.pause(beforeRecovery: 1_000) == .seconds(2))
    }

    @Test func roomNoiseIsNotAVoice() {
        var detector = VoiceDetector()
        for _ in 0..<5 { _ = detector.isVoice(decibels: -140, seconds: 0.1) }
        // The very first sound has nothing to be compared with.
        _ = detector.isVoice(decibels: -61, seconds: 0.1)
        var mistakes = 0
        for index in 0..<100 where detector.isVoice(decibels: index.isMultiple(of: 2) ? -56 : -61, seconds: 0.1) { mistakes += 1 }
        #expect(mistakes == 0)
        let voice = detector.isVoice(decibels: -38, seconds: 0.1)
        #expect(voice)
    }
}

@Suite struct SoundTests {
    /// Syllables in a loud sentence must rise and fall, or the orb has nothing to move to.
    @Test func loudSpeechKeepsItsRhythm() {
        let samples = (0..<48_000).map { index -> Float in
            let time = Float(index) / 24_000
            return sin(time * 2 * .pi * 220) * (sin(time * 2 * .pi * 4) > 0 ? 0.9 : 0.12)
        }
        let levels = samples.withUnsafeBufferPointer { SoundAnalyzer().track($0, sampleRate: 24_000, isWhole: true) }.map(\.level)
        #expect(levels.count == 200)
        #expect(levels[10] > 0.8)
        #expect(levels[20] < 0.3)
    }

    @Test func followsAKnownSound() async throws {
        let meter = SoundMeter()
        meter.follow([Sound](repeating: Sound(level: 1), count: 100), after: 0)
        #expect(meter.sound.level == 1)
        meter.clear()
        #expect(meter.sound == Sound())
    }
}
