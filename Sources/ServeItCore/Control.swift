import Foundation

/// What `ServeIt mcp` asks the running app to do.
public struct ControlRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case register, list }
    public var action: Action
    public var path: String?
    public var name: String?
    public var favorite: Bool?

    public init(action: Action, path: String? = nil, name: String? = nil, favorite: Bool? = nil) {
        self.action = action
        self.path = path
        self.name = name
        self.favorite = favorite
    }
}

public struct ControlResponse: Codable, Equatable, Sendable {
    public struct Site: Codable, Equatable, Sendable {
        public var name: String
        public var folder: String
        public var url: String
        public var list: String
        public var running: Bool
        public var expires: Date?

        public init(name: String, folder: String, url: String, list: String, running: Bool, expires: Date?) {
            self.name = name
            self.folder = folder
            self.url = url
            self.list = list
            self.running = running
            self.expires = expires
        }
    }

    public var error: String?
    public var sites: [Site]

    public init(error: String? = nil, sites: [Site] = []) {
        self.error = error
        self.sites = sites
    }
}

/// A Unix socket in the user's Library: one JSON line in, one JSON line out.
/// Only this user account can open it, and no web page can reach it.
public enum ControlSocket {
    public static var defaultPath: String {
        NSHomeDirectory() + "/Library/Application Support/ServeIt/control.sock"
    }

    public typealias Handler = @Sendable (ControlRequest, @escaping @Sendable (ControlResponse) -> Void) -> Void

    /// Starts listening. Throws if another copy of ServeIt already is.
    public static func listen(at path: String = defaultPath, handler: @escaping Handler) throws {
        if let other = try? connect(to: path) {
            close(other)
            throw SiteError("Another copy of ServeIt is already running.")
        }
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        unlink(path)

        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw SiteError("Could not create the control socket.") }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        let bound = try withAddress(path) { Darwin.bind(listener, $0, $1) }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(listener, 8) == 0 else {
            close(listener)
            throw SiteError("Could not open the control socket.")
        }

        Thread.detachNewThread {
            while true {
                let client = accept(listener, nil, nil)
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                prepare(client, timeout: 10)
                DispatchQueue.global().async {
                    guard let line = readLine(from: client),
                          let request = try? JSONDecoder().decode(ControlRequest.self, from: line) else {
                        close(client)
                        return
                    }
                    handler(request) { response in
                        write(response, to: client)
                        close(client)
                    }
                }
            }
        }
    }

    public static func send(_ request: ControlRequest, to path: String = defaultPath) throws -> ControlResponse {
        let connection = try connect(to: path)
        defer { close(connection) }
        prepare(connection, timeout: 20)
        write(request, to: connection)
        guard let line = readLine(from: connection) else { throw SiteError("ServeIt didn't answer.") }
        return try JSONDecoder().decode(ControlResponse.self, from: line)
    }

    /// Throws `NotRunning` when nothing is listening.
    public struct NotRunning: Error {}

    private static func connect(to path: String) throws -> Int32 {
        let connection = socket(AF_UNIX, SOCK_STREAM, 0)
        guard connection >= 0 else { throw NotRunning() }
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        guard try withAddress(path, { Darwin.connect(connection, $0, $1) }) == 0 else {
            close(connection)
            throw NotRunning()
        }
        return connection
    }

    private static func prepare(_ descriptor: Int32, timeout: Int) {
        var limit = timeval(tv_sec: timeout, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, size)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &limit, size)
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    }

    private static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw SiteError("The control socket's path is too long.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    private static func write<T: Encodable>(_ value: T, to descriptor: Int32) {
        guard var data = try? JSONEncoder().encode(value) else { return }
        data.append(10)
        data.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress! + sent, buffer.count - sent)
                if count <= 0 { return }
                sent += count
            }
        }
    }

    private static func readLine(from descriptor: Int32, limit: Int = 1_000_000) -> Data? {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while data.count < limit {
            let count = read(descriptor, &chunk, chunk.count)
            guard count > 0 else { return nil }
            data.append(contentsOf: chunk[0..<count])
            if let end = data.firstIndex(of: 10) { return data[..<end] }
        }
        return nil
    }
}
