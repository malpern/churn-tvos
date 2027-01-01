import ChurnAPI
import SwiftUI

/// All the household's movies, or all its shows, in a grid. On a large
/// screen these sit under Library in the sidebar, as in Apple's TV app; a
/// phone reaches the same titles from Home's shelves.
struct LibraryView: View {
    enum Kind { case movies, shows }

    let kind: Kind

    var body: some View {
        NavigationStack { LibraryPage(kind: kind).opensPages() }
    }
}

struct LibraryPage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let kind: LibraryView.Kind
    @State private var browse = LibraryBrowse()

    var body: some View {
        let items = kind == .movies ? model.movies : model.shows
        let shown = browse.results(in: items, userID: model.user?.id)
        ScrollView {
            if !items.isEmpty {
                LibraryControls(browse: $browse, items: items, userID: model.user?.id, count: shown.count)
                    .padding(.horizontal, layout.margin)
                if shown.isEmpty { NoLibraryMatches(browse: $browse) }
            }
            LazyVGrid(columns: layout.gridColumns, spacing: layout.gridSpacing.down) {
                ForEach(shown) { LibraryCard(item: $0) }
            }
            .padding(.horizontal, layout.margin)
            .padding(.bottom, 24)
        }
        .overlay {
            if items.isEmpty, model.isOffline {
                NeedsConnection("Your library needs a connection.")
            } else if items.isEmpty, !model.reachable, model.library.isEmpty {
                WaitingForChurn()
            } else if items.isEmpty {
                ContentUnavailableView(kind == .movies ? "No Movies Yet" : "No Shows Yet",
                                       systemImage: kind == .movies ? "film" : "tv",
                                       description: Text("They appear here once they're in Churn's library."))
            }
        }
        .refreshesWhenPulled { await model.refresh() }
        .navigationTitle(kind == .movies ? "Movies" : "Shows")
        .onChange(of: model.user?.id) { previous, _ in browse.accountChanged(from: previous) }
        .searchable(text: $browse.query, prompt: "Search Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { AccountMenu() }
        }
    }
}
