import ChurnAPI
import SwiftUI

@main
struct PhoneApp: App {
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
    }
}

/// Signed in: Home (watch), On its way, and Search in the tab bar's search field.
struct PhoneTabs: View {
    @Environment(PhoneModel.self) private var model
    @State private var tab: PhoneTab = .home
    @State private var focusSearch = false
    @State private var player = PhonePlayer()

    enum PhoneTab: Hashable { case home, onItsWay, downloads, search }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house", value: .home) {
                HomeView(showDownloads: { tab = .downloads })
            }
            Tab("On Its Way", systemImage: "arrow.down.circle", value: .onItsWay) {
                OnItsWayView(findSomething: {
                    tab = .search
                    focusSearch = true
                })
            }
            .badge(model.activeCount)
            Tab("Downloads", systemImage: "square.and.arrow.down", value: .downloads) {
                DownloadsView()
            }
            .badge(model.offline.downloadingCount)
            Tab(value: .search, role: .search) {
                FindView(focusSearch: $focusSearch)
            }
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
        // Download progress, here and on every card, while the app is open.
        .task {
            while !Task.isCancelled {
                await model.refreshDownloads()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}
