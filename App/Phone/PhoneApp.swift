import AppIntents
import ChurnAPI
import Network
import SwiftUI

@main
struct PhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: PhoneModel

    init() {
        let model = PhoneModel()
        _model = State(initialValue: model)
        // Siri, Shortcuts and Spotlight reach the app through the same model.
        AppDependencyManager.shared.add(dependency: model)
    }

    private var wantsPhoneChecks: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && model.phase == .ready && !UnitTests.running && !model.demoMode
    }

    private static func permitsDownloads(_ path: NWPath) -> Bool {
        path.status == .satisfied && path.usesInterfaceType(.wifi)
            && !path.isExpensive && !path.isConstrained && !path.usesInterfaceType(.cellular)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch model.phase {
                case .ready:
                    PhoneTabs()
                        .signsInWaitingDevices()
                        .showsTVPlay()
                default:
                    SignInView()
                        // "Open Churn" on the page the code on a Mac leads to.
                        .onOpenURL { if let invitation = Invitation(url: $0) { model.accept(invitation) } }
                }
            }
            .environment(model)
            .tint(Brand.accent)
            // Dark, like the TV app: the artwork is the colour.
            .preferredColorScheme(.dark)
            .animation(.smooth, value: model.phase)
            // Here, not on a button: finding a download can outlast its page.
            .sensoryFeedback(trigger: model.outcome) { _, outcome in
                outcome.map { $0.succeeded ? .success : .error }
            }
            .task { if !UnitTests.running { await model.start() } }
            .task(id: model.phase == .ready && scenePhase == .active) {
                guard !UnitTests.running, UIDevice.current.userInterfaceIdiom == .phone,
                      model.phase == .ready, scenePhase == .active else { return }
                while !Task.isCancelled {
                    await model.checkQueuedDownloads()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
            .onChange(of: model.downloadWiFi) { _, wifi in
                if wifi, scenePhase == .active, !UnitTests.running, UIDevice.current.userInterfaceIdiom == .phone {
                    Task { await model.checkQueuedDownloads() }
                }
            }
            .task {
                for await path in NWPathMonitor() {
                    model.downloadWiFi = !model.demoMode && Self.permitsDownloads(path)
                    model.offline.onCellular = path.status == .satisfied
                        && (path.isExpensive || path.usesInterfaceType(.cellular))
                }
            }
        }
        // A keyboard on iPad: the shortcuts its apps share, listed when
        // ⌘ is held and in the menu bar.
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh") { Task { await model.refresh() } }
                    .keyboardShortcut("r")
                    .disabled(model.phase != .ready)
                Button("Search") { model.searchRequested += 1 }
                    .keyboardShortcut("f")
                    .disabled(model.phase != .ready)
                PlayTrailerCommand()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Closed with something on its way: look now and then for it.
            if phase == .background { ReadyNotifications.shared.scheduleCheck(waiting: model.activeCount > 0 || wantsPhoneChecks) }
            if phase == .active { Task { await model.becameActive() } }
        }
        .backgroundTask(.appRefresh(ReadyNotifications.refreshTask)) {
            await refreshInBackground()
        }
    }

    @MainActor
    private func refreshInBackground() async {
        // On a cold launch the window may not exist. Restore before
        // evaluating wantsPhoneChecks and before any library network work.
        await model.restoreBackgroundSession()
        // Reserve the next opportunity first. Ready-to-watch alerts take
        // priority over starting new transfers in the remaining time.
        if wantsPhoneChecks { ReadyNotifications.shared.scheduleCheck(waiting: true) }
        let waiting = await model.checkBackgroundArrivals()
        if !wantsPhoneChecks {
            ReadyNotifications.shared.scheduleCheck(waiting: waiting)
            return
        }
        guard !Task.isCancelled else { return }
        if wantsPhoneChecks {
            // On a background launch the window's path monitor may not exist.
            for await path in NWPathMonitor() {
                model.downloadWiFi = !model.demoMode && Self.permitsDownloads(path)
                break
            }
            await model.checkQueuedDownloads(until: .now.advanced(by: .seconds(8)))
        }
    }
}

/// Signed in: Home, Discover, Downloads and Search.
struct PhoneTabs: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tab: PhoneTab = .home
    @State private var downloadSection: DownloadSection = .onItsWay
    @State private var focusSearch = false
    @State private var player = PhonePlayer()
    @State private var homePath: [Page] = []
    @State private var query = ""
    /// The sidebar's order and what's hidden, as the person arranged it.
    @AppStorage("sidebarCustomization") private var customization: TabViewCustomization
    private let notifications = ReadyNotifications.shared

    enum PhoneTab: Hashable { case home, discover, downloads, search, movies, shows }

    var body: some View {
        TabView(selection: Binding(get: { tab }, set: choose)) {
            Tab("Home", systemImage: "house", value: .home) {
                HomeView(path: $homePath, showDownloads: { showDownloads(.onDevice) })
            }
            .customizationID("home")
            .customizationBehavior(.disabled, for: .sidebar, .tabBar)
            Tab("Discover", systemImage: "sparkles", value: .discover) {
                NavigationStack {
                    DiscoverPage()
                        .opensPages()
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) { AccountMenu() }
                        }
                }
                .discoverMetrics()
                .screenLayout()
            }
            .customizationID("discover")
            Tab("Downloads", systemImage: "arrow.down.circle", value: .downloads) {
                DownloadsView(section: $downloadSection) {
                    tab = .search
                    focusSearch = true
                }
                .screenLayout()
            }
            .badge(model.activeCount + model.offline.downloadingCount + model.movieInbox.count + model.episodeSaves.count)
            // Not the old Downloads tab's ID: hiding that one mustn't hide the queue.
            .customizationID("allDownloads")
            Tab(value: .search, role: .search) {
                // Set out here, not inside each view: a view's own
                // environment comes from above it.
                FindView(focusSearch: $focusSearch, query: $query)
                    .screenLayout()
            }
            .customizationID("search")
            // The whole library by kind, as in Apple's TV app: only where
            // there is a sidebar. A phone's tab bar ignores "hidden in the
            // tab bar", so on a phone they would crowd it; there Home's
            // shelves have the same titles.
            if sizeClass == .regular {
                TabSection("Library") {
                    Tab("Movies", systemImage: "film", value: PhoneTab.movies) {
                        LibraryView(kind: .movies)
                            .screenLayout()
                    }
                    .customizationID("movies")
                    .defaultVisibility(.hidden, for: .tabBar)
                    Tab("Shows", systemImage: "tv", value: PhoneTab.shows) {
                        LibraryView(kind: .shows)
                            .screenLayout()
                    }
                    .customizationID("shows")
                    .defaultVisibility(.hidden, for: .tabBar)
                }
                .customizationID("library")
                .defaultVisibility(.hidden, for: .tabBar)
            }
        }
        // A tab bar on a phone; on a large screen it can open as a sidebar.
        .tabViewStyle(.sidebarAdaptable)
        .tabViewCustomization($customization)
        .tabViewSidebarHeader {
            Text("Churn")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Brand.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: Binding(
            get: { model.offline.storagePrompt != nil },
            set: { if !$0 { model.offline.dismissStoragePrompt() } }
        )) {
            if let prompt = model.offline.storagePrompt {
                DownloadStorageSheet(prompt: prompt, makeRoom: { model.makeRoom(for: prompt) }) {
                    model.offline.dismissStoragePrompt()
                }
            }
        }
        .onChange(of: model.playCount) {
            guard let request = model.playing else { return }
            model.stopPlayer = { [player] in player.stop() }
            player.closed = { [unowned player] in
                model.playing = nil
                // Once Churn has the new position, show it in Continue Watching.
                Task { [report = player.lastReport] in
                    await report?.value
                    await model.refresh()
                    await model.ratings.ask(in: model.library) { model.playing != nil }
                }
            }
            player.watched = { model.ratings.watched($0) }
            player.present(request, client: model.client, offline: model.offline, churnPosition: { id in
                model.continueWatching.first { $0.id == id }?.positionTicks
            }, tmdbId: { id in model.movies.first { $0.id == id }?.tmdbId })
        }
        .onChange(of: model.searchRequested) {
            tab = .search
            focusSearch = true
        }
        // A tapped "ready to watch" opens what is ready.
        .onChange(of: notifications.opened, initial: true) { _, key in
            guard let key else { return }
            model.openReady(key)
            notifications.opened = nil
        }
        .modifier(Arrivals(tab: $tab, homePath: $homePath, query: $query,
                           showOnItsWay: { showDownloads(.onItsWay) }))
        // Folded to a phone on Movies or Shows: those tabs are gone, so Home.
        .onChange(of: sizeClass) { _, size in
            if size != .regular, tab == .movies || tab == .shows { tab = .home }
        }
        .onChange(of: tab == .downloads && downloadSection == .onItsWay, initial: true) { _, showingArrivals in
            if showingArrivals { notifications.clear() }
        }
        // Clear of a phone's tab bar.
        .asksForRatings(above: sizeClass == .regular ? 24 : 72)
        .saysWhenWatchLaterFails(model.watchLater)
        // Download progress, here and on every card, while the app is open.
        .task {
            while !Task.isCancelled {
                await model.refreshDownloads()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// A tab someone tapped. Links and notifications name their own section.
    private func choose(_ chosen: PhoneTab) {
        if chosen == .downloads, tab != .downloads {
            downloadSection = downloadSection.opening(queueIsEmpty: model.arrivals.items.isEmpty,
                                                      deviceIsEmpty: model.offline.shelf.titles.isEmpty && model.movieInbox.isEmpty && model.episodeSaves.isEmpty,
                                                      reachable: model.reachable)
        }
        tab = chosen
    }

    private func showDownloads(_ section: DownloadSection) {
        downloadSection = section
        tab = .downloads
    }
}

/// Where a link, Siri, Spotlight or Handoff asks the app to go.
private struct Arrivals: ViewModifier {
    @Environment(PhoneModel.self) private var model
    @Binding var tab: PhoneTabs.PhoneTab
    @Binding var homePath: [Page]
    @Binding var query: String
    let showOnItsWay: () -> Void

    func body(content: Content) -> some View {
        content
            // From the Live Activity, and churn://play and churn://title links.
            .onOpenURL { url in
                if let link = DeepLink(url: url) { model.open(link) }
                // Signed in already, which the link's page can't know: says so.
                else if let invitation = Invitation(url: url) { model.accept(invitation) }
                else if url.scheme == DeepLink.scheme, url.host() == "on-its-way" { showOnItsWay() }
            }
            // SharePlay: what the group picks opens here (WatchTogether.swift).
            .task { if !UnitTests.running { SharePlay.shared.listen { model.open($0) } } }
            // Handoff from a Mac or another iPhone or iPad.
            .onContinueUserActivity(ChurnActivity.titleType, perform: carryOn)
            .onContinueUserActivity(ChurnActivity.watchingType, perform: carryOn)
            .onChange(of: model.destination, initial: true) { _, destination in
                guard let destination else { return }
                go(destination)
                model.destination = nil
            }
    }

    private func carryOn(_ activity: NSUserActivity) {
        _ = model.continueActivity(type: activity.activityType, userInfo: activity.userInfo)
    }

    private func go(_ destination: Destination) {
        switch destination {
        case let .page(item):
            tab = .home
            homePath = [.title(item)]
        case let .search(term):
            query = term
            tab = .search
        case .onItsWay:
            showOnItsWay()
        }
    }
}
