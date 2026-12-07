import ChurnAPI
import SwiftUI

@main
struct PhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = PhoneModel()

    var body: some Scene {
        WindowGroup {
            Group {
                switch model.phase {
                case .ready:
                    PhoneTabs()
                default:
                    SignInView()
                }
            }
            .environment(model)
            .tint(Brand.accent)
            // Dark, like the TV app: the artwork is the colour.
            .preferredColorScheme(.dark)
            .animation(.smooth, value: model.phase)
            .task { await model.start() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Closed with something on its way: look now and then for it.
            if phase == .background { ReadyNotifications.shared.scheduleCheck(waiting: model.activeCount > 0) }
        }
        .backgroundTask(.appRefresh(ReadyNotifications.refreshTask)) {
            let waiting = await model.checkInBackground()
            await ReadyNotifications.shared.scheduleCheck(waiting: waiting)
        }
    }
}

/// Signed in: Home (watch), On its way, and Search in the tab bar's search field.
struct PhoneTabs: View {
    @Environment(PhoneModel.self) private var model
    @State private var tab: PhoneTab = .home
    @State private var focusSearch = false
    @State private var player = PhonePlayer()
    /// The sidebar's order and what's hidden, as the person arranged it.
    @AppStorage("sidebarCustomization") private var customization: TabViewCustomization
    private let notifications = ReadyNotifications.shared

    enum PhoneTab: Hashable { case home, onItsWay, downloads, search, movies, shows }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house", value: .home) {
                HomeView(showDownloads: { tab = .downloads })
            }
            .customizationID("home")
            .customizationBehavior(.disabled, for: .sidebar, .tabBar)
            Tab("On Its Way", systemImage: "shippingbox", value: .onItsWay) {
                OnItsWayView(findSomething: {
                    tab = .search
                    focusSearch = true
                })
            }
            .badge(model.activeCount)
            .customizationID("onItsWay")
            Tab("Downloads", systemImage: "arrow.down.circle", value: .downloads) {
                DownloadsView()
            }
            .badge(model.offline.downloadingCount)
            .customizationID("downloads")
            Tab(value: .search, role: .search) {
                FindView(focusSearch: $focusSearch)
            }
            .customizationID("search")
            // The whole library by kind, as in Apple's TV app: in the
            // sidebar only, so the tab bar keeps its four.
            TabSection("Library") {
                Tab("Movies", systemImage: "film", value: PhoneTab.movies) {
                    LibraryView(kind: .movies)
                }
                .customizationID("movies")
                Tab("Shows", systemImage: "tv", value: PhoneTab.shows) {
                    LibraryView(kind: .shows)
                }
                .customizationID("shows")
            }
            .customizationID("library")
            .defaultVisibility(.hidden, for: .tabBar)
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
        .onChange(of: model.playing) { _, request in
            guard let request else { return }
            player.closed = {
                model.playing = nil
                // Churn has the new position: show it in Continue Watching.
                Task { await model.refresh() }
            }
            player.present(request, client: model.client, offline: model.offline) { id in
                model.continueWatching.first { $0.id == id }?.positionTicks
            }
        }
        // A tapped "ready to watch" opens On Its Way, where it is.
        .onChange(of: notifications.opened, initial: true) { _, key in
            guard key != nil else { return }
            tab = .onItsWay
            notifications.opened = nil
        }
        // From the Live Activity.
        .onOpenURL { url in
            if url.scheme == "churn", url.host() == "on-its-way" { tab = .onItsWay }
        }
        .onChange(of: tab, initial: true) { _, tab in
            if tab == .onItsWay { notifications.clear() }
        }
        // Download progress, here and on every card, while the app is open.
        .task {
            while !Task.isCancelled {
                await model.refreshDownloads()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}
