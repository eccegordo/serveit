import Foundation

/// One row in the window. Only this is persisted; running state is runtime-only.
public struct ServerEntry: Identifiable, Codable, Equatable, Sendable {
    /// Which list the row belongs to.
    public enum Kind: String, Codable, Sendable {
        /// Added by hand. Starts switched off, as it always has.
        case manual
        /// Starred. Started at launch, always on the same port.
        case favorite
        /// Registered by Claude. Started at launch, and cleared after a day.
        case claude
    }

    public static let claudeLifetime: TimeInterval = 24 * 60 * 60

    public var id = UUID()
    public var path: String
    public var port: Int
    public var kind: Kind = .manual
    /// Shown instead of the folder name, when set.
    public var name: String?
    /// The page to open when it isn't index.html, relative to the folder.
    public var page: String?
    /// When Claude last registered it. Nil if Claude never did.
    public var registeredAt: Date?

    public init(path: String, port: Int, kind: Kind = .manual, name: String? = nil,
                page: String? = nil, registeredAt: Date? = nil) {
        self.path = path
        self.port = port
        self.kind = kind
        self.name = name
        self.page = page
        self.registeredAt = registeredAt
    }

    /// Rows saved by ServeIt 1.0 have only an id, a path and a port.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        path = try values.decode(String.self, forKey: .path)
        port = try values.decode(Int.self, forKey: .port)
        kind = try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .manual
        name = try values.decodeIfPresent(String.self, forKey: .name)
        page = try values.decodeIfPresent(String.self, forKey: .page)
        registeredAt = try values.decodeIfPresent(Date.self, forKey: .registeredAt)
    }

    public var url: URL {
        let root = URL(string: "http://localhost:\(port)/")!
        return page.map { root.appendingPathComponent($0) } ?? root
    }

    /// The absolute folder, or nil while the row is still empty.
    public var folder: String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : SiteFolder.normalize(trimmed)
    }

    public var displayName: String {
        if let name, !name.isEmpty { return name }
        return folder.map(SiteFolder.displayName) ?? "no folder"
    }

    /// Short label for tabs and menus, e.g. "8000 · my-site".
    public var title: String { "\(port) · \(displayName)" }

    public var expiresAt: Date? {
        guard kind == .claude else { return nil }
        return registeredAt?.addingTimeInterval(Self.claudeLifetime)
    }

    public func isExpired(at now: Date) -> Bool {
        expiresAt.map { $0 <= now } ?? false
    }

    /// Where a row goes when its star is removed.
    public mutating func removeStar(at now: Date) {
        guard kind == .favorite else { return }
        if registeredAt != nil {
            kind = .claude
            registeredAt = now
        } else {
            kind = .manual
        }
    }
}
