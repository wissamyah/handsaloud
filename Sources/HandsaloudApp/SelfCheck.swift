#if DEBUG
import AppKit
import HandsaloudCore
import HandsaloudMac

/// Tries the parts that unit tests cannot reach, with a stand-in model and throwaway settings:
/// `HANDSALOUD_ENV_FILE=<file> swift run Handsaloud --check <practice app> <folder>`. Not part of the released app.
@MainActor enum SelfCheck {
    private static var failures = 0

    static func run(practice: String, folder: String) async {
        let app = URL(filePath: practice), folder = URL(filePath: folder)
        guard let id = Bundle(url: app)?.bundleIdentifier else { print("No practice app"); exit(2) }
        let settings = NSWorkspace.OpenConfiguration()
        settings.createsNewApplicationInstance = true
        guard let stage = try? await NSWorkspace.shared.openApplication(at: app, configuration: settings) else { print("The practice app did not open"); exit(2) }
        try? await Task.sleep(for: .seconds(1))
        await screen(id, folder)
        await tools()
        await schedules()
        await orb()
        stage.terminate()
        print(failures == 0 ? "All checks passed" : "\(failures) checks failed")
        exit(failures == 0 ? 0 : 1)
    }

    private static func check(_ name: String, _ isRight: Bool, _ detail: String = "") {
        if !isRight { failures += 1 }
        print((isRight ? "ok    " : "WRONG ") + name + (detail.isEmpty ? "" : "  (\(detail))"))
    }

    private static func wait(_ seconds: Double = 5, until isTrue: () -> Bool) async -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end { if isTrue() { return true }; try? await Task.sleep(for: .milliseconds(30)) }
        return isTrue()
    }

    /// Private mode and the live view, seen through the practice window only.
    private static func screen(_ id: String, _ folder: URL) async {
        for (name, isLive, place) in [("front", false, WorkPlace.front), ("live", true, .front), ("behind", false, .background), ("live-behind", true, .background)] {
            let desktop = MacDesktop(isLive: isLive), scope = WorkScope(place: place, onlyApp: id)
            do {
                try await desktop.begin(scope)
                let clock = ContinuousClock(), start = clock.now
                var state = try await desktop.observe(screenshot: true)
                let first = clock.now - start
                check("\(name): there is a picture", state.screenshot != nil, "\(state.screenshot?.pixelWidth ?? 0) by \(state.screenshot?.pixelHeight ?? 0), \(first.formatted(.units(allowed: [.milliseconds])))")
                if let shot = state.screenshot { try? shot.jpeg.write(to: folder.appending(path: "seen-\(name).jpg")) }
                let changed = await desktop.watch(for: 3)
                check("\(name): notices a change", changed)
                if isLive {
                    let cpu = processorTime()
                    try? await Task.sleep(for: .seconds(2.5))
                    let again = clock.now
                    state = try await desktop.observe(screenshot: true)
                    check("live: sends the moments in between", !state.moments.isEmpty, "\(state.moments.count) moments, \((clock.now - again).formatted(.units(allowed: [.milliseconds]))), \(String(format: "%.1f", (processorTime() - cpu) / 2.5 * 100))% of one core")
                }
                await desktop.end()
            } catch { check("\(name): \(error.localizedDescription)", false) }
        }
    }

    private static func processorTime() -> Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9 }

    /// Another program, through the real helper and the real socket.
    private static func tools() async {
        let model = AppModel()
        model.start()
        model.pretendPermissions()
        let program = Program()
        check("tools: the socket is private", permissions(model.loader.toolSocket) == 0o600)

        program.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"Check","version":"1"}}}"#)
        check("tools: says hello", await wait { program.answer(1) != nil })
        program.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"mac_status","arguments":{}}}"#)
        _ = await wait { program.answer(2) != nil }
        check("tools: says it is ready", program.text(2) == "Handsaloud is ready.", program.text(2))

        program.ask(3, "Point at the button")
        check("tools: nothing starts before a yes", await wait { model.approval != nil } && !model.isBusy, model.approval?.reason ?? "")
        model.decide(true)
        _ = await wait(20) { program.answer(3) != nil }
        check("tools: the answer comes back", program.text(3).contains("All done"), program.text(3))

        program.ask(4, "Something else")
        _ = await wait { model.approval != nil }
        program.send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":4}}"#)
        check("tools: a cancelled request disappears", await wait { model.approval == nil })
        program.ask(5, "Again at once")
        _ = await wait { program.answer(5) != nil }
        check("tools: there is a pause after a no", program.text(5).contains("Wait"), program.text(5))
        check("tools: a cancelled request gets no answer", program.answer(4) == nil)
        check("tools: nothing else is printed", program.strayLines == 0)

        model.save("HANDSALOUD_TOOLS", "false")
        program.send(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"mac_status","arguments":{}}}"#)
        _ = await wait { program.answer(6) != nil }
        check("tools: switching it off closes the door", program.text(6).contains("not available") && !FileManager.default.fileExists(atPath: model.loader.toolSocket.path))
        program.end()
        self.model = model
    }
    private static var model: AppModel?

    private static func schedules() async {
        guard let model else { return }
        let item = Schedule(title: "Check", request: "Point at the button", rule: .once(.now.addingTimeInterval(1.5)))
        check("schedule: added", model.librarian.add(item))
        check("schedule: starts by itself, in the background", await wait { model.isBusy && model.workPlace == .background })
        check("schedule: keeps the result", await wait(20) { model.librarian.library.schedules.items.contains { $0.id == item.id && !$0.lastResult.isEmpty } },
              model.librarian.library.schedules.items.first?.lastResult ?? "")
        check("files: only you can read them", permissions(model.loader.libraryFolder.appending(path: "schedules.json")) == 0o600)
    }

    /// Where the orb is while you talk to it.
    private static func orb() async {
        guard Notch.current != nil else { print("skip  orb: this Mac has no notch"); return }
        let model = AppModel(), notch = ["HANDSALOUD_SLEEP_PLACE": "notch"]
        model.stage(.resting, subtitles: false, settings: notch)
        let orb = OrbPanelController(model: model) {}
        orb.show()
        let bed = orb.center
        for phase in [Phase.listening, .thinking, .acting, .speaking] {
            model.stage(phase, subtitles: false, settings: notch)
            try? await Task.sleep(for: .milliseconds(200))
            check("orb: stays in the notch while \(phase.rawValue)", orb.center == bed && !orb.layout.isIdle(model))
        }
        model.stage(.asking, approval: ApprovalRequest(title: "Check", reason: "Only a check."), subtitles: false, settings: notch)
        check("orb: comes out to ask", await wait { orb.center != bed && orb.layout.showsCard(model) })
        model.stage(.thinking, subtitles: false, settings: notch)
        check("orb: goes back after the answer", await wait(8) { orb.center == bed })
        model.stage(.listening, subtitles: true, settings: notch)
        check("orb: comes out for subtitles", await wait { orb.center != bed })
        model.stage(.resting, subtitles: false, settings: notch)
        _ = await wait(8) { orb.center == bed }
        model.stage(.listening, subtitles: false)
        check("orb: floating, it still comes to the middle", await wait { orb.center != bed && !orb.layout.isAsleep })
        orb.hide()
    }

    private static func permissions(_ file: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? Int) ?? 0 }

    /// Starts `--mcp` the way Claude Code would.
    @MainActor private final class Program {
        private let process = Process(), input = Pipe(), output = Pipe()
        private var answers: [Int: JSONValue] = [:]
        private var rest = Data()
        private(set) var strayLines = 0

        init() {
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--mcp"]
            process.standardInput = input
            process.standardOutput = output
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                Task { @MainActor in self?.receive(data) }
            }
            try? process.run()
        }
        private func receive(_ data: Data) {
            rest.append(data)
            while let end = rest.firstIndex(of: 10) {
                let line = Data(rest[rest.startIndex..<end])
                rest = Data(rest[(end + 1)...])
                guard let value = try? JSONValue(parsing: line), value["jsonrpc"] != nil else { strayLines += 1; continue }
                if let id = value["id"]?.intValue { answers[id] = value }
            }
        }
        func send(_ line: String) { try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
        func ask(_ id: Int, _ request: String) {
            send(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"use_mac","arguments":{"request":"\#(request)"}}}"#)
        }
        func answer(_ id: Int) -> JSONValue? { answers[id] }
        func text(_ id: Int) -> String { answers[id]?["result"]?["content"]?[0]?["text"]?.stringValue ?? "" }
        func end() { output.fileHandleForReading.readabilityHandler = nil; process.terminate() }
    }
}
#endif
