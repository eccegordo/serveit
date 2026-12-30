import AppKit
import ServeItCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: ServerStore
    @EnvironmentObject private var watcher: SiteWatcher

    var body: some View {
        let new = watcher.newSites
        let found = new.filter { $0.server == nil }
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    if !found.isEmpty {
                        SectionHeader(icon: "bell", title: "Just Found", detail: "Changed in git, not in a list yet")
                        ForEach(found) { site in
                            FoundRow(site: site)
                        }
                    }
                    section(.favorite, icon: "star", detail: "Always on, same port every time",
                            empty: "Star a site to keep it here.", new: new)
                    section(.claude, icon: "sparkles", detail: "Added automatically, cleared after a day",
                            empty: "Sites Claude makes will appear here.", new: new)
                    section(.manual, icon: "folder", detail: "Added by hand",
                            empty: "Add a server, pick a folder, and switch it on.", new: new)
                }
                .padding(.bottom, 8)
            }

            Divider()
            footer
        }
        .frame(minWidth: 760, minHeight: 360)
    }

    @ViewBuilder
    private func section(_ kind: ServerEntry.Kind, icon: String, detail: String, empty: String,
                         new: [SiteWatcher.Site]) -> some View {
        SectionHeader(icon: icon, title: kind.title, detail: detail)
        if !store.servers.contains(where: { $0.kind == kind }) {
            Divider().padding(.leading, 16)
            Text(empty)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        ForEach($store.servers) { $server in
            if server.kind == kind {
                ServerRow(server: $server, change: new.first { $0.server?.id == server.id })
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                store.addServer()
            } label: {
                Label("Add New Server", systemImage: "plus")
            }
            Text("\(store.running.count) of \(store.servers.count) running")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()

            if watcher.isOn {
                if let root = watcher.root {
                    Button {
                        chooseWatchFolder()
                    } label: {
                        Label((root as NSString).lastPathComponent, systemImage: "folder")
                    }
                    .help("Watching every git repository in \(root). Click to change.")
                } else {
                    Button("Choose Folder to Watch…") { chooseWatchFolder() }
                }
                Picker("New means", selection: $watcher.window) {
                    Text("last hour").tag(60)
                    Text("last 4 hours").tag(240)
                    Text("last day").tag(1440)
                }
                .fixedSize()
            }
            // Last, so it stays put when the options beside it come and go.
            Toggle("Watch for git changes", isOn: $watcher.isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(12)
    }

    private func chooseWatchFolder() {
        if let path = chooseFolder(prompt: "Watch This Folder") { watcher.root = path }
    }
}

private struct SectionHeader: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 18)
            Text(title).fontWeight(.semibold)
            Text(detail).font(.callout).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct ChangeTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(.orange.opacity(0.22), in: RoundedRectangle(cornerRadius: 5))
    }
}

/// A folder's name with its path below it, and a tag when it changed recently.
private struct SiteLabel: View {
    let name: String
    let folder: String
    let change: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Text(name).lineLimit(1)
                if let change { ChangeTag(text: "Changed \(change)") }
            }
            Text((folder as NSString).abbreviatingWithTildeInPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(folder)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A site the watcher found that isn't in a list yet.
private struct FoundRow: View {
    @EnvironmentObject private var store: ServerStore
    @EnvironmentObject private var watcher: SiteWatcher
    let site: SiteWatcher.Site

    var body: some View {
        VStack(spacing: 0) {
            Divider().padding(.leading, 16)
            HStack(spacing: 12) {
                SiteLabel(name: site.name, folder: site.folder, change: watcher.age(of: site))
                Button("Open") { watcher.open(site) }
                    .help("Serve this site, open it, and add it to My Servers")
                IconButton(icon: "star", label: "Add to Favorites") {
                    store.toggleStar(store.adopt(site.folder))
                }
                IconButton(icon: "xmark", label: "Dismiss") { watcher.markSeen(site.folder) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
        }
    }
}

private struct ServerRow: View {
    @EnvironmentObject private var store: ServerStore
    @EnvironmentObject private var watcher: SiteWatcher
    @Environment(\.openWindow) private var openWindow
    @Binding var server: ServerEntry
    let change: SiteWatcher.Site?

    private var isRunning: Bool { store.isRunning(server.id) }
    private var isStarred: Bool { server.kind == .favorite }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.leading, 16)
            HStack(spacing: 12) {
                Toggle("Serve \(server.displayName)", isOn: Binding(
                    get: { isRunning },
                    set: { $0 ? store.start(server.id) : store.stop(server.id) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()

                if server.kind == .manual {
                    folderField
                } else {
                    SiteLabel(name: server.displayName, folder: server.folder ?? server.path,
                              change: change.map(watcher.age))
                }

                if let timeLeft = watcher.timeLeft(server) {
                    Text(timeLeft)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .help("Star it to keep it. The files are never deleted.")
                }

                Text(String(server.port))
                    .monospacedDigit()
                    .foregroundStyle(isRunning ? .primary : .secondary)

                Button("Open") { watcher.open(server.id) }
                    .disabled(server.folder == nil)
                    .help("Open \(server.url.absoluteString), starting the server if it is off")
                IconButton(icon: isStarred ? "star.fill" : "star",
                           label: isStarred ? "Remove from Favorites" : "Add to Favorites") {
                    watcher.toggleStar(server)
                }
                .foregroundStyle(isStarred ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
                IconButton(icon: "terminal", label: "Show Logs") {
                    store.logSelection = server.id
                    openWindow(id: "logs")
                }
                IconButton(icon: "trash", label: "Remove from ServeIt (keeps the files)") {
                    watcher.remove(server)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)

            if let error = store.errors[server.id] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.leading, 66)
                    .padding(.bottom, 7)
            }
        }
    }

    private var folderField: some View {
        HStack(spacing: 6) {
            TextField("Folder to serve, e.g. ~/Sites/my-page", text: $server.path)
                .textFieldStyle(.roundedBorder)
            Button {
                if let path = chooseFolder(prompt: "Serve This Folder") { server.path = path }
            } label: {
                Image(systemName: "folder")
            }
            .help("Choose a folder…")
            if let change { ChangeTag(text: "Changed \(watcher.age(of: change))") }
        }
        .disabled(isRunning)
        .frame(maxWidth: .infinity)
        .onChange(of: server.path) { _ in
            // These described the old folder.
            server.name = nil
            server.page = nil
        }
    }
}

private struct IconButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 18)
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }
}

@MainActor
private func chooseFolder(prompt: String) -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = prompt
    return panel.runModal() == .OK ? panel.url?.path : nil
}
