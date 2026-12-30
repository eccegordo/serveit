import XCTest
@testable import ServeItCore

final class ServeItCoreTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        root = SiteFolder.normalize(NSTemporaryDirectory()) + "/serveit-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func write(_ path: String, _ text: String = "<p>hi</p>", modified: Date? = nil) throws {
        let file = root + "/" + path
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try text.write(toFile: file, atomically: true, encoding: .utf8)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file) }
    }

    private func git(_ folder: String, _ arguments: String..., date: Date = Date()) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", root + "/" + folder, "-c", "user.name=Test", "-c", "user.email=test@example.com",
                             "-c", "commit.gpgsign=false"] + arguments
        let stamp = "@\(Int(date.timeIntervalSince1970)) +0000"
        process.environment = ProcessInfo.processInfo.environment
            .merging(["GIT_COMMITTER_DATE": stamp, "GIT_AUTHOR_DATE": stamp]) { $1 }
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    private var hourAgo: Date { Date().addingTimeInterval(-3600) }
    private var longAgo: Date { Date().addingTimeInterval(-7 * 24 * 3600) }

    // MARK: - Rows

    func testRowsSavedByVersion1StillLoad() throws {
        let saved = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","path":"~/Sites/a","port":8000}]"#
        let rows = try JSONDecoder().decode([ServerEntry].self, from: Data(saved.utf8))
        XCTAssertEqual(rows[0].kind, .manual)
        XCTAssertEqual(rows[0].port, 8000)
        XCTAssertNil(rows[0].expiresAt)
    }

    func testOnlyClaudeSitesExpire() {
        let now = Date()
        var row = ServerEntry(path: "/a", port: 1, kind: .claude, registeredAt: now.addingTimeInterval(-25 * 3600))
        XCTAssertTrue(row.isExpired(at: now))
        row.kind = .favorite
        XCTAssertFalse(row.isExpired(at: now))
        row.removeStar(at: now)
        XCTAssertEqual(row.kind, .claude)
        XCTAssertFalse(row.isExpired(at: now), "Removing a star starts a new day")
        var manual = ServerEntry(path: "/a", port: 1, kind: .favorite)
        manual.removeStar(at: now)
        XCTAssertEqual(manual.kind, .manual)
    }

    func testURLIncludesAnEscapedPage() {
        XCTAssertEqual(ServerEntry(path: "/a", port: 8000).url.absoluteString, "http://localhost:8000/")
        XCTAssertEqual(ServerEntry(path: "/a", port: 8000, page: "my report.html").url.absoluteString,
                       "http://localhost:8000/my%20report.html")
    }

    // MARK: - Folders

    func testResolvesFoldersAndPages() throws {
        try write("site/index.html")
        try write("one/report.html")
        try write("many/a.html")
        try write("many/b.html")
        try write("none/readme.txt")
        XCTAssertNil(try SiteFolder(resolving: root + "/site").page)
        XCTAssertNil(try SiteFolder(resolving: root + "/site/index.html").page)
        XCTAssertEqual(try SiteFolder(resolving: root + "/site/index.html").folder, root + "/site")
        XCTAssertEqual(try SiteFolder(resolving: root + "/one").page, "report.html")
        XCTAssertNil(try SiteFolder(resolving: root + "/many").page)
        XCTAssertEqual(try SiteFolder(resolving: root + "/many/b.html").page, "b.html")
        for bad in [root + "/none", root + "/none/readme.txt", root + "/missing", "relative/path", ""] {
            XCTAssertThrowsError(try SiteFolder(resolving: bad), bad)
        }
    }

    func testGenericFolderNamesShowTheirParent() {
        XCTAssertEqual(SiteFolder.displayName("/x/canon-view-docs/site"), "canon-view-docs/site")
        XCTAssertEqual(SiteFolder.displayName("/x/tangreel-website"), "tangreel-website")
        XCTAssertEqual(SiteFolder.displayName("/docs"), "docs")
    }

    func testRefusesUnbuiltSites() throws {
        try write("app/index.html", #"<script type="module" src="/src/main.ts"></script>"#)
        try write("plain/index.html", #"<script src="js/site.js"></script>"#)
        XCTAssertThrowsError(try SiteFolder(resolving: root + "/app"))
        XCTAssertNoThrow(try SiteFolder(resolving: root + "/plain"))
    }

    // MARK: - Watcher

    func testFindsUncommittedAndCommittedChanges() throws {
        try write("ws/old/index.html", modified: longAgo)
        try write("ws/committed/index.html", modified: longAgo)
        try git("ws", "init", "-q")
        try git("ws", "add", "old")
        try git("ws", "commit", "-qm", "old", date: longAgo)
        try git("ws", "add", "committed")
        try git("ws", "commit", "-qm", "new", date: Date().addingTimeInterval(-600))
        try write("ws/new site/index.html")
        // A repository inside the first one, with a page below its main one.
        try write("ws/nested/index.html")
        try write("ws/nested/privacy/index.html")
        try git("ws/nested", "init", "-q")

        let sites = GitScanner().changedSites(under: root + "/ws", since: hourAgo, listed: [])
        XCTAssertEqual(Set(sites.keys), ["committed", "new site", "nested"].reduce(into: Set()) { $0.insert(root + "/ws/" + $1) })
        XCTAssertEqual(sites[root + "/ws/committed"]!.timeIntervalSinceNow, -600, accuracy: 5)
    }

    func testIgnoresCodeHiddenFoldersAndUnbuiltSites() throws {
        try write("ws/app/index.html", modified: longAgo)
        try write("ws/app/README.md")
        try write("ws/app/main.swift")
        try write("ws/.claude/worktrees/x/index.html")
        try write("ws/node_modules/pkg/index.html")
        try write("ws/vite/index.html", #"<script type="module" src="/src/main.tsx"></script>"#)
        try write("ws/noindex/script.js")
        try git("ws", "init", "-q")
        XCTAssertEqual(GitScanner().changedSites(under: root + "/ws", since: hourAgo, listed: []), [:])
    }

    func testAChangeBelongsToTheListedFolder() throws {
        try write("ws/index.html", modified: longAgo)
        try write("ws/docs/index.html")
        try git("ws", "init", "-q")
        let scanner = GitScanner()
        XCTAssertEqual(Set(scanner.changedSites(under: root + "/ws", since: hourAgo, listed: []).keys), [root + "/ws"])
        XCTAssertEqual(Set(scanner.changedSites(under: root + "/ws", since: hourAgo, listed: [root + "/ws/docs", root + "/w"]).keys),
                       [root + "/ws/docs"])
    }

    // MARK: - Claude

    private func ask(_ server: MCPServer, _ message: String) throws -> [String: Any] {
        let reply = try XCTUnwrap(server.reply(to: message))
        XCTAssertFalse(reply.contains("\n"))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    }

    func testMCPHandshake() throws {
        let server = MCPServer { _ in ControlResponse() }
        let hello = try ask(server, #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        XCTAssertEqual((hello["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-03-26")
        XCTAssertNil(server.reply(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        let tools = try ask(server, #"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#)
        XCTAssertEqual(tools["id"] as? String, "a")
        XCTAssertEqual(((tools["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String },
                       ["register_site", "list_sites"])
        XCTAssertNotNil(try ask(server, #"{"jsonrpc":"2.0","id":1,"method":"nope"}"#)["error"])
        XCTAssertNotNil(try ask(server, "not json")["error"])
    }

    func testMCPCallsGoThroughTheSocket() throws {
        // Short, because a socket's path can't be longer than 103 characters.
        let socket = "/tmp/serveit-\(UUID().uuidString.prefix(8))/c.sock"
        defer { try? FileManager.default.removeItem(atPath: (socket as NSString).deletingLastPathComponent) }
        XCTAssertThrowsError(try ControlSocket.send(ControlRequest(action: .list), to: socket)) {
            XCTAssertTrue($0 is ControlSocket.NotRunning)
        }
        try ControlSocket.listen(at: socket) { request, reply in
            guard request.path != "/bad" else { return reply(ControlResponse(error: "No page there.")) }
            reply(ControlResponse(sites: [.init(name: request.name ?? "", folder: request.path ?? "",
                                                url: "http://localhost:8001/", list: "From Claude", running: true, expires: nil)]))
        }
        XCTAssertThrowsError(try ControlSocket.listen(at: socket) { _, _ in }, "A second copy must not take over")
        let mode = try FileManager.default.attributesOfItem(atPath: socket)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        let server = MCPServer { try ControlSocket.send($0, to: socket) }
        func call(_ path: String) throws -> (text: String, failed: Bool) {
            let reply = try ask(server, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"register_site","arguments":{"path":"\#(path)","name":"Demo"}}}"#)
            let result = try XCTUnwrap(reply["result"] as? [String: Any])
            let content = try XCTUnwrap(result["content"] as? [[String: Any]])
            return (content[0]["text"] as? String ?? "", result["isError"] as? Bool ?? false)
        }
        let good = try call("/x")
        XCTAssertFalse(good.failed)
        XCTAssertTrue(good.text.contains("Demo: http://localhost:8001/ (running"), good.text)
        let bad = try call("/bad")
        XCTAssertTrue(bad.failed)
        XCTAssertEqual(bad.text, "No page there.")
    }
}
