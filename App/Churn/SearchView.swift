import ChurnAPI
import SwiftUI

/// Search: titles in the library first, which play, then titles Churn could
/// get. Someone searched for by name comes before both. Typing with a remote
/// is slow, so what could be meant is under the keyboard throughout: what was
/// opened before, then ways to finish what is typed.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var search = TitleSearch()
    @FocusState private var focused: String?
    /// The card focused last. It is the one opened, when Search gives way to a page.
    @State private var last: String?
    /// Not its title: a director's guide shares that with the director.
    private static let guideCard = "guide-offer"

    private var trimmed: String { model.searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        @Bindable var model = model
        let matches = search.matches(trimmed, in: model.library, canDownload: model.canDownload)
        let films = search.films(for: matches)
        ScrollView {
            SearchResults {
                if trimmed.isEmpty, !model.recentSearches.names.isEmpty {
                    Button("Clear Recent Searches") { model.recentSearches.clear() }
                }
                if let name = matches.didYouMean {
                    Button { model.searchText = name } label: {
                        Text("Did you mean \(Text(verbatim: name).fontWeight(.bold))?")
                    }
                }
                if matches.peopleFirst { people(matches) }
                if let films, !films.library.isEmpty {
                    Shelf(title: Text("\(films.person.name) in your library")) {
                        ForEach(films.library) { PosterCard(item: $0).focused($focused, equals: $0.name) }
                    }
                }
                if let films, !films.more.results.isEmpty {
                    Shelf(title: Text("More from \(films.person.name)")) { cards(films.more.results) }
                }
                library("In your library", matches.inLibrary)
                library("Closest in your library", matches.closest)
                if !matches.peopleFirst { people(matches) }
                if !matches.elsewhere.isEmpty {
                    Shelf("Not in your library") { cards(matches.elsewhere) }
                }
                if let guide = matches.guide {
                    GuideOfferCard(offer: guide).focused($focused, equals: Self.guideCard)
                }
                if let problem = search.problem {
                    Text(problem).foregroundStyle(.secondary)
                }
                if !trimmed.isEmpty, matches.isEmpty, search.isAnswered(trimmed) {
                    ContentUnavailableView.search(text: trimmed)
                }
            }
        }
        .searchable(text: $model.searchText, prompt: Text("Movies, shows and people"))
        .searchSuggestions {
            ForEach(trimmed.isEmpty ? model.recentSearches.names : matches.suggestions, id: \.self) { name in
                Text(verbatim: name).searchCompletion(name)
            }
        }
        .onChange(of: focused) { if let focused { last = focused } }
        .onChange(of: trimmed) { last = nil }
        .onDisappear {
            // Leaving for another tab isn't opening anything.
            if model.tab == .search, let last {
                model.recentSearches.add(last == Self.guideCard ? matches.guide?.title ?? trimmed : last)
            }
        }
        .task(id: trimmed) { await search.search(trimmed, client: model.client, pause: .milliseconds(400)) }
        .watchesDownloads()
    }

    @ViewBuilder
    private func library(_ title: LocalizedStringKey, _ items: [LibraryItem]) -> some View {
        if !items.isEmpty {
            Shelf(title) { ForEach(items) { PosterCard(item: $0).focused($focused, equals: $0.name) } }
        }
    }

    private func cards(_ results: [SearchResult]) -> some View {
        ForEach(results) { TitleCard(result: $0).focused($focused, equals: $0.title) }
    }

    @ViewBuilder
    private func people(_ matches: SearchMatches) -> some View {
        if !matches.people.isEmpty {
            Shelf("People") {
                ForEach(matches.people) { PersonCard(person: $0).focused($focused, equals: $0.name) }
            }
        }
    }
}

/// The keyboard splits Search into two panes. Keep the focus lift and shadow
/// inside the results pane even when the first or last poster is selected.
struct SearchResults<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 56) { content }
            .padding(.horizontal, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
