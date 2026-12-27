import ChurnServerKit
import SwiftUI

struct MenuBarIcon: View {
    let server: HomeServer
    var body: some View {
        switch server.state {
        case .on: Image(systemName: "popcorn.fill").accessibilityLabel(server.says)
        case .problem: Image(systemName: "exclamationmark.triangle").accessibilityLabel(server.says)
        default: Image(systemName: "popcorn").accessibilityLabel(server.says)
        }
    }
}

struct ServerMenu: View {
    let cinema: Cinema
    let updates: Updates
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(cinema.server.says)
        if case .problem(let problem) = cinema.server.state {
            Text(problem.help)
            Button("Try Again") { Task { await cinema.retry() } }
        }
        Divider()
        if cinema.server.isSetUp {
            Button("Open Churn") { cinema.open() }.disabled(cinema.server.state != .on)
            Button("Connect a Phone or TV…") { show() }
            Button("Show Films in Finder") { NSWorkspace.shared.open(cinema.filmsFolder) }
            Divider()
            Toggle("Open at Login", isOn: Binding { cinema.opensAtLogin } set: { cinema.opensAtLogin = $0 })
            UpdateButton(updates: updates)
            Button("Remove Churn…") { confirmRemoval() }
        } else {
            Button("Continue Setup…") { show() }
            UpdateButton(updates: updates)
        }
        Divider()
        Button("Quit Churn Server") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate()
    }

    private func confirmRemoval() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Remove Churn from this Mac?"
        alert.informativeText = "Your films stay where they are. Churn’s sign-ins, settings and everyone’s place in what they’re watching are deleted for good."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        Task { await cinema.remove() }
    }
}
