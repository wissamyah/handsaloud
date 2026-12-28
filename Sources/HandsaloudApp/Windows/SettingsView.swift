import AppKit
import HandsaloudCore
import HandsaloudMac
import SwiftUI

enum SettingsPage: String, CaseIterable {
    case model = "Model", voice = "Voice", orb = "Orb", safety = "Safety"
    case tasks = "Tasks", memory = "Memory", tools = "Tools", access = "Access"
}

/// Settings open beside the orb, so you can hear and see a change at once.
struct SettingsView: View {
    var model: AppModel
    var page: SettingsPage
    @State private var apps: [Option] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader("Settings") {
                RoundButton("Close settings", symbol: "xmark", size: 30) { model.settingsPage = nil }.keyboardShortcut(.cancelAction)
            }
            Segments(title: "Section", options: SettingsPage.allCases.map { ($0, $0.rawValue) }, selection: Binding(get: { page }, set: { model.settingsPage = $0 }), perRow: 4)
                .padding(.horizontal, 20).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    switch page {
                    case .model: modelPage
                    case .voice: voicePage
                    case .orb: orbPage
                    case .safety: safetyPage
                    case .tasks: TasksPage(model: model)
                    case .memory: MemoryPage(model: model, isOn: flag("HANDSALOUD_MEMORY", \.remembers))
                    case .tools: ToolsPage(model: model, isOn: flag("HANDSALOUD_TOOLS", \.servesTools))
                    case .access:
                        PermissionList(model: model)
                        Note("Change these at any time in System Settings, Privacy & Security.")
                    }
                }
                .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 28)
            }
            .scrollIndicators(.never)
            .fadingEdge()
            .id(page)
        }
    }

    // MARK: Pages

    @ViewBuilder private var modelPage: some View {
        KeyField(model: model)
        group("Model", note: "Any OpenRouter model that supports images and tools will work.") {
            OptionList(options: models, selection: text("HANDSALOUD_MODEL", \.model)).padding(.horizontal, -12)
        }
        CommitField(title: "Use another model", prompt: "provider/model-name", value: isPreset ? "" : model.configuration.model) {
            if !$0.isEmpty { model.save("HANDSALOUD_MODEL", $0) }
        }
        if model.configuration.model != ModelPreset.quick {
            Toggle(isOn: Binding(get: { !model.configuration.quickModel.isEmpty }, set: { model.save("HANDSALOUD_QUICK_MODEL", $0 ? ModelPreset.quick : "") })) {
                label("Quick start", "A small, fast model begins each task, and hands over to the one above when it gets hard.")
            }.toggleStyle(GlowSwitch())
        }
        group("Thinking", note: "More careful is slower and costs more.") {
            Segments(title: "Thinking", options: [("low", "Quick"), ("medium", "Balanced"), ("high", "Careful")], selection: text("HANDSALOUD_REASONING", \.reasoningEffort))
        }
        Toggle(isOn: flag("HANDSALOUD_PRIORITY", \.usesPriority)) {
            label("Priority replies", "Served first, so answers start sooner. Costs about twice as much.")
        }.toggleStyle(GlowSwitch())
        group("How it sees the screen", note: "") {
            OptionList(options: Self.looks, selection: Binding(get: { model.configuration.vision.rawValue }, set: { model.save("HANDSALOUD_VISION", $0) })).padding(.horizontal, -12)
        }
    }

    @ViewBuilder private var voicePage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: flag("HANDSALOUD_WAKE", \.wakesByVoice)) {
                label("Wake by voice", "Waits for its name. This happens on your Mac, and nothing is sent until you say it.")
            }.toggleStyle(GlowSwitch())
            if model.configuration.wakesByVoice {
                CommitField(title: "Name to call", prompt: "Handsaloud", value: model.configuration.wakeNames) { model.save("HANDSALOUD_WAKE_NAMES", $0) }
                Note("Any name you like. Two or three syllables work best. Use commas for more than one.")
                ForEach(model.configuration.wakePhrase.names, id: \.self) { NameRow(model: model, name: $0) }
                if !model.lessonProblem.isEmpty { Text(model.lessonProblem).font(.system(size: 12.5)).foregroundStyle(Theme.flare).fixedSize(horizontal: false, vertical: true) }
                if !model.wakeProblem.isEmpty { Text(model.wakeProblem).font(.system(size: 12.5)).foregroundStyle(Theme.flare).fixedSize(horizontal: false, vertical: true) }
            }
        }
        Toggle(isOn: flag("HANDSALOUD_CONVERSATION", \.keepsTalking)) {
            label("Keep the conversation going", "Listens again after every reply, until you say “go to sleep”.")
        }.toggleStyle(GlowSwitch())
        Toggle(isOn: flag("HANDSALOUD_INTERRUPT", \.canBeInterrupted)) {
            label("Interrupt it by talking", interruptNote)
        }.toggleStyle(GlowSwitch())
        Hairline()
        group("Replies", note: replyNote) {
            Segments(title: "Replies", options: [(.cloud, "Natural"), (.system, "Mac voice"), (.off, "Silent")], selection: setting("HANDSALOUD_VOICE", \.voice))
        }
        if model.configuration.voice != .off {
            Toggle(isOn: flag("HANDSALOUD_SUBTITLES", \.showsSubtitles)) {
                label("Subtitles", "Shows the words beside the orb. Questions and problems always appear.")
            }.toggleStyle(GlowSwitch())
        }
        switch model.configuration.voice {
        case .system:
            Chooser(title: "Voice", options: [Option(id: "", name: "Best available")] + SpeechOutput.voices.map { Option(id: $0.id, name: $0.name) }, selection: text("HANDSALOUD_VOICE_NAME", \.voiceName))
        case .cloud:
            OptionList(options: speechModels, selection: text("HANDSALOUD_TTS_MODEL", \.speechModel)).padding(.horizontal, -12)
            if let preset = model.configuration.speechPreset {
                Chooser(title: "Voice", options: preset.voices.map { Option(id: $0, name: Self.voiceName($0)) }, selection: text("HANDSALOUD_TTS_VOICE", \.chosenVoice))
            } else {
                CommitField(title: "Voice", prompt: "The model’s default", value: model.configuration.speechVoice) { model.save("HANDSALOUD_TTS_VOICE", $0) }
            }
        case .off: EmptyView()
        }
        if model.configuration.voice != .off {
            Button { model.previewVoice() } label: { Label("Play a sample", systemImage: "waveform") }.buttonStyle(PillStyle(height: 36))
            if !model.voiceProblem.isEmpty { Text(model.voiceProblem).font(.system(size: 12.5)).foregroundStyle(Theme.flare).fixedSize(horizontal: false, vertical: true) }
        }
        Hairline()
        VStack(alignment: .leading, spacing: 10) {
            Chooser(title: "Language you speak", options: [Option(id: "", name: "Same as this Mac")] + SpeechInput.languages.map { Option(id: $0.id, name: $0.name) }, selection: text("HANDSALOUD_LOCALE", \.locale))
            Note(SpeechInput.isPrivate(locale: model.configuration.locale)
                ? "Your voice is recognised on this Mac and is not sent anywhere."
                : "This language is recognised by Apple’s servers, so your voice leaves this Mac.")
        }
    }

    @ViewBuilder private var orbPage: some View {
        group("Where it sleeps", note: Notch.current == nil
            ? "No connected screen has a notch, so the orb floats."
            : "Floating, it comes to the middle of the screen when you call it. In the notch, it stays there while you talk, and comes out only for subtitles, typing, questions and problems.") {
            PlacePicker(selection: setting("HANDSALOUD_SLEEP_PLACE", \.sleepPlace))
        }
    }

    @ViewBuilder private var safetyPage: some View {
        group("Mode", note: "") {
            OptionList(options: WorkingMode.allCases.map { Option(id: $0.rawValue, name: $0.title, note: $0.explanation) },
                       selection: Binding(get: { model.configuration.mode.rawValue }, set: { model.save("HANDSALOUD_MODE", $0) })).padding(.horizontal, -12)
        }
        Hairline()
        Toggle(isOn: Binding(get: { model.configuration.workPlace == .background }, set: { model.save("HANDSALOUD_WORK_PLACE", $0 ? "background" : "front") })) {
            label("Work in the background", "Stays inside one app and leaves the mouse and the front app to you. Not every app allows it, and it asks before coming forward. You can also say “in the background”.")
        }.toggleStyle(GlowSwitch())
        VStack(alignment: .leading, spacing: 10) {
            Chooser(title: "Private mode", options: [Option(id: "", name: "Off")] + privateChoices, selection: text("HANDSALOUD_PRIVATE_APP", \.privateApp))
            Note("Choose one app, and the AI sees and uses nothing else. Switching clears what was said before.")
        }
        .task { apps = await AppFinder.shared.installed().map { Option(id: $0.id, name: $0.name) } }
        Hairline()
        StopPicker(title: "Spending limit", note: "For one task", stops: [0.10, 0.25, 0.50, 1, 2, 5], value: model.configuration.maxCostPerTask,
                   format: { $0 == 0 ? "None" : String(format: "$%.2f", $0) }) { model.save("HANDSALOUD_MAX_COST_PER_TASK", String(format: "%g", $0)) }
        StopPicker(title: "Step limit", note: "For one task", stops: [10, 20, 40, 60, 100, 200], value: Double(model.configuration.maxSteps),
                   format: { String(Int($0)) }) { model.save("HANDSALOUD_MAX_STEPS", String(Int($0))) }
        Hairline()
        Toggle(isOn: flag("HANDSALOUD_DENY_DATA_COLLECTION", \.denyDataCollection)) { label("No training on my data", "Skips providers that collect prompts.") }.toggleStyle(GlowSwitch())
        Toggle(isOn: flag("HANDSALOUD_ZDR", \.zeroDataRetention)) { label("Keep nothing", "Only providers that store no requests. Some models become unavailable.") }.toggleStyle(GlowSwitch())
        Hairline()
        HStack {
            label("Settings file", "Everything here is saved in one .env file.")
            Spacer()
            Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([model.loader.file ?? model.loader.supportDirectory]) }
                .buttonStyle(PillStyle()).accessibilityLabel("Show the settings file in Finder")
        }
    }

    // MARK: Pieces

    private func group(_ title: String, note: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            FieldTitle(title)
            content()
            if !note.isEmpty { Note(note) }
        }
    }

    private func label(_ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { FieldTitle(title); Note(note) }
    }

    private var isPreset: Bool { ModelPreset.all.contains { $0.id == model.configuration.model } }
    private var models: [Option] {
        ModelPreset.all.map { Option(id: $0.id, name: $0.name, note: $0.note) } + (isPreset ? [] : [Option(id: model.configuration.model, name: model.configuration.model, note: "Your own choice.")])
    }
    private var speechModels: [Option] {
        let isPreset = model.configuration.speechPreset != nil, id = model.configuration.speechModel
        return SpeechPreset.all.map { Option(id: $0.id, name: $0.name, note: $0.note) } + (isPreset ? [] : [Option(id: id, name: id, note: "From your .env file.")])
    }
    /// "af_heart" becomes "Heart".
    private static func voiceName(_ id: String) -> String { (id.split(separator: "_").last.map(String.init) ?? id).capitalized }
    private static let looks = [
        Option(id: VisionPolicy.auto.rawValue, name: "When useful", note: "One picture at the start, then only when button names are not enough."),
        Option(id: VisionPolicy.always.rawValue, name: "Every step", note: "Most accurate in unusual apps. Costs more."),
        Option(id: VisionPolicy.demand.rawValue, name: "Rarely", note: "Only when the model asks to look. Costs least."),
        Option(id: VisionPolicy.live.rawValue, name: "Live", note: "Watches without a break while it works, and sends the moments that changed. Costs most."),
    ]
    private var privateChoices: [Option] {
        let id = model.configuration.privateApp
        guard !id.isEmpty, !apps.contains(where: { $0.id == id }) else { return apps }
        return [Option(id: id, name: model.privateAppName ?? id)] + apps
    }
    private var interruptNote: String {
        SpeechInput.isPrivate(locale: model.configuration.locale)
            ? "Listens while it speaks, on this Mac only. Say “stop”, or just say what you want instead."
            : "Not available in this language, because it is recognised by Apple’s servers."
    }
    private var replyNote: String {
        switch model.configuration.voice {
        case .system: "Free and offline. Better ones can be downloaded in System Settings, Accessibility, Spoken Content."
        case .cloud: "Replies are sent through OpenRouter to be spoken, and billed to your key."
        case .off: "Replies appear beside the orb."
        }
    }

    private func setting<Value: RawRepresentable>(_ key: String, _ path: KeyPath<HandsaloudCore.Configuration, Value>) -> Binding<Value> where Value.RawValue == String {
        Binding(get: { model.configuration[keyPath: path] }, set: { model.save(key, $0.rawValue) })
    }
    private func text(_ key: String, _ path: KeyPath<HandsaloudCore.Configuration, String>) -> Binding<String> {
        Binding(get: { model.configuration[keyPath: path] }, set: { model.save(key, $0) })
    }
    private func flag(_ key: String, _ path: KeyPath<HandsaloudCore.Configuration, Bool>) -> Binding<Bool> {
        Binding(get: { model.configuration[keyPath: path] }, set: { model.save(key, $0 ? "true" : "false") })
    }
}

/// One name, with a short lesson that teaches Handsaloud how you say it.
private struct NameRow: View {
    var model: AppModel
    var name: String
    @Environment(\.light) private var light

    private var lesson: NameLesson? { model.lesson?.name == name ? model.lesson : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) { FieldTitle(lesson == nil ? name : "Say “\(name)”"); Note(note) }
                if lesson != nil {
                    Button("Cancel") { model.stopTeaching() }.buttonStyle(PillStyle())
                } else {
                    Button(model.isTaught(name) ? "Teach again" : "Teach it") { model.teach(name) }
                        .buttonStyle(PillStyle(isBright: !model.isTaught(name) && model.lesson == nil))
                        .accessibilityLabel("Teach Handsaloud how you say \(name)")
                }
            }
            if let lesson {
                HStack(spacing: 8) {
                    ForEach(0..<NameLesson.callsNeeded, id: \.self) { index in
                        Capsule(style: .circular)
                            .fill(index < lesson.calls ? light : .white.opacity(0.12))
                            .frame(height: 6)
                            .shadow(color: light.opacity(index < lesson.calls ? 0.8 : 0), radius: 6)
                    }
                }
                .animation(.easeOut(duration: 0.25), value: lesson.calls)
                .accessibilityElement()
                .accessibilityLabel("Heard \(min(lesson.calls, NameLesson.callsNeeded)) of \(NameLesson.callsNeeded) times")
            }
        }
        .padding(14)
        .background(.white.opacity(lesson == nil ? 0.04 : 0.08), in: RoundedRectangle(cornerRadius: 18, style: .circular))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .circular).strokeBorder(lesson == nil ? .white.opacity(0.08) : light.opacity(0.6)) }
    }

    private var note: String {
        guard let lesson else { return model.isTaught(name) ? "Learned from how you say it." : "Say it a few times so it knows how you say it." }
        return switch lesson.lastAnswer {
        case nil: "Say it the way you normally would, then pause."
        case .understood: "Got it. Say it again."
        case .unsure(let words): "That sounded like “\(words)”. Say it once more."
        case .tooCommon(let words): "That sounded like “\(words)”. Say it a little more clearly."
        case .somethingElse: "Say only the name."
        }
    }
}

/// Two small screens that show where the orb will rest.
private struct PlacePicker: View {
    @Binding var selection: SleepPlace
    @Environment(\.light) private var light

    var body: some View {
        HStack(spacing: 14) {
            choice(.floating, "Floating", "Drag it anywhere")
            choice(.notch, "In the notch", "Beside the camera")
        }
    }

    private func choice(_ place: SleepPlace, _ name: String, _ note: String) -> some View {
        let isSelected = selection == place
        return Button { selection = place } label: {
            VStack(alignment: .leading, spacing: 9) {
                screen(place)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isSelected ? light : .white.opacity(0.14), lineWidth: isSelected ? 1.5 : 1))
                    .shadow(color: isSelected ? light.opacity(0.35) : .clear, radius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 14, weight: isSelected ? .semibold : .medium)).foregroundStyle(Theme.frost)
                    Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.quiet)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func screen(_ place: SleepPlace) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(hex: 0x2B3F86), Color(hex: 0x6B4E9E), Color(hex: 0xC9768A)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Rectangle().fill(.black.opacity(0.28)).frame(height: 15)
            UnevenRoundedRectangle(bottomLeadingRadius: 5, bottomTrailingRadius: 5).fill(.black)
                .frame(width: place == .notch ? 70 : 46, height: 15).offset(x: place == .notch ? -12 : 0)
            bead.offset(x: place == .notch ? -34 : 0, y: place == .notch ? 2.5 : 24)
        }
        .frame(maxWidth: .infinity).frame(height: 98)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var bead: some View {
        Circle().fill(RadialGradient(colors: [.white, Theme.arc, Theme.tide], center: .center, startRadius: 0, endRadius: 6))
            .frame(width: 10, height: 10).shadow(color: Theme.arc, radius: 4)
    }
}
