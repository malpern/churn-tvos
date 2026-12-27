import AppKit
import ChurnServerKit
import SwiftUI

@main
struct ChurnServerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Churn Server", id: "main") {
            MainWindow(cinema: delegate.cinema)
                .onAppear { NSApp.setActivationPolicy(.regular) }
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(delegate.cinema.server.isSetUp ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) { UpdateButton(updates: delegate.updates) }
        }

        MenuBarExtra {
            ServerMenu(cinema: delegate.cinema, updates: delegate.updates)
        } label: {
            MenuBarIcon(server: delegate.cinema.server)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let cinema = Cinema()
    let updates = Updates()
    private var knocks: KnockPanel?

    func applicationDidFinishLaunching(_: Notification) {
        knocks = KnockPanel(door: cinema.door)
        if cinema.server.isSetUp { Task { await cinema.start() } }
    }

    /// Quitting, logging out, shutting down and updating all come through
    /// here, so the databases are always closed properly first.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard cinema.server.needsStopping else { return .terminateNow }
        Task {
            await cinema.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { false }
}
