import HandsaloudCore
import HandsaloudMac
import SwiftUI

extension Permission {
    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .speech: "Speech Recognition"
        case .screen: "Screen Recording"
        case .accessibility: "Accessibility"
        }
    }
    var symbol: String {
        switch self {
        case .microphone: "mic.fill"
        case .speech: "captions.bubble.fill"
        case .screen: "rectangle.dashed.badge.record"
        case .accessibility: "cursorarrow.rays"
        }
    }
    var reason: String {
        switch self {
        case .microphone: "To hear you while you talk to it."
        case .speech: "To turn your words into text."
        case .screen: "To see your screen. macOS reopens the app after this."
        case .accessibility: "To click, type and read button names."
        }
    }
}

/// What is still missing before the first request.
struct SetupView: View {
    var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader("Set up") {
                RoundButton("Settings", symbol: "slider.horizontal.3", size: 30) { model.settingsPage = .model }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Note("Handsaloud needs a key to think with, and your permission to see and use this Mac.")
                    KeyField(model: model)
                    PermissionList(model: model)
                }
                .padding(.horizontal, 24).padding(.bottom, 28)
            }
            .scrollIndicators(.never)
            .fadingEdge()
        }
    }
}

struct PermissionList: View {
    var model: AppModel

    var body: some View {
        // The next one to allow is the bright one.
        let next = Permission.allCases.first { !model.granted.contains($0) }
        VStack(spacing: 0) {
            ForEach(Permission.allCases) { permission in
                let isGranted = model.granted.contains(permission)
                HStack(spacing: 14) {
                    Image(systemName: isGranted ? "checkmark" : permission.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(isGranted ? Theme.abyss : Theme.frost)
                        .frame(width: 36, height: 36)
                        .background(isGranted ? AnyShapeStyle(Theme.arc) : AnyShapeStyle(.white.opacity(0.09)), in: Circle())
                        .shadow(color: Theme.arc.opacity(isGranted ? 0.5 : 0), radius: 8)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        FieldTitle(permission.title)
                        Note(permission.reason)
                    }
                    if isGranted {
                        Text("Allowed").font(.system(size: 13)).foregroundStyle(Theme.quiet)
                    } else {
                        Button("Allow") { Task { await permission.request(); model.refreshPermissions() } }
                            .buttonStyle(PillStyle(isBright: permission == next))
                            .accessibilityLabel("Allow \(permission.title)")
                    }
                }
                .padding(.vertical, 12)
                if permission != Permission.allCases.last { Hairline().padding(.leading, 50) }
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.granted)
        // System Settings does not announce changes, so look again while this is visible.
        .task {
            while !Task.isCancelled {
                model.refreshPermissions()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

struct KeyField: View {
    var model: AppModel
    @State private var key = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                FieldTitle("OpenRouter key")
                Spacer()
                Link(destination: URL(string: "https://openrouter.ai/settings/keys")!) {
                    Text("Get a key").font(.system(size: 13, weight: .medium)).underline().foregroundStyle(Theme.frost.opacity(0.85))
                }
            }
            FieldShell(isFocused: isFocused) {
                SecureField("OpenRouter key", text: $key, prompt: Text(model.configuration.hasKey ? "Paste a new key to replace it" : "Paste your key").foregroundStyle(Theme.frost.opacity(0.5)))
                    .focused($isFocused)
                    .onSubmit(save)
            } trailing: {
                if !clean.isEmpty { Button("Save", action: save).buttonStyle(PillStyle(isBright: true)) }
            }
            status
        }
    }

    @ViewBuilder private var status: some View {
        switch model.keyCheck {
        case .unknown: Note("Stored only in the .env file on this Mac.")
        case .checking: HStack(spacing: 8) { Spinner(); Note("Checking the key…") }
        case .valid(let status):
            Label(status.limitRemaining.map { String(format: "The key works. $%.2f left on its limit.", $0) } ?? "The key works.", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12.5)).foregroundStyle(Theme.arc)
        case .invalid(let reason):
            Text(reason).font(.system(size: 12.5)).foregroundStyle(Theme.flare).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var clean: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func save() {
        guard !clean.isEmpty else { return }
        model.saveKey(clean)
        key = ""
    }
}
