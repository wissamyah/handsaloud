import Darwin
import Foundation
import HandsaloudCore

/// One conversation between Handsaloud and its helper, as lines of JSON.
public final class LocalConnection: @unchecked Sendable {
    /// Longer lines end the connection.
    static let longestLine = 64 * 1024

    private let file: Int32
    private let queue = DispatchQueue(label: "app.handsaloud.connection")
    private var source: DispatchSourceRead?
    private var waiting = Data()
    private var isClosed = false
    private var onLine: (JSONValue) -> Void = { _ in }
    private var onClose: () -> Void = {}

    init(file: Int32) {
        self.file = file
        var yes: Int32 = 1
        // Writing to a program that has quit must not end this one.
        setsockopt(file, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var patience = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(file, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
    }

    public func start(onLine: @escaping (JSONValue) -> Void, onClose: @escaping () -> Void) {
        queue.async { [self] in
            guard !isClosed else { onClose(); return }
            self.onLine = onLine
            self.onClose = onClose
            let source = DispatchSource.makeReadSource(fileDescriptor: file, queue: queue)
            source.setEventHandler { [self] in receive() }
            source.setCancelHandler { [file] in Darwin.close(file) }
            self.source = source
            source.resume()
        }
    }

    private func receive() {
        var bytes = [UInt8](repeating: 0, count: 8_192)
        let count = read(file, &bytes, bytes.count)
        guard count > 0 else { finish(); return }
        waiting.append(contentsOf: bytes[..<count])
        while let end = waiting.firstIndex(of: 10) {
            let line = waiting[waiting.startIndex..<end]
            waiting = Data(waiting[(end + 1)...])
            guard line.count <= Self.longestLine, let value = try? JSONValue(parsing: Data(line)) else { finish(); return }
            onLine(value)
        }
        if waiting.count > Self.longestLine { finish() }
    }

    public func send(_ value: JSONValue) {
        queue.async { [self] in
            guard !isClosed, var data = try? value.data() else { return }
            data.append(10)
            let isSent = data.withUnsafeBytes { bytes -> Bool in
                var sent = 0
                while sent < bytes.count {
                    let count = write(file, bytes.baseAddress! + sent, bytes.count - sent)
                    guard count > 0 else { return false }
                    sent += count
                }
                return true
            }
            if !isSent { finish() }
        }
    }

    public func close() { queue.async { self.finish() } }

    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        if let source { source.cancel() } else { Darwin.close(file) }
        source = nil
        onClose()
        onLine = { _ in }
        onClose = {}
    }

    /// Reaches the running app. Nil when it is closed or does not accept other tools.
    public static func connect(to path: URL) -> LocalConnection? {
        guard let file = LocalServer.socket() else { return nil }
        guard LocalServer.withAddress(path.path, { Darwin.connect(file, $0, $1) }) == 0, LocalServer.isSameUser(file) else { Darwin.close(file); return nil }
        return LocalConnection(file: file)
    }
}

/// Accepts connections from programs of the same user on this Mac. There is no network port.
public final class LocalServer: @unchecked Sendable {
    static let mostConnections = 4

    private let path: URL
    private let queue = DispatchQueue(label: "app.handsaloud.server")
    private var source: DispatchSourceRead?
    private var open = 0

    public init(path: URL) { self.path = path }

    public func start(onConnection: @escaping (LocalConnection) -> Void) throws {
        stop()
        try Vault(folder: path.deletingLastPathComponent()).prepare()
        // Only a socket left behind by an earlier run is removed, never another kind of file.
        var info = stat()
        if lstat(path.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK else { throw CocoaError(.fileWriteFileExists) }
            unlink(path.path)
        }
        guard let file = Self.socket() else { throw POSIXError(.ENOTSOCK) }
        // Nobody else can open it, not even for the moment between creating and protecting it.
        let old = umask(0o177)
        let bound = Self.withAddress(path.path) { bind(file, $0, $1) }
        umask(old)
        guard bound == 0, chmod(path.path, 0o600) == 0, listen(file, 4) == 0 else { Darwin.close(file); throw POSIXError(.EADDRNOTAVAIL) }
        let source = DispatchSource.makeReadSource(fileDescriptor: file, queue: queue)
        source.setEventHandler { [weak self] in
            let next = accept(file, nil, nil)
            guard next >= 0 else { return }
            guard let self, open < Self.mostConnections, Self.isSameUser(next) else { Darwin.close(next); return }
            onConnection(LocalConnection(file: next))
        }
        source.setCancelHandler { Darwin.close(file) }
        self.source = source
        source.resume()
    }

    /// Call with true when a connection is taken on, and with false when it ends.
    public func count(_ isOpening: Bool) { queue.async { self.open += isOpening ? 1 : -1 } }

    public func stop() {
        guard let source else { return }
        source.cancel()
        self.source = nil
        unlink(path.path)
    }

    static func socket() -> Int32? {
        let file = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard file >= 0 else { return nil }
        _ = fcntl(file, F_SETFD, FD_CLOEXEC)
        return file
    }

    static func isSameUser(_ file: Int32) -> Bool {
        var user: uid_t = 0, group: gid_t = 0
        return getpeereid(file, &user, &group) == 0 && user == getuid()
    }

    static func withAddress(_ path: String, _ work: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { errno = ENAMETOOLONG; return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { work($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}
