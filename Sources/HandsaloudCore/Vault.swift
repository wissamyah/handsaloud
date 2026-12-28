import Foundation

/// Small files that only the current user can read.
public struct Vault: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    public func load<Value: Decodable>(_ type: Value.Type, from name: String) -> Value? {
        let file = folder.appending(path: name)
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let value = try? JSONDecoder().decode(type, from: data) { return value }
        // Keep what cannot be read, so the next save does not erase it.
        let aside = folder.appending(path: name + ".damaged")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: file, to: aside)
        return nil
    }

    /// Written beside the old file and then swapped in, so a crash never leaves half a file.
    public func save(_ value: some Encodable, as name: String) throws {
        try prepare()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        let draft = folder.appending(path: ".\(name).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: draft.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(draft.path, folder.appending(path: name).path) == 0 else {
            try? FileManager.default.removeItem(at: draft)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    public func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }
}

/// Finds text that should never be stored.
public enum Sensitive {
    public static func isSecret(_ text: String) -> Bool {
        if SafetyGate.containsCardNumber(text) || text.contains("PRIVATE KEY") { return true }
        // "My password is …", "the pin: 1234".
        if SafetyGate.matches(text, #"\b(password|passcode|passwort|contraseña|mot de passe|pin( code)?|cvv|cvc|security code|verification code|secret key|api key)\b\s*(is|are|=|:|es|est|ist)\s*\S+|كلمة (السر|المرور)"#) { return true }
        // Long runs of mixed letters and digits are keys and tokens, not words.
        return text.split(whereSeparator: { $0.isWhitespace || "\"'“”,;()".contains($0) }).contains { word in
            guard word.count >= 20, !word.contains("://"), !word.contains("@"), !word.contains("/") else { return false }
            return word.contains(where: \.isNumber) && word.contains(where: \.isLetter)
        }
    }
}
