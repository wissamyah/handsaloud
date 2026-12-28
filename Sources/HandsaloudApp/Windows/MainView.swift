import HandsaloudCore
import HandsaloudMac
import SwiftUI

/// The full window: one dark space lit by the orb, with a sheet of glass beside it.
struct MainView: View {
    var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            StageView(model: model).frame(minWidth: 420, maxWidth: .infinity)
            sheet
                .frame(width: 412)
                .frame(maxHeight: .infinity, alignment: .top)
                .glass(24)
                .padding([.vertical, .trailing], 12)
        }
        .frame(minWidth: 880, minHeight: 600)
        .background {
            GeometryReader { space in
                Theme.abyss
                RadialGradient(colors: [model.phase.color.opacity(0.20), model.phase.color.opacity(0.05), .clear],
                               center: UnitPoint(x: (space.size.width - 424) / 2 / space.size.width, y: 0.40),
                               startRadius: 0, endRadius: space.size.width * 0.72)
            }
            .animation(.easeOut(duration: 0.6), value: model.phase)
        }
        .foregroundStyle(Theme.frost)
        .tint(Theme.arc)
        .environment(\.light, model.phase.color)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
    }

    @ViewBuilder private var sheet: some View {
        if let page = model.settingsPage { SettingsView(model: model, page: page) }
        else if model.isSetUp { ActivityView(model: model) }
        else { SetupView(model: model) }
    }
}

/// The title of the glass sheet, with its one or two buttons.
struct SheetHeader<Buttons: View>: View {
    var title: String
    var buttons: Buttons

    init(_ title: String, @ViewBuilder buttons: () -> Buttons) {
        self.title = title
        self.buttons = buttons()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(Theme.word(18)).accessibilityAddTraits(.isHeader)
            Spacer()
            buttons
        }
        .padding(.leading, 24).padding(.trailing, 18).padding(.top, 18).padding(.bottom, 14)
    }
}

extension WorkingMode {
    var title: String {
        switch self { case .act: "Do it"; case .step: "Step by step"; case .guide: "Show me" }
    }
    var explanation: String {
        switch self {
        case .act: "Does the work, and asks before risky steps."
        case .step: "Asks before every action."
        case .guide: "Never clicks. Points things out and explains."
        }
    }
}

private struct StageView: View {
    var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Button(action: model.toggleListening) {
                OrbView(model: model, radius: 0.46)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 520, maxHeight: 520)
                    .contentShape(Circle().scale(0.6))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Starts or stops listening")
            .frame(maxHeight: .infinity)

            VStack(spacing: 8) {
                Text(needsSetup ? "Almost ready" : model.title).font(Theme.word(28)).foregroundStyle(model.phase.color)
                if model.approval == nil {
                    Text(caption)
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.frost.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .frame(maxWidth: 380, minHeight: 58, alignment: .top)
                }
            }
            .padding(.bottom, model.approval == nil ? 0 : 20)
            .animation(.easeOut(duration: 0.2), value: model.phase)
            .padding(.top, -28)

            if let approval = model.approval {
                ApprovalCard(request: approval, decide: model.decide)
                    .padding(18)
                    .glass(24, tint: Theme.flare)
                    .frame(maxWidth: 460)
            } else if let teaching = model.teaching {
                TeachingCard(model: model, teaching: teaching).padding(18).glass(24).frame(maxWidth: 460)
            } else {
                VStack(spacing: 12) {
                    Composer(model: model, prompt: "Type a request")
                    Segments(title: "Mode", options: WorkingMode.allCases.map { ($0, $0.title) },
                             selection: Binding(get: { model.configuration.mode }, set: { model.save("HANDSALOUD_MODE", $0.rawValue) }))
                        .help(model.configuration.mode.explanation)
                }
                .frame(maxWidth: 460)
            }
        }
        .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 24)
    }

    private var needsSetup: Bool { !model.isSetUp && model.phase == .resting }

    private var caption: String {
        if needsSetup { return "Finish the steps on the right, then say hello." }
        return stateCaption
    }

    private var stateCaption: String {
        switch model.phase {
        case .listening where model.teaching != nil: "Show me in another app. Everything you click and type there becomes a step."
        case .listening where model.lesson != nil: "Say “\(model.lesson?.name ?? "")”, then wait for the next light."
        case .listening: model.heard.isEmpty ? "Go ahead." : model.heard
        case .failed: model.problem
        case .acting: model.step
        case .thinking where model.reply.isEmpty: model.heard
        case .asking: ""
        default:
            if !model.configuration.needsText, model.phase != .resting { "" }
            else if model.configuration.needsText, !model.reply.isEmpty { model.reply }
            else if !model.step.isEmpty { model.step }
            else { model.howToCall }
        }
    }
}

private struct ActivityView: View {
    var model: AppModel

    private static let examples = [
        "What is on my screen?", "Open Calendar and show next week", "Turn on Dark Mode",
        "Find the newest PDF in Downloads", "Show me how to share this window",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader("Activity") {
                if !model.activity.isEmpty { Button("Clear", action: model.clearActivity).buttonStyle(PillStyle(height: 30)) }
                RoundButton("Settings", symbol: "slider.horizontal.3", size: 30) { model.settingsPage = .model }
            }
            if model.activity.isEmpty { empty } else { trail }
            Spacer(minLength: 0)
            footer
        }
        .foregroundStyle(Theme.frost)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 2) {
            Note("Everything Handsaloud does appears here. Try one of these.").padding(.horizontal, 12).padding(.bottom, 10)
            ForEach(Self.examples, id: \.self) { example in
                Button { model.submit(example) } label: {
                    HStack {
                        Text(example).font(.system(size: 15))
                        Spacer()
                        Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.quiet).accessibilityHidden(true)
                    }
                    .padding(.vertical, 11)
                }
                .buttonStyle(RowStyle())
            }
        }
        .padding(.horizontal, 12)
    }

    private var trail: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.activity) { ActivityRow(item: $0).id($0.id) }
                }
                .padding(.horizontal, 24).padding(.top, 4).padding(.bottom, 20)
            }
            .scrollIndicators(.never)
            .fadingEdge()
            .onChange(of: model.activity.last) { _, last in
                if let last { withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    private var total: Double { model.spent + model.spentOnVoice }

    private var footer: some View {
        HStack {
            Button { model.settingsPage = .model } label: {
                Text(ModelPreset.all.first { $0.id == model.configuration.model }?.name ?? model.configuration.model).lineLimit(1)
            }
            .buttonStyle(PillStyle(height: 28)).help("Change the model")
            Spacer()
            Text(total < 0.005 && total > 0 ? "Less than $0.01 this session" : String(format: "$%.2f this session", total)).monospacedDigit()
        }
        .font(.system(size: 12.5)).foregroundStyle(Theme.quiet)
        .padding(.leading, 18).padding(.trailing, 24).padding(.vertical, 16)
    }
}

private struct ActivityRow: View {
    var item: Activity

    var body: some View {
        switch item.kind {
        case .request:
            Text(item.text).font(.system(size: 15, weight: .semibold)).padding(.top, 14)
                .textSelection(.enabled)
        case .reply:
            Text(item.text).font(.system(size: 14)).foregroundStyle(Theme.frost.opacity(0.88)).lineSpacing(2).textSelection(.enabled)
        case .problem:
            Label(item.text, systemImage: "exclamationmark.triangle.fill").font(.system(size: 14)).foregroundStyle(Theme.flare)
        case .step:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                mark.frame(width: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text).font(.system(size: 13)).foregroundStyle(Theme.frost.opacity(0.75))
                    if !item.detail.isEmpty { Text(item.detail).font(.system(size: 12)).foregroundStyle(Theme.quiet) }
                }
            }
        }
    }

    @ViewBuilder private var mark: some View {
        switch item.state {
        case .running: Spinner()
        case .done: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.filament).accessibilityLabel("Done")
        case .failed: Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.flare).accessibilityLabel("Not done")
        }
    }
}

/// Where you type. The round button speaks, sends or stops, whichever makes sense.
struct Composer: View {
    var model: AppModel
    var prompt: String
    var startsFocused = false
    var height: CGFloat = 54
    var onSend: () -> Void = {}
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        FieldShell(isFocused: isFocused, height: height) {
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Theme.frost.opacity(0.5)), axis: .vertical)
                .lineLimit(1...4)
                .focused($isFocused)
                .onSubmit(send)
        } trailing: {
            if !text.isEmpty {
                RoundButton("Send", symbol: "arrow.up", size: height - 12, isBright: true, action: send)
            } else if model.isBusy || model.phase == .speaking {
                RoundButton("Stop", symbol: "stop.fill", size: height - 12, isBright: true, action: model.stop)
            } else {
                RoundButton(model.isListening ? "Finish" : model.isWaiting ? "Go to sleep" : "Speak", symbol: model.isListening ? "checkmark" : model.isWaiting ? "moon.fill" : "waveform", size: height - 12, isBright: true, action: model.toggleListening)
            }
        }
        .onAppear { if startsFocused { isFocused = true } }
    }

    private func send() {
        let request = text
        text = ""
        onSend()
        model.submit(request)
    }
}
