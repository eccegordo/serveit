import Foundation

/// Finds websites whose files changed recently, in every git repository under a folder.
/// Uncommitted edits count as well as commits. It only ever reads.
public struct GitScanner: Sendable {
    public struct Change: Equatable, Sendable {
        public let file: String
        public let repo: String
        public let date: Date
        public init(file: String, repo: String, date: Date) {
            self.file = file
            self.repo = repo
            self.date = date
        }
    }

    private static let webExtensions: Set<String> = [
        "html", "htm", "css", "js", "mjs", "svg", "png", "jpg", "jpeg", "gif", "webp", "avif",
        "ico", "woff", "woff2", "mp4", "webm", "webmanifest",
    ]
    private static let skippedFolders: Set<String> = ["node_modules", "DerivedData", "Pods"]

    public init() {}

    /// Sites changed since `since`, with the date of their newest change.
    /// `listed` are folders ServeIt already has; a change inside one belongs to it.
    public func changedSites(under root: String, since: Date, listed: [String]) -> [String: Date] {
        var sites: [String: Date] = [:]
        for repo in repositories(under: SiteFolder.normalize(root)) {
            for change in changes(in: repo, since: since) {
                guard let site = Self.site(for: change, listed: listed) else { continue }
                sites[site] = max(sites[site] ?? .distantPast, change.date)
            }
        }
        return sites
    }

    /// Repositories can be nested: a workspace repo often has others inside it.
    public func repositories(under root: String, depth: Int = 4) -> [String] {
        var found: [String] = []
        if FileManager.default.fileExists(atPath: root + "/.git") { found.append(root) }
        guard depth > 0 else { return found }
        let children = (try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
        for child in children {
            // Symbolic links report false here, so loops can't happen.
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  !Self.skippedFolders.contains(child.lastPathComponent) else { continue }
            found += repositories(under: root + "/" + child.lastPathComponent, depth: depth - 1)
        }
        return found
    }

    public func changes(in repo: String, since: Date) -> [Change] {
        var changes: [Change] = []

        // Uncommitted: modified, staged and untracked files, dated by the file itself.
        let status = git(["status", "--porcelain", "-z", "--untracked-files=all", "--no-renames"], in: repo)
        for record in status.split(separator: "\0") where record.count > 3 {
            let file = repo + "/" + record.dropFirst(3)
            guard Self.isWebFile(file, in: repo),
                  let date = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date,
                  date >= since else { continue }
            changes.append(Change(file: file, repo: repo, date: date))
        }

        // Committed, dated by the commit.
        let log = git(["log", "--since=@\(Int(since.timeIntervalSince1970))", "--name-only",
                       "--diff-filter=ACMR", "--format=%x01%ct"], in: repo)
        var date: Date?
        for line in log.split(separator: "\n") {
            if line.first == "\u{1}" {
                date = TimeInterval(line.dropFirst()).map(Date.init(timeIntervalSince1970:))
            } else if let date {
                let file = repo + "/" + line
                guard Self.isWebFile(file, in: repo), FileManager.default.fileExists(atPath: file) else { continue }
                changes.append(Change(file: file, repo: repo, date: date))
            }
        }
        return changes
    }

    /// The listed folder a change is in, or else the outermost folder in its repository with an index.html,
    /// because that is the one whose links and styles work.
    public static func site(for change: Change, listed: [String]) -> String? {
        if let match = listed.filter({ change.file.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
            return match
        }
        var folder = (change.file as NSString).deletingLastPathComponent
        var outermost: String?
        while folder == change.repo || folder.hasPrefix(change.repo + "/") {
            if FileManager.default.fileExists(atPath: folder + "/index.html") { outermost = folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        guard let outermost, !SiteFolder.needsBuild(outermost) else { return nil }
        return outermost
    }

    private static func isWebFile(_ file: String, in repo: String) -> Bool {
        guard webExtensions.contains((file as NSString).pathExtension.lowercased()) else { return false }
        return !file.dropFirst(repo.count).split(separator: "/").contains {
            $0.hasPrefix(".") || skippedFolders.contains(String($0))
        }
    }

    private func git(_ arguments: [String], in repo: String) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // No locks, so this never gets in the way of a git command run by someone else,
        // and no fsmonitor, which would let a repository's config start a program.
        process.arguments = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.quotepath=false",
                             "-C", repo] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : ""
    }
}
