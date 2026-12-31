import AppKit
import ServeItCore

/// Carries out what Claude asks for through `ServeIt mcp`.
enum ControlHandler {
    static func start() {
        do {
            try ControlSocket.listen { request, reply in
                Task { @MainActor in reply(await handle(request)) }
            }
        } catch {
            NSLog("ServeIt: Claude can't register sites: %@", error.localizedDescription)
        }
    }

    @MainActor
    private static func handle(_ request: ControlRequest) async -> ControlResponse {
        let store = ServerStore.shared
        switch request.action {
        case .list:
            return ControlResponse(sites: store.servers.filter { $0.folder != nil }.map(describe))
        case .register:
            do {
                let name = request.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                let server = try await store.register(SiteFolder(resolving: request.path ?? ""),
                                                      name: name?.isEmpty == false ? name : nil,
                                                      favorite: request.favorite ?? false)
                return ControlResponse(sites: [describe(server)])
            } catch {
                return ControlResponse(error: error.localizedDescription)
            }
        }
    }

    @MainActor
    private static func describe(_ server: ServerEntry) -> ControlResponse.Site {
        ControlResponse.Site(name: server.displayName, folder: server.folder ?? "", url: server.url.absoluteString,
                             list: server.kind.title, running: ServerStore.shared.isRunning(server.id),
                             expires: server.expiresAt)
    }

    // MARK: - The `ServeIt mcp` side

    static func runMCP() {
        MCPServer { request in
            do {
                return try ControlSocket.send(request)
            } catch is ControlSocket.NotRunning {
                try launchApp()
                for _ in 0..<50 {
                    usleep(200_000)
                    if let response = try? ControlSocket.send(request) { return response }
                }
                throw SiteError("ServeIt isn't running and couldn't be opened.")
            }
        }.run()
    }

    private static func launchApp() throws {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else {
            throw SiteError("ServeIt isn't running. Open ServeIt.app first.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // In the background, so it doesn't take over the screen while Claude works.
        process.arguments = ["-g", app.path, "--args", AppDelegate.backgroundFlag]
        // Stdout belongs to the MCP messages.
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
    }
}

extension ServerEntry.Kind {
    var title: String {
        switch self {
        case .manual: return "My Servers"
        case .favorite: return "Favorites"
        case .claude: return "From Claude"
        }
    }
}
