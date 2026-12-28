import AppIntents
import ChurnAPI
import SwiftUI
import UserNotifications

/// Churn for Mac: the iPhone and iPad app's model (`PhoneModel`) and ChurnKit,
/// in Mac windows. A sidebar window to browse and find, a window per title
/// or player when wanted, Settings, the menu bar's commands, and On Its Way
/// in the menu bar while something is on its way.
@main
struct MacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @State private var model: PhoneModel
    @AppStorage(MenuBarOnItsWay.key) private var showInMenuBar = true
    #if SHARES_FILMS
    @State private var cinema: Cinema
    #endif

    init() {
        #if SHARES_FILMS
        // Before there is a window, or the opening would start behind it.
        if !UnitTests.running { MoveToApplications.offer() }
        #endif
        let model = PhoneModel()
        _model = State(initialValue: model)
        #if SHARES_FILMS
        model.asksBeforeKnocking = true
        let cinema = Cinema(model: model)
        _cinema = State(initialValue: cinema)
        MacAppDelegate.cinema = cinema
        model.asksElsewhere = { [weak cinema] in cinema?.asksWhoMayComeIn ?? false }
        #endif
        // Siri, Shortcuts and Spotlight reach the app through the same model.
        AppDependencyManager.shared.add(dependency: model)
        guard !UnitTests.running else { return }
        Task { @MainActor in
            await model.start()
            // Download progress and arrivals, for as long as the app runs:
            // the menu bar and notifications keep up with no window open.
            while !Task.isCancelled {
                if model.phase == .ready { await model.refreshDownloads() }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    var body: some Scene {
        WindowGroup("Churn", id: "main") {
            MacRootView()
                .environment(model)
                #if SHARES_FILMS
                .environment(cinema)
                #endif
                .tint(Brand.accent)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            MacCommands(model: model)
            #if SHARES_FILMS
            SharingCommands(cinema: cinema, updates: appDelegate.updates)
            #endif
        }

        // A title in a window of its own: Open in New Window, or a ⌘-click.
        WindowGroup("Title", id: "title", for: String.self) { $itemId in
            MacTitleWindow(itemId: itemId)
                .environment(model)
                .tint(Brand.accent)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 900, height: 700)
        .handlesExternalEvents(matching: [])
        // Opened from a title, not from File ▸ New.
        .commandsRemoved()

        // The player, one window per title playing.
        WindowGroup("Player", id: "player", for: PlayRequest.self) { $request in
            if let request {
                MacPlayerWindow(request: request)
                    .environment(model)
                    .preferredColorScheme(.dark)
            }
        }
        .defaultSize(width: 1280, height: 720)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        // Brought back at launch it's black, before there's a server to play
        // from, and Play then only finds that window again.
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()

        Settings {
            MacSettings()
                .environment(model)
                #if SHARES_FILMS
                .environment(cinema)
                #endif
                .tint(Brand.accent)
                // Like every other window, and the lamp's peach needs the dark.
                .preferredColorScheme(.dark)
        }

        // Like a Live Activity: there while something is on its way.
        MenuBarExtra(isInserted: Binding(
            get: { showInMenuBar && model.phase == .ready && model.activeCount > 0 },
            // Also called when it goes because nothing is on its way any more:
            // only someone dragging it out of the menu bar turns it off.
            set: { if !$0, model.phase == .ready, model.activeCount > 0 { showInMenuBar = false } })) {
            MenuBarOnItsWay()
                .environment(model)
                .tint(Brand.accent)
        } label: {
            Label("On Its Way", systemImage: "shippingbox")
        }
        .menuBarExtraStyle(.window)

        #if SHARES_FILMS
        // Only on Macs that share their films.
        SharingMenuBar(cinema: cinema)

        Window("Connect a Phone or TV", id: "connect") {
            ConnectView().environment(cinema).preferredColorScheme(.dark)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()

        Window("Invite Someone", id: "invite") {
            InviteView().environment(cinema).tint(Brand.accent).preferredColorScheme(.dark)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()
        #endif
    }
}

/// The menu bar's commands for the front window.
struct MacCommands: Commands {
    let model: PhoneModel
    @FocusedValue(\.navigator) private var navigator
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        SidebarCommands()
        ToolbarCommands()
        // There's no help book to open; the menu still searches the menus.
        CommandGroup(replacing: .help) {}
        CommandGroup(after: .appSettings) {
            Button("Sign Out of Churn") { model.signOut() }
                .disabled(model.phase != .ready)
        }
        CommandGroup(after: .toolbar) {
            Button("Refresh") { Task { await model.refresh() } }
                .keyboardShortcut("r")
                .disabled(model.phase != .ready)
            PlayTrailerCommand()
        }
        CommandGroup(after: .textEditing) {
            Button(model.canDownload ? "Find Something New…" : "Find…") { navigator?.show(.find) }
                .keyboardShortcut("f")
                .disabled(navigator == nil || model.phase != .ready)
        }
        CommandMenu("Go") {
            ForEach(MacNavigator.Section.allCases.filter { model.canDownload || !$0.isForGetting }) { section in
                Button(String(localized: section.title)) { navigator?.show(section) }
                    .keyboardShortcut(section.key)
            }
            .disabled(navigator == nil || model.phase != .ready)
            Divider()
            Button("Back to Top") { navigator?.popToTop() }
                .keyboardShortcut(.upArrow, modifiers: [.command, .shift])
                .disabled(navigator == nil)
        }
    }
}

/// Sets the notification delegate before launch finishes, so a click on a
/// "ready to watch" notice that launches the app is heard.
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    #if SHARES_FILMS
    static var cinema: Cinema?
    let updates = Updates()
    private var knocks: KnockPanel?

    func applicationDidFinishLaunching(_: Notification) {
        MoveToApplications.openWindowIfAsked()
        guard let cinema = Self.cinema else { return }
        knocks = KnockPanel(door: cinema.door)
        guard cinema.server.isSetUp, cinema.sharing else { return }
        Task { await cinema.start() }
        // Opened by logging in: share quietly, with no window in the way.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
            NSApp.setActivationPolicy(.accessory)
            for window in NSApp.windows where window.identifier?.rawValue.hasPrefix("main") == true { window.close() }
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        return true
    }

    /// Quitting, logging out, shutting down and updating all come through
    /// here, so the databases are always closed properly first.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard let cinema = Self.cinema, cinema.server.needsStopping else { return .terminateNow }
        Task {
            await cinema.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    #endif

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The windows macOS brings (choosing a folder, a warning, an update)
        // match Churn's own, which are always dark.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        guard !UnitTests.running else { return }
        UNUserNotificationCenter.current().delegate = ReadyNotifications.shared
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        RemotePush.shared.received(deviceToken)
    }

    /// Closing the last window leaves Churn running, for the menu bar and
    /// notifications, as Music and TV do.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
