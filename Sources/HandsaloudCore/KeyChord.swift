import Foundation

/// A key with modifiers, such as `cmd+shift+s`.
public struct KeyChord: Equatable, Hashable, Sendable {
    public enum Modifier: String, CaseIterable, Sendable { case command, shift, option, control, function }

    public var key: String
    public var modifiers: Set<Modifier>

    public init(key: String, modifiers: Set<Modifier> = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public init?(_ text: String) {
        var rest = text.lowercased().replacingOccurrences(of: " ", with: "")
        guard !rest.isEmpty else { return nil }
        // "cmd++" means Command and the plus key.
        var key: String?
        if rest == "+" { key = "+"; rest = "" }
        else if rest.hasSuffix("++") { key = "+"; rest = String(rest.dropLast(2)) }
        var parts = rest.split(separator: "+").map(String.init)
        if key == nil { key = parts.popLast() }
        guard let raw = key else { return nil }
        var found: Set<Modifier> = []
        for part in parts {
            guard let modifier = Self.modifierNames[part] else { return nil }
            found.insert(modifier)
        }
        let name = Self.aliases[raw] ?? raw
        guard Self.keyCodes[name] != nil else { return nil }
        self.init(key: name, modifiers: found)
    }

    /// The hardware key code on a US layout.
    public var keyCode: UInt16 { Self.keyCodes[key] ?? 0 }

    public var description: String {
        let order: [(Modifier, String)] = [(.control, "Control"), (.option, "Option"), (.shift, "Shift"), (.command, "Command"), (.function, "Fn")]
        return (order.filter { modifiers.contains($0.0) }.map(\.1) + [key.count == 1 ? key.uppercased() : key.capitalized])
            .joined(separator: "-")
    }

    private static let modifierNames: [String: Modifier] = [
        "cmd": .command, "command": .command, "meta": .command, "super": .command, "win": .command,
        "shift": .shift, "alt": .option, "option": .option, "opt": .option,
        "ctrl": .control, "control": .control, "fn": .function, "function": .function,
    ]

    private static let aliases: [String: String] = [
        "enter": "return", "esc": "escape", "del": "delete", "backspace": "delete", "forwarddelete": "forward_delete",
        "arrowleft": "left", "arrowright": "right", "arrowup": "up", "arrowdown": "down",
        "pageup": "page_up", "pagedown": "page_down", "spacebar": "space", "plus": "+", "minus": "-",
        "comma": ",", "period": ".", "slash": "/",
    ]

    static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "+": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33,
        "i": 34, "p": 35, "return": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
        "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "escape": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111, "home": 115, "page_up": 116, "forward_delete": 117, "end": 119,
        "page_down": 121, "left": 123, "right": 124, "down": 125, "up": 126,
    ]
}
