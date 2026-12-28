import Foundation

public enum Verdict: Equatable, Sendable {
    case allow
    /// Needs a yes. The text says why, in words for the user.
    case ask(String)
    /// Never allowed. The text is returned to the model.
    case refuse(String)
}

/// Decides what may happen, using what the system reports rather than what the model claims.
///
/// These rules lower the risk. They cannot catch everything: a page can always
/// label a harmful button "Continue".
public struct SafetyGate: Sendable {
    public var mode: WorkingMode
    /// In private mode, the only app that may be used.
    public var onlyApp: String?

    public init(mode: WorkingMode, onlyApp: String? = nil) {
        self.mode = mode
        self.onlyApp = onlyApp
    }

    /// - Parameters:
    ///   - target: the control that will receive the action.
    ///   - destination: where a drag ends.
    ///   - isGrounded: the words to keep were said by the person, and not only read on the screen.
    public func verdict(for action: Action, target: LiveTarget?, destination: LiveTarget? = nil, isGrounded: Bool = false) -> Verdict {
        if action.isPassive { return .allow }
        if mode == .guide { return .refuse("Show me mode is on. Point things out with mark instead of acting.") }

        for place in [target, destination].compactMap({ $0 }) {
            if place.isOwn { return .refuse("Handsaloud cannot operate its own windows.") }
            if Self.isProtected(place) { return .refuse("\(place.appName) holds passwords, so Handsaloud stays out of it.") }
            // An app that cannot be identified is not the chosen one.
            if let onlyApp, place.bundleID != onlyApp { return .refuse("Private mode is on. Only the chosen app may be used, and this belongs to another one.") }
        }
        if let reason = libraryRefusal(action) { return .refuse(reason) }

        let verdict = rule(for: action, target: target, destination: destination, isGrounded: isGrounded)
        if mode == .step, verdict == .allow { return .ask("Step by step mode asks before every action.") }
        return verdict
    }

    private func libraryRefusal(_ action: Action) -> String? {
        switch action {
        case .remember(let text, _) where Sensitive.isSecret(text): "Passwords, codes and card numbers are never remembered."
        case .schedule(let draft) where Sensitive.isSecret(draft.request): "Passwords, codes and card numbers cannot be part of a schedule."
        case .press(let chord, _) where onlyApp != nil && Self.leavesTheApp(chord): "Private mode is on, and this shortcut belongs to macOS and not to the chosen app."
        case .openURL where onlyApp.map({ !Self.browsers.contains($0) }) == true: "Private mode is on, and the chosen app is not a browser."
        default: nil
        }
    }

    private func rule(for action: Action, target: LiveTarget?, destination: LiveTarget?, isGrounded: Bool) -> Verdict {
        switch action {
        case .click:
            return target.map(clickRule) ?? .allow
        case .type(let text, _, let submit):
            return typeRule(text, submit: submit, target: target)
        case .press(let chord, _):
            return keyRule(chord, target: target)
        case .menu(let path):
            if let target, Self.isTerminal(target) { return .ask("This uses a menu in \(target.appName), which can run commands.") }
            if let word = path.lazy.compactMap({ Self.riskyWord(in: $0) }).first {
                return .ask("This menu command looks like it will \(word).")
            }
            return .allow
        case .drag:
            if let destination, Self.isTerminal(destination) { return .ask("This puts something into \(destination.appName).") }
            if let destination, destination.label.lowercased().contains("trash") || destination.label.lowercased().contains("bin") {
                return .ask("This moves something to the Trash.")
            }
            return .allow
        case .openApp(let name):
            return Self.isProtected(name: name)
                ? .refuse("\(name) holds passwords, so Handsaloud stays out of it.") : .allow
        case .openURL(let url, let app):
            if let app, Self.isProtected(name: app) { return .refuse("\(app) holds passwords, so Handsaloud stays out of it.") }
            // A long address is the easy way to carry private text off the Mac, whichever part of it is long.
            let host = url.host()?.count ?? 0
            return url.absoluteString.count - host > 220 || host > 80
                ? .ask("This address carries a lot of extra data to \(url.host() ?? "a website").") : .allow
        case .remember, .forget, .unschedule:
            // A page could try to plant or erase a memory, so anything the person did not say needs a yes.
            return isGrounded ? .allow : .ask("This did not come from your own words.")
        case .schedule: return .ask("This will run by itself, without you asking again.")
        case .comeForward: return .ask("I work in the background now, and this needs your screen and the pointer.")
        case .scroll, .mark, .look, .wait, .watch, .runTask, .showDesktop, .handOver:
            return .allow
        }
    }

    private func clickRule(_ target: LiveTarget) -> Verdict {
        if target.bundleID == "com.apple.systempreferences", Self.matches(target.windowTitle, Self.sensitiveSettings) {
            return .ask("This changes a security or account setting.")
        }
        let role = target.role.lowercased()
        // Paste and Run work with a click too.
        if Self.terminals.contains(target.bundleID), ["button", "menu item", "menu button", "pop-up button"].contains(role) {
            return .ask("This uses a control in \(target.appName), which can run commands.")
        }
        // Rows and text hold other people's words, such as an email titled "Send me the file".
        let isContent = ["row", "cell", "text", "text area", "text field", "heading"].contains(role)
        if isContent, target.label.count > 40 { return .allow }
        if let word = Self.riskyWord(in: target.label) { return .ask("This looks like it will \(word).") }
        return .allow
    }

    private func typeRule(_ text: String, submit: Bool, target: LiveTarget?) -> Verdict {
        if target?.isSecure == true { return .refuse("That is a password field. Ask the user to fill it in.") }
        if Self.containsCardNumber(text) { return .refuse("That looks like a card number. Ask the user to type it.") }
        guard let target else { return submit ? .ask("This presses Return in an unknown place.") : .allow }
        if Self.isTerminal(target) { return .ask("This types a command into \(target.appName).") }
        return submit || text.contains(where: \.isNewline) ? returnRule(target, typed: text, submit: submit) : .allow
    }

    private func keyRule(_ chord: KeyChord, target: LiveTarget?) -> Verdict {
        if target?.isSecure == true, !["tab", "escape"].contains(chord.key) {
            return .refuse("That is a password field. Ask the user to fill it in.")
        }
        // In a terminal almost any key can bring back, write or run a command.
        if let target, Self.isTerminal(target), !(Self.movingKeys.contains(chord.key) && chord.modifiers.isSubset(of: [.shift])) {
            return .ask("This presses \(chord.description) in \(target.appName), which can run a command.")
        }
        let command = chord.modifiers.contains(.command)
        switch (chord.key, command) {
        case ("q", true): return .ask("This quits \(target?.appName ?? "the app") or signs you out.")
        case ("delete", true), ("forward_delete", true): return .ask("This deletes something.")
        case ("return", true): return .ask("This shortcut often sends or submits.")
        case ("d", true) where chord.modifiers.contains(.shift): return .ask("This shortcut sends the message in Mail.")
        case ("delete", false) where target?.bundleID == "com.apple.finder" && chord.modifiers.contains(.option):
            return .ask("This deletes something.")
        case ("delete", false), ("forward_delete", false):
            // In a list it removes whole items, such as a contact or a message.
            guard let target, ["list", "row", "cell"].contains(target.role.lowercased()), !Self.isBrowser(target.bundleID), !Self.spreadsheets.contains(target.bundleID) else { return .allow }
            return .ask("This deletes what is selected in \(target.appName).")
        case ("return", false), ("space", false):
            guard let target else { return chord.key == "return" ? .ask("This presses Return in an unknown place.") : .allow }
            // On anything but text, these keys are a click.
            if !Self.writingRoles.contains(target.role.lowercased()) {
                let click = clickRule(target)
                if click != .allow { return click }
            }
            return chord.key == "return" ? returnRule(target, typed: "", submit: true) : .allow
        default: return .allow
        }
    }

    /// Return sends messages and submits forms, but is harmless in search fields and documents.
    private func returnRule(_ target: LiveTarget, typed: String, submit: Bool) -> Verdict {
        if Self.isTerminal(target) { return .ask("This runs a command in \(target.appName).") }
        if Self.messengers.contains(target.bundleID) { return .ask("This sends a message in \(target.appName).") }
        let role = target.role.lowercased()
        // Return presses the button that a dialog has highlighted, wherever the cursor is.
        if role != "text area", let word = Self.riskyWord(in: target.defaultButton) { return .ask("Return presses “\(target.defaultButton)”, which looks like it will \(word).") }
        if Self.isBrowser(target.bundleID) {
            guard role == "search field" || Self.matches(target.label, Self.addressBars) else { return .ask("Pressing Return here may submit or send.") }
            // The same limits as for opening an address.
            let text = (typed.isEmpty ? target.value : typed).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count > 220 { return .ask("This sends a lot of text to a website.") }
            if Self.matches(text, #"^(?!https?:)[a-z][a-z0-9+.-]*:(?![\d\s])"#) { return .ask("This is not an ordinary web address.") }
            return .allow
        }
        if role == "search field" || Self.matches(target.label, Self.searchFields) { return .allow }
        if Self.matches(target.label, Self.messageFields) { return .ask("This may send a message in \(target.appName).") }
        return .allow
    }

    /// Shortcuts that macOS takes for itself, such as Spotlight, the app switcher and Mission Control.
    static func leavesTheApp(_ chord: KeyChord) -> Bool {
        let held = chord.modifiers
        if held.contains(.function) { return true }
        switch chord.key {
        case "space", "tab": return held.contains(.command) || (chord.key == "space" && held.contains(.control))
        case "escape": return held.contains(.command)
        case "left", "right", "up", "down": return held.contains(.control)
        case "3", "4", "5", "6": return held.isSuperset(of: [.command, .shift])
        case "d": return held.isSuperset(of: [.command, .option])
        case "f3", "f4", "f11", "f12": return true
        default: return chord.key.count > 1 && chord.key.hasPrefix("f") && Int(chord.key.dropFirst()) != nil && held.contains(.control)
        }
    }

    // MARK: Lists

    private static let movingKeys: Set<String> = ["left", "right", "home", "end", "page_up", "page_down", "escape"]

    static func isProtected(_ target: LiveTarget) -> Bool { isProtected(bundleID: target.bundleID, name: target.appName) }

    /// Whether an app keeps passwords. Such an app is never used, and never looked at either.
    public static func isProtected(bundleID: String = "", name: String = "") -> Bool {
        let id = bundleID.lowercased()
        return protectedBundles.contains { id.hasPrefix($0) } || protectedNames.contains(name.lowercased())
    }

    /// Also web apps that a browser put in the Dock, and its test versions.
    static func isBrowser(_ bundleID: String) -> Bool { browsers.contains { bundleID.hasPrefix($0) } }

    /// A terminal, or the terminal inside a code editor.
    static func isTerminal(_ target: LiveTarget) -> Bool {
        terminals.contains(target.bundleID) || (!isBrowser(target.bundleID) && ["text field", "text area", "text"].contains(target.role.lowercased()) && matches(target.label, #"\bterminal\b"#))
    }

    /// The first word that suggests a lasting effect, as a verb phrase for the user.
    static func riskyWord(in label: String) -> String? {
        let text = label.lowercased()
        return riskyWords.first { matches(text, $0.pattern) }?.meaning
    }

    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func containsCardNumber(_ text: String) -> Bool {
        var remaining = text[...]
        while let range = remaining.range(of: #"\d(?:[ -]?\d){12,18}"#, options: .regularExpression) {
            let digits = remaining[range].compactMap(\.wholeNumberValue)
            let sum = digits.reversed().enumerated().reduce(0) { total, item in
                guard item.offset % 2 == 1 else { return total + item.element }
                let double = item.element * 2
                return total + (double > 9 ? double - 9 : double)
            }
            if sum % 10 == 0, Set(digits).count > 1 { return true }
            remaining = remaining[range.upperBound...]
        }
        return false
    }

    // English first, then French, Spanish, German and Arabic for the most common buttons.
    private static let riskyWords: [(pattern: String, meaning: String)] = [
        (#"\b(pay|buy|purchase|check ?out|place (your )?order|order now|subscribe|donate|top up|bid)\b|\b(payer|acheter|commander|pagar|comprar|kaufen|bezahlen)\b|ادفع|شراء|اشتر"#, "spend money"),
        (#"\b(transfer|withdraw|send money|wire)\b|\b(virement|transferir|überweisen)\b|تحويل|سحب"#, "move money"),
        (#"\b(delete|erase|remove|discard|trash|wipe|format (disk|drive|volume)|reset|destroy|uninstall|clear all|clear history)\b|\b(supprimer|effacer|eliminar|borrar|löschen|entfernen)\b|حذف|إزالة|مسح"#, "delete or remove something"),
        (#"\b(send|reply all|forward)\b|\b(envoyer|enviar|senden)\b|إرسال|ارسال"#, "send something"),
        (#"\b(post|publish|tweet|share|go live|broadcast)\b|\b(publier|partager|publicar|compartir|veröffentlichen|teilen)\b|نشر|مشاركة"#, "make something public"),
        (#"\b(submit|confirm|approve|authori[sz]e|accept|agree|sign|allow|grant)\b|\b(confirmer|accepter|valider|confirmar|aceptar|bestätigen|akzeptieren)\b|تأكيد|موافق|قبول"#, "confirm or agree to something"),
        (#"\b(sign ?out|log ?out|deactivate|close account|cancel (subscription|plan|order|account)|unsubscribe|block|revoke|shut ?down|restart)\b"#, "change your account or session"),
        (#"\b(install|merge|deploy|release|force push)\b"#, "install or release something"),
    ]

    private static let searchFields = #"\b(search|find|filter|address|url|location|go to|spotlight|recherche|buscar|suche)\b|بحث"#
    /// In a browser, an address can also be where somebody lives or gets email.
    private static let addressBars = #"\b(search|find|filter|spotlight|recherche|buscar|búsqueda|suche|suchleiste)\b|بحث|\b(enter address|address bar|enter url)\b"#
    private static let messageFields = #"\b(message|reply|comment|chat)\b"#
    private static let sensitiveSettings = #"privacy|security|password|users|login|touch id|sharing|apple account|wallet|vpn|filevault|firewall|full disk|accessibility|input monitoring|recording|microphone|camera|developer tools|automation|app management|files (and|&) folders|location services|extensions|profiles"#
    private static let writingRoles: Set<String> = ["text field", "text area", "search field", "combo box"]
    private static let spreadsheets: Set<String> = ["com.apple.iWork.Numbers", "com.apple.Numbers", "com.microsoft.Excel"]

    private static let protectedBundles = [
        "com.apple.keychainaccess", "com.apple.passwords", "com.apple.securityagent", "com.apple.localauthentication",
        "com.1password", "com.agilebits", "com.bitwarden", "com.lastpass", "com.dashlane", "org.keepassxc", "com.apple.loginwindow",
        "me.proton.pass", "in.sinew.enpass", "com.nordpass", "com.nordsec.nordpass", "com.markmcguill.strongbox", "com.callpod.keeper", "com.keepersecurity",
    ]
    private static let protectedNames: Set<String> = [
        "keychain access", "passwords", "1password", "1password 7", "bitwarden", "lastpass", "dashlane", "keepassxc",
        "proton pass", "enpass", "nordpass", "strongbox", "keeper", "keeper password manager",
    ]
    static let terminals: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "com.apple.scripteditor2",
        "com.apple.Terminal", "dev.warp.Warp-Stable", "co.zeit.Hyper", "com.apple.ScriptEditor2", "com.apple.Automator",
    ]
    private static let messengers: Set<String> = [
        "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "com.tinyspeck.slackmacgap", "ru.keepcoder.Telegram",
        "com.tdesktop.Telegram", "com.hnc.Discord", "com.microsoft.teams", "com.microsoft.teams2",
        "com.facebook.archon", "org.whispersystems.signal-desktop", "us.zoom.xos",
        "com.tencent.xinWeChat", "jp.naver.line.mac", "com.viber.osx", "im.riot.app", "com.skype.skype",
    ]
    static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac", "org.mozilla.firefox", "company.thebrowser.Browser",
        "company.thebrowser.dia", "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "com.kagi.kagimacOS",
        "org.chromium.Chromium", "ai.perplexity.comet", "com.openai.atlas",
    ]
}
