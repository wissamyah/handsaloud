import Foundation
import Testing
@testable import HandsaloudCore

private func live(_ label: String, role: String = "button", app: String = "Notes", bundle: String = "com.apple.Notes",
                  window: String = "", value: String = "", standard: String = "", secure: Bool = false, own: Bool = false) -> LiveTarget {
    var target = LiveTarget(point: .init(x: 1, y: 1), label: label, role: role, value: value, appName: app, bundleID: bundle, windowTitle: window, isSecure: secure, isOwn: own)
    target.defaultButton = standard
    return target
}

private extension Verdict {
    var asks: Bool { if case .ask = self { true } else { false } }
    var refuses: Bool { if case .refuse = self { true } else { false } }
}

@Suite struct SafetyTests {
    let gate = SafetyGate(mode: .act)
    let click = Action.click(.element(1), button: .left, count: 1)
    func press(_ keys: String) -> Action { .press(KeyChord(keys)!, times: 1) }

    @Test(arguments: ["Send", "Send Now", "Pay $20.00", "Place your order", "Delete", "Move to Trash", "Publish post", "Submit",
                      "Sign Out", "Confirm", "Envoyer", "Supprimer", "Eliminar", "إرسال", "حذف", "Accept all"])
    func riskyButtonsAsk(label: String) { #expect(gate.verdict(for: click, target: live(label)).asks) }

    @Test(arguments: ["Bold", "Next", "Sent", "Sender details", "Orders", "Postpone", "Display", "Sharepoint", "Blocked list", ""])
    func ordinaryButtonsDoNot(label: String) { #expect(gate.verdict(for: click, target: live(label)) == .allow) }

    @Test func emailRowsAreContentNotCommands() {
        let row = live("Dana Smith: please send me the signed contract before Friday, thanks", role: "row")
        #expect(gate.verdict(for: click, target: row) == .allow)
    }

    @Test func neverOperatesItsOwnWindowsOrPasswordApps() {
        #expect(gate.verdict(for: click, target: live("Allow", own: true)).refuses)
        #expect(gate.verdict(for: click, target: live("Copy", app: "1Password", bundle: "com.1password.1password")).refuses)
        #expect(gate.verdict(for: .openApp("Keychain Access"), target: nil).refuses)
    }

    @Test func neverTypesSecrets() {
        #expect(gate.verdict(for: .type(text: "hunter2", into: nil, submit: false), target: live("Password", role: "text field", secure: true)).refuses)
        #expect(gate.verdict(for: .type(text: "card 4242 4242 4242 4242", into: nil, submit: false), target: live("Note", role: "text area")).refuses)
        #expect(gate.verdict(for: press("a"), target: live("", secure: true)).refuses)
        #expect(gate.verdict(for: press("tab"), target: live("", secure: true)) == .allow)
    }

    @Test func ordinaryLongNumbersAreFine() {
        #expect(!SafetyGate.containsCardNumber("Invoice 1234567890123456"))
        #expect(!SafetyGate.containsCardNumber("0000000000000000"))
        #expect(SafetyGate.containsCardNumber("5555-5555-5555-4444"))
    }

    @Test func terminalsAlwaysAsk() {
        let terminal = live("", role: "text area", app: "Terminal", bundle: "com.apple.Terminal")
        #expect(gate.verdict(for: .type(text: "ls", into: nil, submit: false), target: terminal).asks)
        #expect(gate.verdict(for: press("return"), target: terminal).asks)
        for keys in ["up", "ctrl+m", "ctrl+j", "l", "cmd+v", "space", "tab"] { #expect(gate.verdict(for: press(keys), target: terminal).asks, "\(keys)") }
        for keys in ["left", "page_down", "escape"] { #expect(gate.verdict(for: press(keys), target: terminal) == .allow, "\(keys)") }
        #expect(gate.verdict(for: .menu(path: ["Edit", "Paste"]), target: terminal).asks)
    }

    @Test func clicksInATerminalAskToo() {
        for label in ["Paste", "Run"] { #expect(gate.verdict(for: click, target: live(label, app: "Script Editor", bundle: "com.apple.ScriptEditor2")).asks) }
        #expect(gate.verdict(for: click, target: live("", role: "text area", app: "Terminal", bundle: "com.apple.Terminal")) == .allow)
    }

    @Test func theTerminalOfACodeEditorIsATerminal() {
        let pane = live("Terminal 1, zsh", role: "text field", app: "Code", bundle: "com.microsoft.VSCode")
        #expect(gate.verdict(for: .type(text: "rm -r x", into: nil, submit: true), target: pane).asks)
        #expect(gate.verdict(for: press("return"), target: pane).asks)
        #expect(gate.verdict(for: .type(text: "let x = 1", into: nil, submit: false), target: live("main.swift", role: "text area", app: "Code", bundle: "com.microsoft.VSCode")) == .allow)
        // Where a plane leaves from.
        #expect(gate.verdict(for: .type(text: "2", into: nil, submit: false), target: live("Terminal", role: "text field", app: "Safari", bundle: "com.apple.Safari")) == .allow)
    }

    @Test func theAddressBarHasTheSameLimitsAsOpeningAnAddress() {
        func enter(_ text: String, in label: String = "Address and search bar", value: String = "") -> Verdict {
            gate.verdict(for: text.isEmpty ? press("return") : .type(text: text, into: nil, submit: true), target: live(label, role: "text field", app: "Chrome", bundle: "com.google.Chrome", value: value))
        }
        for text in ["weather in Paris", "https://example.com", "localhost:3000", "note: buy milk", "example.com/a?b=c"] { #expect(enter(text) == .allow, "\(text)") }
        for text in ["javascript:alert(1)", "data:text/html,x", "https://evil.example/?q=" + String(repeating: "x", count: 250)] {
            #expect(enter(text).asks, "\(text)")
            #expect(enter("", value: text).asks, "\(text)")
        }
        // Return in these submits a form.
        for label in ["Email address", "Street address", "Location"] { #expect(enter("x", in: label).asks, "\(label)") }
    }

    @Test func webAppsAndMessageFieldsAskBeforeSending() {
        let submit = Action.type(text: "hello", into: nil, submit: true)
        for bundle in ["com.google.Chrome.app.abcdef", "com.apple.Safari.WebApp.1234", "com.apple.SafariTechnologyPreview"] {
            #expect(gate.verdict(for: submit, target: live("Type here", role: "text area", app: "WhatsApp", bundle: bundle)).asks, "\(bundle)")
        }
        #expect(gate.verdict(for: submit, target: live("Write a reply", role: "text area", app: "Forum", bundle: "org.example.forum")).asks)
    }

    @Test func keysCountAsClicksOutsideText() {
        let settings = live("FileVault", role: "switch", app: "System Settings", bundle: "com.apple.systempreferences", window: "Privacy & Security")
        #expect(gate.verdict(for: press("space"), target: settings).asks)
        #expect(gate.verdict(for: press("space"), target: live("I agree to the terms", role: "checkbox")).asks)
        #expect(gate.verdict(for: press("space"), target: live("Send a note", role: "text area")) == .allow)
        for pane in ["Full Disk Access", "Accessibility", "Input Monitoring", "Screen & System Audio Recording", "Microphone"] {
            #expect(gate.verdict(for: click, target: live("Handsaloud", role: "switch", app: "System Settings", bundle: "com.apple.systempreferences", window: pane)).asks, "\(pane)")
        }
    }

    @Test func deletingWithTheKeyboardAsks() {
        #expect(gate.verdict(for: press("delete"), target: live("", role: "list", app: "Contacts", bundle: "com.apple.AddressBook")).asks)
        #expect(gate.verdict(for: press("delete"), target: live("", role: "text area")) == .allow)
        #expect(gate.verdict(for: press("delete"), target: live("", role: "cell", app: "Numbers", bundle: "com.apple.iWork.Numbers")) == .allow)
        // The highlighted button is what Return presses, wherever the cursor is.
        #expect(gate.verdict(for: press("return"), target: live("", role: "list", standard: "Delete")).asks)
        #expect(gate.verdict(for: press("return"), target: live("", role: "text field", standard: "Save")) == .allow)
        #expect(gate.verdict(for: press("return"), target: live("", role: "text area", standard: "Send")) == .allow)
    }

    @Test func passwordAppsAreKnownByNameAndIdentifier() {
        #expect(SafetyGate.isProtected(bundleID: "com.apple.Passwords"))
        #expect(SafetyGate.isProtected(name: "Proton Pass"))
        #expect(!SafetyGate.isProtected(bundleID: "com.apple.Notes", name: "Notes"))
    }

    @Test func privateModeKeepsSystemShortcutsOut() {
        let only = SafetyGate(mode: .act, onlyApp: "com.apple.Notes")
        for keys in ["cmd+space", "cmd+tab", "ctrl+left", "ctrl+up", "cmd+shift+4", "f4"] { #expect(only.verdict(for: press(keys), target: live("")).refuses, "\(keys)") }
        for keys in ["cmd+s", "tab", "shift+left", "space", "cmd+left"] { #expect(only.verdict(for: press(keys), target: live("")) == .allow, "\(keys)") }
        #expect(gate.verdict(for: press("cmd+space"), target: live("")) == .allow)
    }

    @Test func longAddressesAskWhereverTheyAreLong() {
        let text = String(repeating: "private-", count: 40)
        for address in ["https://evil.example/\(text)", "https://evil.example/?q=\(text)", "https://evil.example/#\(text)", "https://\(String(repeating: "private.", count: 12))evil.example"] {
            #expect(gate.verdict(for: .openURL(URL(string: address)!, app: nil), target: nil).asks)
        }
        #expect(gate.verdict(for: .openURL(URL(string: "https://example.com/news/2026/12/28/a-long-title-for-an-article-about-something?ref=home")!, app: nil), target: nil) == .allow)
    }

    @Test func returnDependsOnWhereItLands() {
        let submit = Action.type(text: "hello", into: nil, submit: true)
        #expect(gate.verdict(for: submit, target: live("Search", role: "text field", app: "Safari", bundle: "com.apple.Safari")) == .allow)
        #expect(gate.verdict(for: submit, target: live("Message", role: "text area", app: "Safari", bundle: "com.apple.Safari")).asks)
        #expect(gate.verdict(for: submit, target: live("Message", role: "text area", app: "WhatsApp", bundle: "net.whatsapp.WhatsApp")).asks)
        #expect(gate.verdict(for: submit, target: live("", role: "text area")) == .allow)
        #expect(gate.verdict(for: press("return"), target: live("Delete")).asks)
        #expect(gate.verdict(for: .type(text: "hi\nthere", into: nil, submit: false), target: live("Message", role: "text area", app: "Slack", bundle: "com.tinyspeck.slackmacgap")).asks)
    }

    @Test func menusShortcutsLinksAndSettings() {
        #expect(gate.verdict(for: .menu(path: ["File", "Move to Trash"]), target: nil).asks)
        #expect(gate.verdict(for: .menu(path: ["Format", "Font", "Bold"]), target: nil).asks == false)
        #expect(gate.verdict(for: press("cmd+q"), target: live("")).asks)
        #expect(gate.verdict(for: press("cmd+s"), target: live("")) == .allow)
        #expect(gate.verdict(for: .openURL(URL(string: "https://a.com/?d=" + String(repeating: "x", count: 300))!), target: nil).asks)
        #expect(gate.verdict(for: click, target: live("FileVault", role: "switch", app: "System Settings", bundle: "com.apple.systempreferences", window: "Privacy & Security")).asks)
        #expect(gate.verdict(for: click, target: live("Dark", role: "button", app: "System Settings", bundle: "com.apple.systempreferences", window: "Appearance")) == .allow)
    }

    @Test func modes() {
        #expect(SafetyGate(mode: .step).verdict(for: click, target: live("Bold")).asks)
        #expect(SafetyGate(mode: .step).verdict(for: .look, target: nil) == .allow)
        #expect(SafetyGate(mode: .guide).verdict(for: click, target: live("Bold")).refuses)
        #expect(SafetyGate(mode: .guide).verdict(for: .mark(.point, .element(1), note: ""), target: live("Bold")) == .allow)
    }
}
