import ChurnServerKit
import SwiftUI

/// In the menu bar only while this Mac shares its films, so it's clear that
/// something is running with no window open.
struct SharingMenuBar: Scene {
    let cinema: Cinema

    var body: some Scene {
        MenuBarExtra(isInserted: .constant(cinema.server.isSetUp && cinema.sharing)) {
            SharingMenu(cinema: cinema)
        } label: {
            switch cinema.server.state {
            case .on: Image(systemName: "popcorn.fill").accessibilityLabel(cinema.server.says)
            case .problem: Image(systemName: "exclamationmark.triangle").accessibilityLabel(cinema.server.says)
            default: Image(systemName: "popcorn").accessibilityLabel(cinema.server.says)
            }
        }
    }
}

private struct SharingMenu: View {
    let cinema: Cinema
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Text(cinema.server.says)
        if case .problem(let problem) = cinema.server.state {
            Text(problem.help)
            Button("Try Again") { Task { await cinema.retry() } }
        }
        Divider()
        Button("Open Churn") { MainWindows.show(openWindow) }
        Button("Connect a Phone or TV…") { front(); openWindow(id: "connect") }
            .disabled(cinema.server.state != .on)
        Button("Invite Someone…") { front(); openWindow(id: "invite") }
            .disabled(cinema.server.state != .on)
        Button("Show Films in Finder") { NSWorkspace.shared.open(cinema.filmsFolder) }
        Divider()
        Button("Sharing Settings…") {
            UserDefaults.standard.set("sharing", forKey: "settingsTab")
            front()
            openSettings()
        }
        Button("Quit Churn") { NSApp.terminate(nil) }
    }

    private func front() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
}

@MainActor enum MainWindows {
    /// The main window if there is one, rather than another.
    static func show(_ openWindow: OpenWindowAction) {
        NSApp.setActivationPolicy(.regular)
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        NSApp.activate()
    }
}

/// The app's own menus: updates, and the films.
struct SharingCommands: Commands {
    let cinema: Cinema
    let updates: Updates
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            UpdateButton(updates: updates)
            Divider()
            Button("Uninstall Churn…") { Task { await cinema.uninstall() } }.disabled(cinema.uninstalling)
        }
        CommandGroup(after: .newItem) {
            Button("Add Films…") { addFilms() }
                .keyboardShortcut("o")
                .disabled(!cinema.server.isSetUp)
            Button("Show Films in Finder") { NSWorkspace.shared.open(cinema.filmsFolder) }
                .disabled(!cinema.server.isSetUp)
            Divider()
            Button("Connect a Phone or TV…") { openWindow(id: "connect") }
                .disabled(cinema.server.state != .on)
            Button("Invite Someone…") { openWindow(id: "invite") }
                .disabled(cinema.server.state != .on)
        }
    }

    private func addFilms() {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true
        open.canChooseDirectories = true
        open.prompt = "Add"
        open.message = "Choose films to copy into your films folder."
        guard open.runModal() == .OK else { return }
        let urls = open.urls
        Task { await cinema.take(urls) }
    }
}
