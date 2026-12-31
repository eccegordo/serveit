import AppKit
import ServeItCore
import ServiceManagement
import SwiftUI

/// The menu shown from ServeIt's menu bar item.
struct MenuBarContent: View {
    @EnvironmentObject private var store: ServerStore
    @EnvironmentObject private var watcher: SiteWatcher
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let new = watcher.newSites
        if !new.isEmpty {
            Section("New Sites and Changes") {
                ForEach(new) { site in
                    Button("\(site.name)  (\(watcher.age(of: site)))") { watcher.open(site) }
                }
                Button("Mark All as Seen") { watcher.markAllSeen() }
            }
        }

        if store.servers.isEmpty {
            Text("No servers yet")
        } else {
            section(.favorite)
            section(.claude)
            section(.manual)
        }

        Divider()

        Button("Add New Server") {
            store.addServer()
            show("main")
        }
        Button("Stop All Servers") {
            store.stopAll()
        }
        .disabled(store.running.isEmpty)

        Divider()

        Toggle("Watch for Git Changes", isOn: $watcher.isOn)
        Toggle("Open at Login", isOn: Binding(
            get: { SMAppService.mainApp.status == .enabled },
            set: { setOpenAtLogin($0) }
        ))
        Button("Copy Claude Setup Command") { copySetupCommand() }

        Divider()

        Button("Open ServeIt Window") { show("main") }
        Button("Quit ServeIt") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    @ViewBuilder
    private func section(_ kind: ServerEntry.Kind) -> some View {
        let servers = store.servers(in: kind)
        if !servers.isEmpty {
            Section(kind.title) {
                ForEach(servers, content: item)
            }
        }
    }

    private func item(_ server: ServerEntry) -> some View {
        let isRunning = store.isRunning(server.id)
        return Menu("\(isRunning ? "●" : "○")  \(server.title)") {
            Button("Open in Browser") { watcher.open(server.id) }
                .disabled(server.folder == nil)
            Toggle("Running", isOn: Binding(
                get: { isRunning },
                set: { $0 ? store.start(server.id) : store.stop(server.id) }
            ))
            Button("Show Logs") {
                store.logSelection = server.id
                show("logs")
            }
        }
    }

    private func show(_ windowID: String) {
        openWindow(id: windowID)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func setOpenAtLogin(_ isOn: Bool) {
        do {
            if isOn {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            NSAlert(error: error).runModal()
        }
    }

    /// Adds ServeIt's MCP server to every Claude Code session.
    private func copySetupCommand() {
        let program = Bundle.main.executablePath ?? "ServeIt"
        let quoted = "'" + program.replacingOccurrences(of: "'", with: "'\\''") + "'"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("claude mcp add --scope user serveit -- \(quoted) mcp", forType: .string)
    }
}
