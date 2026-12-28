import HandsaloudCore
import SwiftUI

/// The orb with its words and controls.
struct HUDView: View {
    var model: AppModel
    var layout: PanelLayout
    var openWindow: () -> Void
    var onDrag: (Bool) -> Void

    var body: some View {
        // The orb is always the same view, on either side of its words. Another one would lose a drag that is under way.
        ZStack(alignment: layout.isFlipped ? .bottom : .top) {
            orb
            words.padding(layout.isFlipped ? .bottom : .top, PanelLayout.orb - 34)
        }
        .frame(width: PanelLayout.size.width, height: PanelLayout.size.height, alignment: layout.isFlipped ? .bottom : .top)
        .environment(\.light, model.phase.color)
        .environment(\.colorScheme, .dark)
        .animation(.spring(duration: 0.32, bounce: 0.12), value: model.phase)
        .animation(.spring(duration: 0.40, bounce: 0.14), value: isOpen)
    }

    private var orb: some View {
        OrbView(model: model, aim: layout.aim, radius: radius, isAsleep: layout.isIdle(model), isContained: layout.isTucked)
            .opacity(layout.isAsleep && !layout.isHovering && !layout.isInNotch ? 0.72 : 1)
            .frame(width: PanelLayout.orb, height: PanelLayout.orb)
            .contentShape(Circle().inset(by: 60))
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global).onChanged { _ in onDrag(true) }.onEnded { _ in onDrag(false) })
            .onTapGesture { model.toggleListening() }
            .accessibilityAddTraits(.isButton)
            .help(layout.isIdle(model) ? "Click to wake Handsaloud" : "")
            .accessibilityHint(layout.isIdle(model) ? "Wakes Handsaloud and starts listening" : "Starts or stops listening")
            .accessibilityAction { model.toggleListening() }
    }

    private var radius: Float {
        guard layout.isAsleep else { return 0.40 }
        // The notch is only as tall as the menu bar.
        if layout.isInNotch { return layout.isHovering ? 0.080 : 0.070 }
        return layout.isHovering ? 0.15 : 0.115
    }

    private var isOpen: Bool { layout.showsCard(model) }

    @ViewBuilder private var words: some View {
        if isOpen {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(model.title).font(Theme.word(15)).foregroundStyle(model.phase.color)
                        .contentTransition(.opacity)
                    Spacer()
                    controls
                }
                if let approval = model.approval { ApprovalCard(request: approval, decide: model.decide) }
                else if let teaching = model.teaching { TeachingCard(model: model, teaching: teaching) }
                else if model.configuration.needsText || model.phase == .failed { message }
                if model.isTyping {
                    Composer(model: model, prompt: "What should I do?", startsFocused: true, height: 44) { model.isTyping = false }
                        .onExitCommand { model.isTyping = false }
                }
            }
            .padding(16)
            .frame(width: 340, alignment: .leading)
            .glass(24, tint: model.phase.color)
            .background(Theme.abyss.opacity(0.90), in: .rect(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: layout.isFlipped ? .bottom : .top)))
        }
    }

    @ViewBuilder private var message: some View {
        let text = currentText
        if !text.isEmpty {
            ScrollView {
                Text(text)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.frost)
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 104)
            .fixedSize(horizontal: false, vertical: true)
            .defaultScrollAnchor(.bottom)
        }
    }

    private var currentText: String {
        switch model.phase {
        case .listening: model.heard.isEmpty ? "Go ahead." : model.heard
        case .failed: model.problem
        case .acting where !model.step.isEmpty: model.step
        case .thinking where model.reply.isEmpty: model.heard
        default:
            if !model.reply.isEmpty { model.reply }
            else if !model.step.isEmpty { model.step }
            else { model.howToCall }
        }
    }

    private var controls: some View {
        HStack(spacing: 5) {
            if model.isBusy || model.phase == .speaking {
                RoundButton("Stop", symbol: "stop.fill", size: 26) { model.stop() }
            } else if model.isConversing {
                RoundButton("Go to sleep", symbol: "moon.fill", size: 26) { model.goToSleep() }
            }
            RoundButton(model.isTyping ? "Hide the text field" : "Type instead", symbol: "keyboard", size: 26) { model.isTyping.toggle() }
            if model.configuration.voice != .off {
                RoundButton(model.configuration.showsSubtitles ? "Hide subtitles" : "Show subtitles", symbol: model.configuration.showsSubtitles ? "captions.bubble.fill" : "captions.bubble", size: 26) {
                    model.save("HANDSALOUD_SUBTITLES", model.configuration.showsSubtitles ? "false" : "true")
                }
            }
            RoundButton("Open Handsaloud", symbol: "macwindow", size: 26) { openWindow() }
        }
        .padding(.vertical, -4)
    }
}

/// Shows exactly what is about to happen, and waits.
struct ApprovalCard: View {
    var request: ApprovalRequest
    var decide: (Bool) -> Void
    @State private var height = 0.0
    private static let tallest = 96.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(request.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.frost)
                .lineLimit(3)
            Text(request.reason).font(.system(size: 13)).foregroundStyle(Theme.frost.opacity(0.78))
            if !request.detail.isEmpty {
                ScrollView {
                    Text(request.detail).font(.system(size: 13)).foregroundStyle(Theme.frost)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background { GeometryReader { box in Color.clear.onAppear { height = box.size.height }.onChange(of: box.size.height) { height = $1 } } }
                }
                .frame(maxHeight: Self.tallest)
                .fixedSize(horizontal: false, vertical: true)
                .background(.black.opacity(0.35), in: .rect(cornerRadius: 12, style: .continuous))
                if height > Self.tallest + 1 {
                    Text("There is more. Scroll to read it all.").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.filament)
                }
            }
            HStack(spacing: 8) {
                Button { decide(false) } label: { Text("Don’t allow").frame(maxWidth: .infinity) }
                    .buttonStyle(PillStyle(height: 38))
                Button { decide(true) } label: { Text("Allow").frame(maxWidth: .infinity) }
                    .buttonStyle(PillStyle(isBright: true, height: 38))
            }
            Text("Or say yes or no.").font(.system(size: 12)).foregroundStyle(Theme.frost.opacity(0.6))
        }
    }
}
