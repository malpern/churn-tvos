import ChurnAPI
import SwiftUI

/// What the signed-in person means to watch. The same in every app.
@MainActor @Observable
final class WatchLater {
    /// Newest first. Nil until Churn has said, and always with a Churn too old
    /// for it: then no app offers it.
    private(set) var titles: [SearchResult]?
    /// The title whose change couldn't be saved.
    var unsaved: SearchResult?
    @ObservationIgnored private var client: ChurnClient?
    /// Counts changes made here, so an older answer doesn't undo a newer one.
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// What Churn last said the list is: what a failed change goes back to.
    @ObservationIgnored private var confirmed: [SearchResult] = []
    /// The latest change to each title.
    @ObservationIgnored private var latest: [String: Int] = [:]

    func clear() {
        titles = nil
        unsaved = nil
        client = nil
        saving = nil
        confirmed = []
        latest = [:]
        changes += 1
    }

    func load(_ client: ChurnClient) async {
        self.client = client
        let before = changes
        // Out of reach: what's known stays.
        guard let found = try? await client.watchLater(), before == changes else { return }
        titles = found
        confirmed = found
    }

    func offers(_ title: SearchResult) -> Bool { titles != nil && title.canWatchLater }

    func has(_ title: SearchResult) -> Bool { titles?.contains { $0.key == title.key } == true }

    /// Shows at once, and goes back if Churn couldn't save it. Saved one after
    /// another, so the last press is the one kept.
    @discardableResult
    func toggle(_ title: SearchResult) -> Task<Void, Never> {
        guard let client, let shown = titles else { return Task {} }
        let save = !has(title)
        changes += 1
        let (change, earlier) = (changes, saving)
        latest[title.key] = change
        unsaved = nil
        titles = (save ? [title] : []) + shown.filter { $0.key != title.key }
        let task = Task {
            await earlier?.value
            let saved = try? await client.watchLater(title, save)
            // Signed out meanwhile.
            guard self.client == client else { return }
            if let saved { confirmed = saved }
            if saved == nil, latest[title.key] == change { unsaved = title }
            if change == changes { titles = confirmed }
        }
        saving = task
        return task
    }
}

/// A bookmark, filled once the title is saved. Nothing at all when this Churn
/// or this title can't be saved.
struct WatchLaterButton: View {
    #if os(tvOS)
    @Environment(AppModel.self) private var model
    #else
    @Environment(PhoneModel.self) private var model
    #endif
    let title: SearchResult
    /// With its name, where there's room and no other bookmark-sized buttons beside it.
    var named = false
    @State private var presses = 0

    var body: some View {
        if model.watchLater.offers(title) {
            let saved = model.watchLater.has(title)
            Button {
                presses += 1
                model.watchLater.toggle(title)
            } label: {
                Label("Watch Later", systemImage: saved ? "bookmark.fill" : "bookmark")
                    .contentTransition(.symbolEffect(.replace))
                    .labelStyle(OneOf(named: named))
            }
            .accessibilityLabel(Text("Watch Later"))
            .accessibilityAddTraits(saved ? .isSelected : [])
            #if os(iOS)
            .sensoryFeedback(.impact(weight: .light), trigger: presses)
            #elseif os(macOS)
            .help(saved ? Text("Remove from Watch Later") : Text("Watch Later"))
            #endif
        }
    }

    private struct OneOf: LabelStyle {
        let named: Bool
        func makeBody(configuration: Configuration) -> some View {
            if named {
                Label { configuration.title } icon: { configuration.icon }.labelStyle(.titleAndIcon)
            } else {
                configuration.icon
            }
        }
    }
}

/// The same, in a title's menu.
struct WatchLaterMenuItem: View {
    #if os(tvOS)
    @Environment(AppModel.self) private var model
    #else
    @Environment(PhoneModel.self) private var model
    #endif
    let title: SearchResult

    var body: some View {
        if model.watchLater.offers(title) {
            let saved = model.watchLater.has(title)
            Button(saved ? "Remove from Watch Later" : "Watch Later",
                   systemImage: saved ? "bookmark.slash" : "bookmark") { model.watchLater.toggle(title) }
        }
    }
}

extension View {
    /// Says so when a change to the list couldn't be saved.
    func saysWhenWatchLaterFails(_ list: WatchLater) -> some View {
        alert("Couldn't Change Watch Later", isPresented: Binding { list.unsaved != nil } set: { if !$0 { list.unsaved = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Churn didn't answer. Try again in a moment.")
        }
    }
}
