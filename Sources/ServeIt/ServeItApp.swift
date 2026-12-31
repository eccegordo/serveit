import AppKit
import SwiftUI

struct ServeItApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = ServerStore.shared
    @StateObject private var watcher = SiteWatcher.shared

    var body: some Scene {
        Window("ServeIt", id: "main") {
            ContentView()
                .environmentObject(store)
                .environmentObject(watcher)
        }
        .defaultSize(width: 900, height: 560)

        Window("ServeIt Logs", id: "logs") {
            LogsView()
                .environmentObject(store)
        }
        .defaultSize(width: 760, height: 480)

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(store)
                .environmentObject(watcher)
        } label: {
            let count = watcher.newSites.count
            if count > 0 {
                Image(nsImage: MenuBarIcon.alert(running: store.running.count, new: count))
                    .accessibilityLabel("ServeIt, \(count) new")
            } else {
                Image(systemName: "server.rack")
                if !store.running.isEmpty {
                    Text("\(store.running.count)")
                }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let backgroundFlag = "--background"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if !CommandLine.arguments.contains(Self.backgroundFlag) {
            NSApp.activate(ignoringOtherApps: true)
        }
        ServerStore.shared.startSavedServers()
        SiteWatcher.shared.begin()
        ControlHandler.start()
    }

    /// Servers keep running from the menu bar after the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Never leave python servers running after the app quits.
    func applicationWillTerminate(_ notification: Notification) {
        ServerStore.shared.stopAll()
    }
}

/// The menu bar shows a single image, so the red badge has to be drawn into it.
enum MenuBarIcon {
    static func alert(running: Int, new: Int) -> NSImage {
        let font = NSFont.menuBarFont(ofSize: 0)
        let badgeFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let count = running > 0 ? "\(running)" : ""
        let badge = "\(new) new"
        let countWidth = count.isEmpty ? 0 : ceil(count.size(withAttributes: [.font: font]).width) + 4
        let badgeSize = badge.size(withAttributes: [.font: badgeFont])
        let badgeWidth = ceil(badgeSize.width) + 12
        let symbol = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        let symbolSize = symbol?.size ?? .zero
        let height: CGFloat = 18

        // Drawn on demand, so labelColor follows the menu bar's own light or dark look.
        return NSImage(size: NSSize(width: symbolSize.width + countWidth + 5 + badgeWidth, height: height),
                       flipped: false) { _ in
            var x: CGFloat = 0
            if let symbol {
                let frame = NSRect(x: 0, y: (height - symbolSize.height) / 2, width: symbolSize.width, height: symbolSize.height)
                symbol.withSymbolConfiguration(.init(paletteColors: [.labelColor]))?.draw(in: frame)
                x += symbolSize.width
            }
            if !count.isEmpty {
                let size = count.size(withAttributes: [.font: font])
                count.draw(at: NSPoint(x: x + 4, y: (height - size.height) / 2),
                           withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
                x += countWidth
            }
            let capsule = NSRect(x: x + 5, y: 1.5, width: badgeWidth, height: height - 3)
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: capsule, xRadius: capsule.height / 2, yRadius: capsule.height / 2).fill()
            badge.draw(at: NSPoint(x: capsule.minX + 6, y: (height - badgeSize.height) / 2),
                       withAttributes: [.font: badgeFont, .foregroundColor: NSColor.white])
            return true
        }
    }
}
