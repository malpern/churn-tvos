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
            .fullScreenCover(item: $model.playing) { request in
                PlayerScreen(request: request)
                    .environment(model)
            }
        }
    }
}
