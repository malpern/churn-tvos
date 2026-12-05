import ChurnAPI
import SwiftUI

@main
struct ChurnApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            Group {
                switch model.phase {
                case .launching:
                    ProgressView()
                case .connect, .pairing:
                    ConnectView()
                case .choosing:
                    PeopleView()
                case .ready:
                    MainView()
                }
            }
            .environment(model)
            .imageCache()
            .task { await model.start() }
            .onOpenURL { url in
                if let link = DeepLink(url: url) { model.open(link) }
            }
            // Presented while anything is playing; going on to the next episode
            // swaps what's inside without closing and reopening the cover.
            .fullScreenCover(isPresented: Binding(get: { model.playing != nil },
                                                  set: { if !$0 { model.playing = nil } })) {
                PlayerHost().environment(model)
            }
        }
    }
}

/// The player for whatever is playing now. A new request is a new player.
private struct PlayerHost: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let request = model.playing {
            PlayerScreen(request: request).id(request)
        }
    }
}
