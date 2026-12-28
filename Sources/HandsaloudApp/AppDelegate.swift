import AppKit
import HandsaloudCore
import HandsaloudMac
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let model = AppModel()
    private let hotKey = HotKey()
    private let overlay = ReachOverlay()
    private var orb: OrbPanelController!
    private var mainWindow: NSWindow?
    private var status: NSStatusItem!
    private var pressed: Date?
    /// Off when you hide the orb from the menu.
    private var wantsOrb = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        orb = OrbPanelController(model: model) { [weak self] in self?.openMainWindow() }
        orb.show()
        connect()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = Glyph.image
        status.button?.setAccessibilityLabel("Handsaloud")
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        model.start()
        if !model.isSetUp { openMainWindow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { openMainWindow(); return false }
    func applicationWillTerminate(_ notification: Notification) { model.stop() }

    private func connect() {
        model.onReach = { [weak self] point in
            guard let self else { return }
            let target = OrbPanelController.flip(point)
            orb.aim(at: target)
            overlay.reach(from: orb.center, to: target)
        }
        model.onMark = { [weak self] kind, point, frame, note in
            guard let self else { return }
            let target = OrbPanelController.flip(point)
            let box = frame.map { rect in
                let corner = OrbPanelController.flip(ScreenPoint(x: rect.x, y: rect.y + rect.height))
                return CGRect(x: corner.x, y: corner.y, width: rect.width, height: rect.height)
            }
            orb.aim(at: target)
            overlay.mark(kind, at: target, frame: box, note: note, from: orb.center)
        }
        model.onClearMarks = { [weak self] in self?.overlay.clearMarks() }
        model.onWake = { [weak self] in self?.showOrb() }
        model.clearWay = { [weak self] point in
            guard let self else { return }
            await orb.clear(point)
            let place = OrbPanelController.flip(point)
            if let mainWindow, mainWindow.isVisible, mainWindow.frame.contains(place) { mainWindow.orderBack(nil) }
        }
        // A tap switches listening on or off. Holding the keys talks until you let go.
        hotKey.onPress = { [weak self] in
            guard let self else { return }
            showOrb()
            pressed = .now
            if model.isListening { model.finishListening(); pressed = nil } else { model.listen(untilRelease: true) }
        }
        hotKey.onRelease = { [weak self] in
            guard let self, let pressed else { return }
            self.pressed = nil
            if Date.now.timeIntervalSince(pressed) > 0.45 { model.finishListening() } else { model.finishListeningAfterPause() }
        }
        model.shortcutWorks = hotKey.register()
    }

    // MARK: Windows

    @objc func openMainWindow() {
        let window = mainWindow ?? {
            let window = GuardedWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Handsaloud"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(Theme.abyss)
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: MainView(model: model))
            window.setContentSize(CGSize(width: 1000, height: 700))
            window.center()
            window.setFrameAutosaveName("Main")
            window.delegate = self
            mainWindow = window
            return window
        }()
        present(window)
    }

    @objc func openSettings() {
        if model.settingsPage == nil { model.settingsPage = .model }
        openMainWindow()
    }

    private func present(_ window: NSWindow) {
        // In the Dock only while a window is open.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === mainWindow else { return }
        model.settingsPage = nil
        NSApp.setActivationPolicy(.accessory)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The main window has its own orb, and one is enough.
        if notification.object as? NSWindow === mainWindow { orb.hide() }
        model.reload()
        model.refreshPermissions()
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === mainWindow, wantsOrb { orb.show() }
    }

    // MARK: Menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let talk = item(model.isListening ? "Finish listening" : "Talk", #selector(talk))
        talk.keyEquivalent = " "
        talk.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(talk)
        menu.addItem(item("Type a request", #selector(typeRequest)))
        if model.isBusy { menu.addItem(item("Stop", #selector(stopWork))) }
        menu.addItem(.separator())
        for mode in WorkingMode.allCases {
            let entry = item(mode.title, #selector(chooseMode(_:)))
            entry.representedObject = mode.rawValue
            entry.state = model.configuration.mode == mode ? .on : .off
            entry.toolTip = mode.explanation
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        let behind = item("Work in the background", #selector(toggleBackground))
        behind.state = model.configuration.workPlace == .background ? .on : .off
        menu.addItem(behind)
        menu.addItem(privateItem())
        menu.addItem(tasksItem())
        menu.addItem(.separator())
        menu.addItem(item("Open Handsaloud", #selector(openMainWindow)))
        menu.addItem(item(wantsOrb ? "Hide the orb" : "Show the orb", #selector(toggleOrb)))
        if Notch.current != nil {
            let notch = item("Sleep in the notch", #selector(toggleNotch))
            notch.state = model.configuration.sleepPlace == .notch ? .on : .off
            menu.addItem(notch)
        }
        let wake = item("Wake by voice", #selector(toggleWake))
        wake.state = model.configuration.wakesByVoice ? .on : .off
        menu.addItem(wake)
        let subtitles = item("Subtitles", #selector(toggleSubtitles))
        subtitles.state = model.configuration.showsSubtitles ? .on : .off
        menu.addItem(subtitles)
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Handsaloud", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    /// Off, or one of the apps that are open.
    private func privateItem() -> NSMenuItem {
        let chosen = model.configuration.privateApp
        let holder = NSMenuItem(title: model.privateAppName.map { "Private mode: only \($0)" } ?? "Private mode", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        let off = item("Off", #selector(choosePrivateApp(_:)))
        off.representedObject = ""
        off.state = chosen.isEmpty ? .on : .off
        menu.addItem(off)
        menu.addItem(.separator())
        var apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0 != .current }
            .compactMap { app in app.bundleIdentifier.map { (id: $0, name: app.localizedName ?? $0) } }
        if !chosen.isEmpty, !apps.contains(where: { $0.id == chosen }) { apps.append((chosen, model.privateAppName ?? chosen)) }
        for app in apps.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            let entry = item(app.name, #selector(choosePrivateApp(_:)))
            entry.representedObject = app.id
            entry.state = app.id == chosen ? .on : .off
            menu.addItem(entry)
        }
        holder.submenu = menu
        return holder
    }

    private func tasksItem() -> NSMenuItem {
        let holder = NSMenuItem(title: "Tasks", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        if model.teaching == nil { menu.addItem(item("Teach a task", #selector(teachTask))) }
        else { menu.addItem(item("Finish teaching", #selector(finishTeaching))) }
        let routines = model.librarian.library.routines.items
        if !routines.isEmpty { menu.addItem(.separator()) }
        for routine in routines {
            let entry = item(routine.name, #selector(runTask(_:)))
            entry.representedObject = routine.id
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        menu.addItem(item("Show all…", #selector(openTasks)))
        holder.submenu = menu
        return holder
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func talk() { showOrb(); model.toggleListening() }
    @objc private func typeRequest() { orb.show(); model.isTyping = true }
    @objc private func toggleBackground() { model.save("HANDSALOUD_WORK_PLACE", model.configuration.workPlace == .background ? "front" : "background") }
    @objc private func choosePrivateApp(_ sender: NSMenuItem) { if let id = sender.representedObject as? String { model.save("HANDSALOUD_PRIVATE_APP", id) } }
    @objc private func teachTask() { showOrb(); model.startTeaching() }
    @objc private func finishTeaching() { model.finishTeaching() }
    @objc private func openTasks() { model.settingsPage = .tasks; openMainWindow() }
    @objc private func runTask(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let routine = model.librarian.library.routines.items.first(where: { $0.id == id }) else { return }
        showOrb()
        model.perform(routine)
    }
    @objc private func toggleNotch() { model.save("HANDSALOUD_SLEEP_PLACE", model.configuration.sleepPlace == .notch ? "floating" : "notch") }
    @objc private func toggleWake() { model.save("HANDSALOUD_WAKE", model.configuration.wakesByVoice ? "false" : "true") }
    @objc private func toggleSubtitles() { model.save("HANDSALOUD_SUBTITLES", model.configuration.showsSubtitles ? "false" : "true") }
    @objc private func stopWork() { model.stop() }
    @objc private func toggleOrb() {
        wantsOrb.toggle()
        wantsOrb ? orb.show() : orb.hide()
    }
    private func showOrb() { if mainWindow?.isKeyWindow != true { orb.show() } }
    @objc private func chooseMode(_ sender: NSMenuItem) {
        if let mode = sender.representedObject as? String { model.save("HANDSALOUD_MODE", mode) }
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
        }
        func plain(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem { NSMenuItem(title: title, action: action, keyEquivalent: key) }
        add("Handsaloud", [
            plain("About Handsaloud", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), .separator(),
            item("Settings…", #selector(openSettings), key: ","), .separator(),
            plain("Hide Handsaloud", #selector(NSApplication.hide(_:)), "h"), plain("Quit Handsaloud", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("Edit", [
            plain("Undo", Selector(("undo:")), "z"), .separator(), plain("Cut", #selector(NSText.cut(_:)), "x"),
            plain("Copy", #selector(NSText.copy(_:)), "c"), plain("Paste", #selector(NSText.paste(_:)), "v"), plain("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        add("Window", [
            item("Open Handsaloud", #selector(openMainWindow), key: "0"), plain("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            plain("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        return main
    }
}

/// The menu bar mark: the orb with the Mac's pointer cut out of it, like the app icon.
enum Glyph {
    static let image: NSImage = {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(.black)
            context.fillEllipse(in: CGRect(x: 1, y: 1, width: 16, height: 16))
            context.setBlendMode(.clear)
            context.addPath(pointer)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }()

    private static var pointer: CGPath {
        // From the tip, down the left side and around the tail.
        let outline: [(x: CGFloat, y: CGFloat)] = [(0, 0), (0, 16.6), (3.75, 13.1), (6.25, 19), (8.75, 17.95), (6.3, 12.15), (11.6, 11.75)]
        let scale: CGFloat = 10.6 / 19
        let points = outline.map { CGPoint(x: 9 + ($0.x - 4.7) * scale, y: 9 - ($0.y - 9) * scale) }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: (points[0].x + points[6].x) / 2, y: (points[0].y + points[6].y) / 2))
        for index in points.indices {
            path.addArc(tangent1End: points[index], tangent2End: points[(index + 1) % points.count], radius: 0.35)
        }
        path.closeSubpath()
        return path
    }
}
