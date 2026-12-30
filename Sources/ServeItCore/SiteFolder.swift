import Foundation

public struct SiteError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Works out what can be served from a path.
public struct SiteFolder: Equatable, Sendable {
    public let folder: String
    /// The page to open when it isn't index.html.
    public let page: String?

    /// Accepts a folder with web pages in it, or one HTML file.
    public init(resolving input: String) throws {
        let expanded = (input.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw SiteError("Give an absolute path, not \"\(input)\".")
        }
        let path = Self.normalize(expanded)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw SiteError("Nothing found at \(path).")
        }

        let candidate: String
        if isDirectory.boolValue {
            candidate = path
            if FileManager.default.fileExists(atPath: path + "/index.html") {
                page = nil
            } else {
                let pages = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
                    .filter(Self.isPage).sorted()
                guard let first = pages.first else {
                    throw SiteError("\(path) has no HTML page in it.")
                }
                // With several pages and no index, the file listing is the honest start page.
                page = pages.count == 1 ? first : nil
            }
        } else {
            guard Self.isPage(path) else { throw SiteError("\(path) is not an HTML page or a folder.") }
            candidate = (path as NSString).deletingLastPathComponent
            let file = (path as NSString).lastPathComponent
            page = file == "index.html" ? nil : file
        }

        // Serving these would expose far more than a website.
        guard candidate != "/", candidate != Self.normalize(NSHomeDirectory()) else {
            throw SiteError("\(candidate) is too broad to serve. Put the site in its own folder.")
        }
        if Self.needsBuild(candidate) {
            throw SiteError("\(candidate) has to be built before it can be served. Build it and register the output folder, such as dist.")
        }
        folder = candidate
    }

    public static func normalize(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            .standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// The folder's name, with its parent when the name alone says nothing, e.g. "my-docs/site".
    public static func displayName(_ folder: String) -> String {
        let name = (folder as NSString).lastPathComponent
        let generic: Set<String> = ["site", "docs", "dist", "build", "out", "public", "www", "web", "html", "output"]
        guard generic.contains(name.lowercased()) else { return name }
        let parent = ((folder as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return parent.isEmpty || parent == "/" ? name : "\(parent)/\(name)"
    }

    /// True when index.html loads TypeScript or JSX, which no browser can run as it is.
    public static func needsBuild(_ folder: String) -> Bool {
        guard let html = try? String(contentsOfFile: folder + "/index.html", encoding: .utf8) else { return false }
        return html.range(of: #"<script[^>]+src=["'][^"']+\.(ts|tsx|jsx)["']"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isPage(_ path: String) -> Bool {
        ["html", "htm"].contains((path as NSString).pathExtension.lowercased())
    }
}
