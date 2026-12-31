import Foundation
import ServeItCore

/// Console output of one server, shown live in the Logs window.
/// Only ever touched on the main thread.
final class LogBuffer: ObservableObject, @unchecked Sendable {
    private static let limit = 200_000

    @Published private(set) var text = ""

    func append(_ chunk: String) {
        text += chunk
        if text.count > Self.limit {
            text = String(text.suffix(Self.limit / 2))
        }
    }

    /// Adds a line written by ServeIt itself (start/stop markers).
    func note(_ message: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        append("— \(message) (\(time)) —\n")
    }

    func clear() { text = "" }
}

/// Keeps the most recent stderr output of a server process so we can show
/// a useful message if it dies. Also drains the pipe so python never blocks.
private final class OutputTail: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    func append(_ data: Data) {
        guard let chunk = String(data: data, encoding: .utf8) else { return }
        lock.lock()
        text = String((text + chunk).suffix(4000))
        lock.unlock()
    }

    var lastLine: String? {
        lock.lock()
        defer { lock.unlock() }
        return text.split(whereSeparator: \.isNewline).last.map(String.init)
    }
}

@MainActor
final class ServerStore: ObservableObject {
    static let shared = ServerStore()

    static let pythonPath = "/usr/bin/python3"
    /// Runs http.server, and exits when ServeIt does, even after a crash or a force quit:
    /// the pipe on stdin closes then. Otherwise the old server would keep the port.
    private static let serverScript = """
        import os, runpy, sys, threading
        def wait():
            sys.stdin.buffer.read()
            os._exit(0)
        threading.Thread(target=wait, daemon=True).start()
        sys.argv[0] = "http.server"
        runpy.run_module("http.server", run_name="__main__")
        """
    private static let defaultsKey = "servers"
    private static let firstPort = 8000

    @Published var servers: [ServerEntry] = [] {
        didSet { save() }
    }
    @Published private(set) var running: Set<UUID> = []
    @Published private(set) var errors: [UUID: String] = [:]
    /// Which server's tab is selected in the Logs window.
    @Published var logSelection: UUID?

    private var logBuffers: [UUID: LogBuffer] = [:]
    private var processes: [UUID: Process] = [:]
    /// Held open for as long as each server should run.
    private var lifelines: [UUID: Pipe] = [:]
    /// Identifies the current launch of a row, so a late exit notification
    /// from a previous launch can't clobber the state of a newer one.
    private var launchTokens: [UUID: UUID] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode([ServerEntry].self, from: data) {
            servers = saved
        }
    }

    /// Favorites and Claude's sites are meant to be there whenever ServeIt is.
    func startSavedServers() {
        removeExpired()
        for server in servers where server.kind != .manual { start(server.id) }
    }

    func servers(in kind: ServerEntry.Kind) -> [ServerEntry] { servers.filter { $0.kind == kind } }

    func server(at folder: String) -> ServerEntry? { servers.first { $0.folder == folder } }

    // MARK: - Rows

    func addServer() {
        servers.append(ServerEntry(path: "", port: nextFreePort()))
    }

    /// Puts a folder in My Servers, unless it is already listed.
    @discardableResult
    func adopt(_ folder: String) -> UUID {
        if let known = server(at: folder) { return known.id }
        let server = ServerEntry(path: folder, port: nextFreePort())
        servers.append(server)
        return server.id
    }

    func toggleStar(_ id: UUID) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        if servers[index].kind == .favorite {
            servers[index].removeStar(at: Date())
        } else if servers[index].folder == nil {
            errors[id] = "Choose a folder before starring this server."
        } else {
            servers[index].kind = .favorite
            start(id)
        }
    }

    /// Takes sites Claude registered over a day ago off the list. Their files are left alone.
    func removeExpired(now: Date = Date()) {
        for server in servers where server.isExpired(at: now) { remove(server.id) }
    }

    /// Adds a site for Claude, or refreshes it, and returns once it answers.
    func register(_ site: SiteFolder, name: String?, favorite: Bool) async throws -> ServerEntry {
        let id: UUID
        if let index = servers.firstIndex(where: { $0.folder == site.folder }) {
            id = servers[index].id
            servers[index].page = site.page
            if let name { servers[index].name = name }
            if servers[index].kind == .claude { servers[index].registeredAt = Date() }
            if favorite { servers[index].kind = .favorite }
        } else {
            let server = ServerEntry(path: site.folder, port: nextFreePort(), kind: favorite ? .favorite : .claude,
                                     name: name, page: site.page, registeredAt: Date())
            servers.append(server)
            id = server.id
        }
        start(id)
        try await waitUntilReady(id)
        guard let server = servers.first(where: { $0.id == id }) else { throw SiteError("The site was removed.") }
        return server
    }

    /// Returns once the server accepts connections, and throws if it exits first.
    func waitUntilReady(_ id: UUID) async throws {
        for _ in 0..<100 {
            guard isRunning(id), let server = servers.first(where: { $0.id == id }) else {
                throw SiteError(errors[id] ?? "The server stopped.")
            }
            if Self.isAnswering(server.port) { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw SiteError("The server didn't start in time.")
    }

    func remove(_ id: UUID) {
        stop(id)
        errors[id] = nil
        logBuffers[id] = nil
        if logSelection == id { logSelection = nil }
        servers.removeAll { $0.id == id }
    }

    func logBuffer(for id: UUID) -> LogBuffer {
        if let buffer = logBuffers[id] { return buffer }
        let buffer = LogBuffer()
        logBuffers[id] = buffer
        return buffer
    }

    func isRunning(_ id: UUID) -> Bool { running.contains(id) }

    // MARK: - Start / stop

    func start(_ id: UUID) {
        guard !isRunning(id), let index = servers.firstIndex(where: { $0.id == id }) else { return }
        errors[id] = nil

        guard let folder = servers[index].folder else {
            errors[id] = "Choose a folder to serve first."
            return
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            errors[id] = "Folder not found: \(folder)"
            return
        }

        if Self.isAnswering(servers[index].port) {
            // A favorite's address is meant to be bookmarked, so say so instead of moving it.
            guard servers[index].kind == .claude else {
                errors[id] = "Port \(servers[index].port) is already in use by another program."
                return
            }
            servers[index].port = nextFreePort()
        }
        let server = servers[index]

        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.pythonPath)
        process.arguments = [
            "-I", "-u", "-c", Self.serverScript, String(server.port),
            "--bind", "127.0.0.1",
            "--directory", folder,
        ]
        let lifeline = Pipe()
        process.standardInput = lifeline

        // stdout and stderr share one pipe so the log reads like a terminal.
        let tail = OutputTail()
        let buffer = logBuffer(for: id)
        let output = Pipe()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                tail.append(data)
                let chunk = String(decoding: data, as: UTF8.self)
                DispatchQueue.main.async { buffer.append(chunk) }
            }
        }
        process.standardOutput = output
        process.standardError = output

        let token = UUID()
        let port = server.port
        process.terminationHandler = { finished in
            let status = finished.terminationStatus
            Task { @MainActor in
                ServerStore.shared.processEnded(id: id, token: token, port: port,
                                                status: status, lastLine: tail.lastLine)
            }
        }

        do {
            try process.run()
        } catch {
            errors[id] = "Could not start python3: \(error.localizedDescription)"
            buffer.note("Could not start python3")
            return
        }
        buffer.note("Started on port \(server.port), serving \(folder)")
        processes[id] = process
        lifelines[id] = lifeline
        launchTokens[id] = token
        running.insert(id)
    }

    func stop(_ id: UUID) {
        // Forget the process first so its exit isn't reported as a failure.
        launchTokens[id] = nil
        lifelines[id] = nil
        running.remove(id)
        if let process = processes.removeValue(forKey: id) {
            if process.isRunning { process.terminate() }
            logBuffers[id]?.note("Stopped")
        }
    }

    func stopAll() {
        for id in Array(processes.keys) { stop(id) }
    }

    /// Called when a server process exits on its own (i.e. not via `stop`).
    private func processEnded(id: UUID, token: UUID, port: Int, status: Int32, lastLine: String?) {
        guard launchTokens[id] == token else { return }
        launchTokens[id] = nil
        processes[id] = nil
        lifelines[id] = nil
        running.remove(id)
        // Queued behind any output still on its way to the log.
        let buffer = logBuffers[id]
        DispatchQueue.main.async { buffer?.note("Server exited with code \(status)") }

        if let lastLine, lastLine.contains("Address already in use") {
            errors[id] = "Port \(port) is already in use by another program."
        } else if let lastLine {
            errors[id] = "Server stopped: \(lastLine)"
        } else {
            errors[id] = "Server stopped unexpectedly (exit code \(status))."
        }
    }

    // MARK: - Ports

    private func nextFreePort() -> Int {
        let taken = Set(servers.map(\.port))
        var port = Self.firstPort
        while port < 65535 {
            if !taken.contains(port) && Self.isPortFree(port) { return port }
            port += 1
        }
        return port
    }

    /// True if nothing on this machine is currently listening on the port.
    private static func isPortFree(_ port: Int) -> Bool {
        withSocket(port) { bind($0, $1, $2) == 0 }
    }

    /// True if something accepts connections on the port right now.
    private static func isAnswering(_ port: Int) -> Bool {
        withSocket(port) { connect($0, $1, $2) == 0 }
    }

    private static func withSocket(_ port: Int, _ body: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Bool) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    // MARK: - Persistence

    private func save() {
        if let data = try? JSONEncoder().encode(servers) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
