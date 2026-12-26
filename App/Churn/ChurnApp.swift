import AppIntents
import ChurnAPI
import SwiftUI

@main
struct ChurnApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: AppModel
    /// One of these at a time: a second one can be lost while the first is
    /// still leaving the screen.
    @State private var playerShown = false
    @State private var questionShown = false

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        // Siri's PlayInChurnIntent runs in the app and acts on the same model.
        AppDependencyManager.shared.add(dependency: model)
        #if DEBUG
        // Siri isn't in the simulator: launch with CHURN_SPOKEN=<title> to try the same path.
        if let term = ProcessInfo.processInfo.environment["CHURN_SPOKEN"], !term.isEmpty {
            model.playSpoken(term)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if IntroPlayer.preview {
                    ConnectView()
                } else {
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
            }
            .overlay { if model.phase == .ready { ArrivalBanner() } }
            .asksAboutPhones(model.phones)
            .saysWhenWatchLaterFails(model.watchLater)
            .environment(model)
            .imageCache()
            .onChange(of: scenePhase == .active && model.phase == .ready, initial: true) { _, listening in
                if !UnitTests.running { model.hearPhones(listening) }
            }
            .task { if !UnitTests.running { await model.start() } }
            .task(id: scenePhase) {
                guard scenePhase == .active, !UnitTests.running else { return }
                await model.becameActive()
            }
            .onOpenURL { url in
                if let link = DeepLink(url: url) { model.open(link) }
            }
            // SharePlay: what the group picks opens here (WatchTogether.swift).
            .task { if !UnitTests.running { SharePlay.shared.listen { model.open($0) } } }
            // Presented while anything is playing; going on to the next episode
            // swaps what's inside without closing and reopening the cover.
            .fullScreenCover(isPresented: Binding(get: { model.playing != nil && !questionShown },
                                                  set: { if !$0 { model.playing = nil } }),
                             onDismiss: { playerShown = false }) {
                PlayerHost().environment(model).onAppear { playerShown = true }
            }
            .sheet(item: Binding(get: { playerShown ? nil : model.ratings.asking },
                                 set: { if $0 == nil { model.ratings.doneAsking() } }),
                   onDismiss: { questionShown = false }) { item in
                RatingQuestionSheet(item: item).environment(model).onAppear { questionShown = true }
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
