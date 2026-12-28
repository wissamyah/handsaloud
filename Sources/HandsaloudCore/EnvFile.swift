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
        self.init(parsing: try String(contentsOf: url, encoding: .utf8))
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
    public static func write(_ key: String, value: String, to url: URL) throws {
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Create with tight permissions first, so the key is never briefly world-readable.
        if !manager.fileExists(atPath: url.path) {
            manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(setting(key, to: value, in: existing).utf8))
    }
}
