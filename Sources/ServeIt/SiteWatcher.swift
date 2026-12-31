import AppKit
import ServeItCore

/// Decides which sites count as new, by scanning git once a minute.
/// Also the one place that opens a site, since opening it is what clears its alert.
@MainActor
final class SiteWatcher: ObservableObject {
    static let shared = SiteWatcher()

    struct Site: Identifiable, Equatable {
        let folder: String
        let changedAt: Date
        /// The row it belongs to, or nil if it isn't in any list.
        let server: ServerEntry?
        var id: String { folder }
        var name: String { server?.displayName ?? SiteFolder.displayName(folder) }
    }

    /// Choices for how long a change counts as new, in minutes.
    static let windows = [60, 240, 1440]

    @Published var isOn: Bool {
        didSet {
            defaults.set(isOn, forKey: "watchEnabled")
            isOn ? scan() : (changes = [:])
            stayAwake()
        }
    }
    @Published var window: Int {
        didSet {
            defaults.set(window, forKey: "watchWindow")
            scan()
        }
    }
    /// Every git repository under this folder is watched.
    @Published var root: String? {
        didSet {
            defaults.set(root, forKey: "watchFolder")
            changes = [:]
            scan()
        }
    }
    @Published private var changes: [String: Date] = [:]
    /// When each site was last opened or dismissed.
    @Published private var seen: [String: Date] {
        didSet { defaults.set(seen, forKey: "seenSites") }
    }
    /// Moves on with every tick, so "5 min ago" stays right and old changes drop out.
    @Published private var now = Date()

    private let defaults = UserDefaults.standard
    private let store = ServerStore.shared
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var isScanning = false
    private var scanAgain = false

    private init() {
        isOn = defaults.object(forKey: "watchEnabled") as? Bool ?? true
        let saved = defaults.integer(forKey: "watchWindow")
        window = Self.windows.contains(saved) ? saved : Self.windows[0]
        root = defaults.string(forKey: "watchFolder")
        seen = defaults.dictionary(forKey: "seenSites") as? [String: Date] ?? [:]
    }

    func begin() {
        stayAwake()
        tick()
        let timer = Timer(timeInterval: 60, repeats: true) { _ in
            Task { @MainActor in SiteWatcher.shared.tick() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Keeps App Nap from putting off the checks while the window is hidden. The Mac can still sleep.
    private func stayAwake() {
        if isOn, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Watching for changed websites")
        } else if !isOn, let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        }
    }

    private func tick() {
        now = Date()
        store.removeExpired()
        // Older than any window, so it can't matter any more.
        let old = now.addingTimeInterval(-2 * 24 * 60 * 60)
        if seen.values.contains(where: { $0 < old }) { seen = seen.filter { $0.value >= old } }
        scan()
    }

    /// New sites, latest first: changes in git, and anything Claude just registered.
    var newSites: [Site] {
        guard isOn else { return [] }
        var dates = changes
        for server in store.servers {
            guard let folder = server.folder, let date = server.registeredAt, server.kind == .claude else { continue }
            dates[folder] = max(dates[folder] ?? .distantPast, date)
        }
        let earliest = now.addingTimeInterval(-Double(window) * 60)
        return dates
            .filter { $0.value >= earliest && $0.value > (seen[$0.key] ?? .distantPast) }
            .map { Site(folder: $0.key, changedAt: $0.value, server: store.server(at: $0.key)) }
            .sorted { $0.changedAt > $1.changedAt }
    }

    func age(of site: Site) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(site.changedAt) / 60))
        if minutes < 1 { return "just now" }
        return minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
    }

    func timeLeft(_ server: ServerEntry) -> String? {
        guard let expires = server.expiresAt else { return nil }
        let minutes = max(1, Int(expires.timeIntervalSince(now) / 60))
        return minutes < 60 ? "Clears in \(minutes) min" : "Clears in \(minutes / 60) h"
    }

    func markSeen(_ folder: String) { seen[folder] = Date() }

    func markAllSeen() {
        let date = Date()
        for site in newSites { seen[site.folder] = date }
    }

    // MARK: - Opening

    /// Starts the server if it is off, opens it in the browser and clears its alert.
    func open(_ id: UUID) {
        store.start(id)
        Task {
            guard (try? await store.waitUntilReady(id)) != nil,
                  let server = store.servers.first(where: { $0.id == id }) else { return }
            NSWorkspace.shared.open(server.url)
            if let folder = server.folder { markSeen(folder) }
        }
    }

    /// A site that isn't listed yet goes in My Servers when it is opened.
    func open(_ site: Site) {
        open(site.server?.id ?? store.adopt(site.folder))
    }

    func toggleStar(_ server: ServerEntry) {
        store.toggleStar(server.id)
        // Going back to From Claude restarts its day, which shouldn't look like a new site.
        if server.kind == .favorite, let folder = server.folder { markSeen(folder) }
    }

    func remove(_ server: ServerEntry) {
        // Otherwise a site with recent changes would come straight back as just found.
        if let folder = server.folder { markSeen(folder) }
        store.remove(server.id)
    }

    // MARK: - Scanning

    private func scan() {
        guard isOn, let root else { return }
        // A setting changed during a scan: finish that one, then do another.
        guard !isScanning else {
            scanAgain = true
            return
        }
        isScanning = true
        let since = Date().addingTimeInterval(-Double(window) * 60)
        let listed = store.servers.compactMap(\.folder)
        Task {
            let found = await Task.detached(priority: .utility) {
                GitScanner().changedSites(under: root, since: since, listed: listed)
            }.value
            isScanning = false
            if scanAgain {
                scanAgain = false
                scan()
            } else if isOn, root == self.root, found != changes {
                changes = found
            }
        }
    }
}
