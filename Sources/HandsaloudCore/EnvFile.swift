import Foundation

/// Reads and updates `.env` files.
///
/// Supports comments, `export` prefixes, single and double quotes and inline
/// comments after unquoted values. Values are never expanded or executed.
public struct EnvFile: Equatable, Sendable {
    public private(set) var values: [String: String]

    public init(values: [String: String] = [:]) { self.values = values }

    public init(parsing text: String) {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            guard let (key, value) = Self.parse(line: String(rawLine)) else { continue }
            result[key] = value
        }
        values = result
    }

    public init(contentsOf url: URL) throws {
        self.init(parsing: try Self.text(of: url))
    }

    /// Older editors save other encodings. One strange letter in a comment must not hide every setting.
    private static func text(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    static func parse(line rawLine: String) -> (String, String)? {
        var line = rawLine.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
        guard let equals = line.firstIndex(of: "=") else { return nil }
        let key = line[..<equals].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
            return nil
        }
        let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        if let quote = value.first, quote == "\"" || quote == "'" {
            let body = value.dropFirst()
            if let end = body.firstIndex(of: quote) { return (key, String(body[..<end])) }
            return (key, String(body))
        }
        // An unquoted value ends at " #".
        if value.hasPrefix("#") { return (key, "") }
        if let comment = value.range(of: #"\s#"#, options: .regularExpression) {
            return (key, value[..<comment.lowerBound].trimmingCharacters(in: .whitespaces))
        }
        return (key, value)
    }

    /// Returns `text` with `key` set to `value`, keeping comments and order.
    public static func setting(_ key: String, to value: String, in text: String) -> String {
        let clean = value.filter { !$0.isNewline }
        let needsQuotes = clean.contains { $0 == " " || $0 == "#" }
        let entry = "\(key)=" + (needsQuotes ? "\"\(clean)\"" : clean)
        var lines = text.components(separatedBy: "\n")
        if let index = lines.lastIndex(where: { parse(line: $0)?.0 == key }) {
            lines[index] = entry
        } else {
            if lines.last?.isEmpty == true { lines.removeLast() }
            lines.append(entry)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Writes one setting, readable by the current user only.
    ///
    /// Written beside the old file and then swapped in, so a crash or a full disk never costs you the key.
    public static func write(_ key: String, value: String, to link: URL) throws {
        let url = link.resolvingSymlinksInPath()
        let manager = FileManager.default
        // A file that is there but cannot be read must not be replaced.
        let existing = manager.fileExists(atPath: url.path) ? try text(of: url) : ""
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let draft = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        guard manager.createFile(atPath: draft.path, contents: Data(setting(key, to: value, in: existing).utf8), attributes: [.posixPermissions: 0o600]),
              rename(draft.path, url.path) == 0 else {
            try? manager.removeItem(at: draft)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
