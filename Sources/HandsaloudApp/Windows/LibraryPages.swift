import AppKit
import HandsaloudCore
import HandsaloudMac
import SwiftUI

/// Everything you taught or planned.
struct TasksPage: View {
    var model: AppModel
    @State private var name = ""
    @FocusState private var isNaming: Bool
    private var librarian: Librarian { model.librarian }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FieldTitle("Teach a task")
            if let teaching = model.teaching {
                TeachingCard(model: model, teaching: teaching).padding(14).background(.white.opacity(0.07), in: .rect(cornerRadius: 18, style: .circular))
            } else {
                Note("Show it once and it can repeat it. It records what you click and type in other apps, on this Mac only. Passwords are never recorded.")
                FieldShell(isFocused: isNaming) {
                    TextField("Name", text: $name, prompt: Text("Name, such as weekly report").foregroundStyle(Theme.frost.opacity(0.5))).focused($isNaming).onSubmit(teach)
                } trailing: { Button("Start", action: teach).buttonStyle(PillStyle(isBright: true)).disabled(model.isBusy) }
            }
            problem(model.teachingProblem)
        }
        let routines = librarian.library.routines.items
        if !routines.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                FieldTitle("Taught tasks")
                ForEach(routines) { RoutineCard(model: model, routine: $0) }
                Note("Say “do” and the name. Add changes if you like, such as “do weekly report, but for May”. Risky steps are asked about every time.")
            }
        }
        Hairline()
        VStack(alignment: .leading, spacing: 10) {
            FieldTitle("Scheduled")
            let schedules = librarian.library.schedules.items
            if schedules.isEmpty { Note("Nothing yet. Say, for example, “every weekday at nine, open my calendar and tell me what’s on”.") }
            ForEach(schedules) { ScheduleCard(librarian: librarian, item: $0) }
            if !schedules.isEmpty { Note("Runs in the background while Handsaloud is open and your Mac is awake and unlocked. If you don’t answer a question within three minutes, it counts as no.") }
        }
        problem(librarian.problem)
    }

    private func teach() { model.startTeaching(name.trimmingCharacters(in: .whitespaces)); name = "" }

    @ViewBuilder private func problem(_ text: String) -> some View {
        if !text.isEmpty { Problem(text) }
    }
}

struct Problem: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.flare).fixedSize(horizontal: false, vertical: true) }
}

/// Shown while it watches you, wherever the orb is.
struct TeachingCard: View {
    var model: AppModel
    var teaching: AppModel.Teaching

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(teaching.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.frost).lineLimit(2)
            Text(teaching.steps.last?.description ?? "Show me the task in another app.")
                .font(.system(size: 13)).foregroundStyle(Theme.frost.opacity(0.85)).lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
            if !teaching.leftOut.isEmpty { Note(teaching.leftOut) }
            HStack(spacing: 8) {
                Text(teaching.steps.count == 1 ? "1 step" : "\(teaching.steps.count) steps").font(.system(size: 13)).monospacedDigit().foregroundStyle(Theme.quiet)
                Spacer()
                Button("Cancel") { model.cancelTeaching() }.buttonStyle(PillStyle())
                Button("Done") { model.finishTeaching() }.buttonStyle(PillStyle(isBright: true))
            }
        }
    }
}

private struct RoutineCard: View {
    var model: AppModel
    var routine: Routine
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    FieldTitle(routine.name)
                    Note("\(routine.steps.count) steps" + (routine.lastRun.map { ", last run \($0.formatted(.relative(presentation: .named)))" } ?? ""))
                }
                RoundButton(isOpen ? "Hide the steps" : "Show the steps", symbol: isOpen ? "chevron.up" : "chevron.down", size: 28) { isOpen.toggle() }
                Button("Run") { model.perform(routine) }.buttonStyle(PillStyle()).disabled(model.isBusy).accessibilityLabel("Run \(routine.name)")
            }
            if isOpen {
                ForEach(routine.steps) { step in
                    HStack(alignment: .firstTextBaseline) {
                        Text(step.description).font(.system(size: 13)).foregroundStyle(Theme.frost.opacity(0.85)).lineLimit(3)
                        Spacer(minLength: 8)
                        RoundButton("Remove this step", symbol: "minus", size: 22) { model.librarian.removeStep(step.id, from: routine.id) }
                    }
                }
                DeleteButton(title: "Delete task") { model.librarian.remove(routine: routine.id) }
            }
        }
        .card()
    }
}

private struct ScheduleCard: View {
    var librarian: Librarian
    var item: Schedule
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { item.isOn }, set: { librarian.set(item.id, isOn: $0) })) {
                VStack(alignment: .leading, spacing: 2) { FieldTitle(item.title); Note(item.rule.description()) }
            }.toggleStyle(GlowSwitch())
            if isOpen {
                Text(item.request).font(.system(size: 13)).foregroundStyle(Theme.frost.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                if let next = item.next, item.isOn { Note("Next: \(next.formatted(date: .abbreviated, time: .shortened))") }
                if let last = item.lastRun { Note("Last: \(last.formatted(date: .abbreviated, time: .shortened)). \(item.lastResult)") }
            }
            HStack {
                Button(isOpen ? "Less" : "Details") { isOpen.toggle() }.buttonStyle(PillStyle(height: 26))
                Spacer()
                DeleteButton(title: "Delete") { librarian.remove(schedule: item.id) }
            }
        }
        .card()
    }
}

/// Asks once more in place, because there is no undo.
private struct DeleteButton: View {
    var title: String
    var action: () -> Void
    @State private var isSure = false

    var body: some View {
        Button(isSure ? "Click again to delete" : title) { if isSure { action() } else { isSure = true } }
            .buttonStyle(PillStyle(height: 26))
            .task(id: isSure) {
                guard isSure else { return }
                try? await Task.sleep(for: .seconds(4))
                isSure = false
            }
    }
}

/// What it knows about you, all of it, with a way to delete each line.
struct MemoryPage: View {
    var model: AppModel
    var isOn: Binding<Bool>
    private var book: MemoryBook { model.librarian.library.memory }

    var body: some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                FieldTitle("Remember me")
                Note("Keeps your preferences, people and usual apps in a file on this Mac. The notes that fit a request are sent with it to the model.")
            }
        }.toggleStyle(GlowSwitch())
        if book.notes.isEmpty {
            Note("Nothing yet. Say, for example, “remember that Dana is my dentist” or “remember that I like short replies”.")
        }
        ForEach(MemoryNote.Kind.allCases, id: \.self) { kind in
            let notes = book.notes.filter { $0.kind == kind }
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    FieldTitle(kind.title)
                    ForEach(notes) { note in
                        HStack(alignment: .firstTextBaseline) {
                            Text(note.text).font(.system(size: 13.5)).foregroundStyle(Theme.frost.opacity(0.9)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            RoundButton("Forget this", symbol: "xmark", size: 22) { model.librarian.forget(note.id) }
                        }
                    }
                }
            }
        }
        let apps = book.usualApps()
        if !apps.isEmpty {
            VStack(alignment: .leading, spacing: 4) { FieldTitle("Usual apps"); Note(apps.joined(separator: ", ")) }
        }
        if book != MemoryBook() { DeleteButton(title: "Forget everything") { model.librarian.forgetEverything() } }
        if !model.librarian.problem.isEmpty { Problem(model.librarian.problem) }
    }
}

private extension MemoryNote.Kind {
    var title: String { switch self { case .preference: "Preferences"; case .person: "People"; case .fact: "Other things" } }
}

/// Lets Claude Code and similar programs ask for something on screen.
struct ToolsPage: View {
    var model: AppModel
    var isOn: Binding<Bool>
    @State private var isCopied = false

    private var program: String { Bundle.main.executableURL?.path ?? "/Applications/Handsaloud.app/Contents/MacOS/Handsaloud" }
    private var command: String { "claude mcp add --scope user handsaloud -- \"\(program)\" --mcp" }

    var body: some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                FieldTitle("Allow other AI tools")
                Note("Programs on this Mac, such as Claude Code, can ask Handsaloud to do something on screen. You see every request and allow it or not.")
            }
        }.toggleStyle(GlowSwitch())
        if !model.toolProblem.isEmpty { Problem(model.toolProblem) }
        if model.configuration.servesTools {
            VStack(alignment: .leading, spacing: 10) {
                FieldTitle("Connect Claude Code")
                Note("Run this once in Terminal.")
                Text(command).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.frost).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).background(.black.opacity(0.35), in: .rect(cornerRadius: 12, style: .continuous))
                Button(isCopied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    isCopied = true
                }
                .buttonStyle(PillStyle())
                .task(id: isCopied) { try? await Task.sleep(for: .seconds(2)); isCopied = false }
            }
            VStack(alignment: .leading, spacing: 6) {
                FieldTitle("Other tools")
                Note("Anything that speaks the Model Context Protocol can start the same program with --mcp.")
            }
        }
        Note("There is no network port. Only programs running under your user account can connect. They get back one or two sentences, never a picture of your screen, and the work is paid with your OpenRouter key.")
    }
}

private extension View {
    func card() -> some View {
        padding(14)
            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 18, style: .circular))
            .overlay { RoundedRectangle(cornerRadius: 18, style: .circular).strokeBorder(.white.opacity(0.08)).allowsHitTesting(false) }
    }
}
