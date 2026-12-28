import AppKit
import HandsaloudCore
import Observation

/// Keeps memory, taught tasks and schedules, and says when something is due.
@MainActor @Observable final class Librarian: Helper {
    private(set) var library = Library()
    /// Why something could not be saved.
    private(set) var problem = ""

    @ObservationIgnored var remembers = true
    @ObservationIgnored var onDue: ([Schedule]) -> Void = { _ in }
    /// Nothing runs while the Mac is locked. What was due is looked at again afterwards.
    @ObservationIgnored var isPaused = false { didSet { if !isPaused, oldValue { check() } } }
    @ObservationIgnored private let vault: Vault
    @ObservationIgnored private var alarm: Task<Void, Never>?

    init(folder: URL) {
        vault = Vault(folder: folder)
        library.memory = vault.load(MemoryBook.self, from: "memory.json") ?? MemoryBook()
        library.routines = vault.load(RoutineBook.self, from: "tasks.json") ?? RoutineBook()
        library.schedules = vault.load(ScheduleBook.self, from: "schedules.json") ?? ScheduleBook()
    }

    func start() {
        check()
        // The Mac may have slept past the time, or its clock may have been changed.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    // MARK: Schedules

    private func check() {
        guard !isPaused else { return }
        var book = library.schedules
        let due = book.takeDue(now: .now)
        if book != library.schedules { library.schedules = book; save() }
        arm()
        if !due.isEmpty { onDue(due) }
    }

    /// One sleep until the next task, instead of looking at the clock again and again.
    private func arm() {
        alarm?.cancel()
        guard !isPaused, let next = library.schedules.next else { return }
        alarm = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(next.timeIntervalSinceNow, 0) + 0.2), tolerance: .seconds(1))
            if !Task.isCancelled { self?.check() }
        }
    }

    func add(_ schedule: Schedule) -> Bool { change { $0.schedules.add(schedule) } }
    func set(_ id: Schedule.ID, isOn: Bool) { change { $0.schedules.set(id, isOn: isOn) } }
    func remove(schedule id: Schedule.ID) { change { $0.schedules.remove(id) } }
    func finished(_ id: Schedule.ID, result: String) { change { $0.schedules.finished(id, result: result) } }

    // MARK: Taught tasks

    func save(_ routine: Routine) -> Bool { change { $0.routines.save(routine) } }
    func remove(routine id: Routine.ID) { change { $0.routines.remove(id) } }
    func removeStep(_ step: RoutineStep.ID, from id: Routine.ID) { change { $0.routines.removeStep(step, from: id) } }
    func ran(_ id: Routine.ID) { change { $0.routines.ran(id) } }

    // MARK: Memory

    func used(_ app: NSRunningApplication?) {
        guard remembers, let app, let name = app.localizedName, let id = app.bundleIdentifier, app != .current else { return }
        change { $0.memory.used(name, bundleID: id) }
    }
    func forget(_ id: MemoryNote.ID) { change { $0.memory.forget(id) } }
    func forgetEverything() { change { $0.memory.forgetEverything() } }

    // MARK: Helper, for the agent

    func context(for request: String) async -> String? { library.context(for: request, remembers: remembers) }

    func remember(_ text: String, kind: MemoryNote.Kind) async -> MemoryBook.Answer {
        remembers ? change { $0.memory.remember(text, kind: kind) } : .off
    }
    func forget(_ text: String) async -> [String] { change { $0.memory.forget(matching: text) }.map(\.text) }
    func schedule(_ draft: ScheduleDraft) async -> Date? {
        let item = Schedule(title: draft.title, request: draft.request, rule: draft.rule)
        return add(item) ? item.next : nil
    }
    func unschedule(_ text: String) async -> [String] { change { $0.schedules.remove(named: text) }.map(\.title) }
    func routine(named name: String) async -> Routine? { library.routines.named(name) }

    // MARK: Saving

    @discardableResult private func change<Value>(_ work: (inout Library) -> Value) -> Value {
        let before = library
        let result = work(&library)
        if before != library { save(before) }
        if before.schedules != library.schedules { arm() }
        return result
    }

    private func save(_ before: Library? = nil) {
        do {
            if before?.memory != library.memory { try vault.save(library.memory, as: "memory.json") }
            if before?.routines != library.routines { try vault.save(library.routines, as: "tasks.json") }
            if before?.schedules != library.schedules { try vault.save(library.schedules, as: "schedules.json") }
            problem = ""
        } catch { problem = "This could not be saved. \(error.localizedDescription)" }
    }

    #if DEBUG
    func stage(_ library: Library) { self.library = library }
    #endif
}
