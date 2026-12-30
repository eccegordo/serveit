import Foundation

/// The Model Context Protocol over stdin and stdout: one JSON-RPC message per line.
public struct MCPServer {
    private static let versions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    private let send: (ControlRequest) throws -> ControlResponse

    /// `send` passes a request on to the running app.
    public init(send: @escaping (ControlRequest) throws -> ControlResponse) {
        self.send = send
    }

    public func run() {
        while let line = readLine() {
            guard let reply = reply(to: line) else { continue }
            FileHandle.standardOutput.write(Data((reply + "\n").utf8))
        }
    }

    /// The answer to one message, or nil when it needs none.
    public func reply(to line: String) -> String? {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        // Notifications have no id and get no answer.
        guard let id = message["id"], let method = message["method"] as? String else { return nil }
        let parameters = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let asked = parameters["protocolVersion"] as? String ?? ""
            return result(id, [
                "protocolVersion": Self.versions.contains(asked) ? asked : Self.versions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "serveit", "version": "1.1"],
                "instructions": """
                    ServeIt serves local folders as websites on this Mac. After you generate or change a website \
                    or HTML page for the user, call register_site and give them the URL it returns, so they can \
                    review it before it is published. Don't start your own web server for that.
                    """,
            ])
        case "ping":
            return result(id, [:])
        case "tools/list":
            return result(id, ["tools": Self.tools])
        case "tools/call":
            return result(id, call(parameters))
        default:
            return encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method \(method)"]])
        }
    }

    private static let tools: [[String: Any]] = [
        [
            "name": "register_site",
            "description": """
                Serve a website folder or a single HTML page from this Mac and return its localhost URL. The server \
                keeps running after your session ends. The site goes in ServeIt's "From Claude" list and is cleared \
                after a day unless the user stars it. Registering the same folder again keeps its URL and restarts \
                that day. Files are only read, never changed or deleted.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "path": ["type": "string", "description": "Absolute path of the folder with index.html in it, or of one HTML file. For a site with a build step, the build output."],
                    "name": ["type": "string", "description": "Short name to show in ServeIt. Defaults to the folder's name."],
                    "favorite": ["type": "boolean", "description": "Keep the site permanently as a favorite. Only when the user asks for that."],
                ],
                "required": ["path"],
            ] as [String: Any],
        ],
        [
            "name": "list_sites",
            "description": "List the sites in ServeIt with their URLs, and whether each one is running.",
            "inputSchema": ["type": "object", "properties": [String: Any]()] as [String: Any],
            "annotations": ["readOnlyHint": true],
        ],
    ]

    private func call(_ parameters: [String: Any]) -> [String: Any] {
        let arguments = parameters["arguments"] as? [String: Any] ?? [:]
        let request: ControlRequest
        switch parameters["name"] as? String {
        case "register_site":
            guard let path = arguments["path"] as? String, !path.isEmpty else {
                return content("register_site needs a path.", isError: true)
            }
            request = ControlRequest(action: .register, path: path, name: arguments["name"] as? String,
                                     favorite: arguments["favorite"] as? Bool)
        case "list_sites":
            request = ControlRequest(action: .list)
        default:
            return content("Unknown tool.", isError: true)
        }

        do {
            let response = try send(request)
            if let error = response.error { return content(error, isError: true) }
            if response.sites.isEmpty { return content("ServeIt has no sites yet.") }
            return content(response.sites.map(describe).joined(separator: "\n"))
        } catch {
            return content(error.localizedDescription, isError: true)
        }
    }

    private func describe(_ site: ControlResponse.Site) -> String {
        var line = "\(site.name): \(site.url) (\(site.running ? "running" : "stopped"), \(site.list)"
        if let expires = site.expires {
            line += ", cleared \(ISO8601DateFormatter().string(from: expires)) unless starred"
        }
        return line + ") serving \(site.folder)"
    }

    private func content(_ text: String, isError: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }

    private func result(_ id: Any, _ value: [String: Any]) -> String {
        encode(["jsonrpc": "2.0", "id": id, "result": value])
    }

    private func encode(_ value: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
