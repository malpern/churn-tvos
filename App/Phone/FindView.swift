import ChurnAPI
import SwiftUI

/// Search shows the library first, followed by movies and shows available to request.
struct FindView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    /// Set by On its way's Find Something New: put the cursor in the field.
    @Binding var focusSearch: Bool
    @FocusState private var searchFocused: Bool
    /// What's in the field; Siri's "Search Churn for…" fills it too.
    @Binding var query: String
    @State private var search = TitleSearch()

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let matches = search.matches(trimmed, in: model.library, canDownload: model.canDownload)
        NavigationStack {
            Group {
                if model.isOffline, matches.isEmpty {
                    NeedsConnection("Search needs a connection.")
                } else if trimmed.isEmpty {
                    ContentUnavailableView {
                        if model.canDownload { Label("Find Something New", systemImage: "sparkle.magnifyingglass") }
                        else { Label("Search Your Library", systemImage: "magnifyingglass") }
                    } description: {
                        if model.canDownload { Text("Tap a movie to preview it or a show to choose seasons and episodes.") }
                        else { Text("Movies, shows and the people in them.") }
                    }
                } else {
                    results(matches)
                }
            }
            .navigationTitle("Search")
            .opensPages()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { AccountMenu() }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text("Movies, shows and people"))
            .searchFocused($searchFocused)
            // The keyboard's Search key puts the keyboard away, so all the
            // results show; they appear as you type anyway.
            .onSubmit(of: .search) { searchFocused = false }
        }
        .onChange(of: focusSearch, initial: true) { _, wanted in
            guard wanted else { return }
            searchFocused = true
            focusSearch = false
        }
        .task(id: TitleSearch.Question(text: trimmed, online: !model.isOffline)) {
            await search.search(trimmed, using: model)
        }
    }

    /// What was found: the library first, then titles Churn can get. Someone
    /// searched for by name comes before both.
    private func results(_ matches: SearchMatches) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let name = matches.didYouMean {
                    DidYouMeanLine(name: name) {
                        query = $0
                        searchFocused = false
                    }
                    .padding(.horizontal, layout.margin)
                }
                if matches.peopleFirst {
                    PeopleFound(people: matches.people, films: search.films(for: matches))
                }
                grid("In Your Library", matches.inLibrary) { LibraryCard(item: $0) }
                grid("Closest in Your Library", matches.closest) { LibraryCard(item: $0) }
                if !matches.peopleFirst {
                    PeopleFound(people: matches.people, films: nil)
                }
                grid("Get Something New", matches.elsewhere) { ResultCard(result: $0) }
                if let guide = matches.guide { GuideOfferCard(offer: guide).padding(.horizontal, layout.margin) }
                if model.isOffline {
                    Label("You're offline, so this is only what's in your library.", systemImage: "wifi.slash")
                        .font(.footnote).foregroundStyle(Brand.quiet)
                        .padding(.horizontal, layout.margin)
                } else if let problem = search.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Brand.quiet)
                        .padding(.horizontal, layout.margin)
                }
            }
            .padding(.bottom, 24)
            .discoverMetrics()
        }
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            if matches.isEmpty {
                if !search.isAnswered(trimmed), search.problem == nil {
                    ProgressView()
                } else if search.problem == nil {
                    ContentUnavailableView.search(text: trimmed)
                }
            }
        }
    }

    @ViewBuilder
    private func grid<Item: Identifiable>(_ title: LocalizedStringKey, _ items: [Item],
                                          @ViewBuilder card: @escaping (Item) -> some View) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ShelfTitle(title)
                LazyVGrid(columns: layout.gridColumns, spacing: layout.gridSpacing.down) {
                    ForEach(items) { card($0) }
                }
            }
            .padding(.horizontal, layout.margin)
        }
    }
}

/// A title the household has, opening its page to play it.
struct LibraryCard: View {
    @Environment(PhoneModel.self) private var model
    let item: ChurnAPI.LibraryItem

    var body: some View {
        NavigationLink(value: Page.title(item)) {
            PosterCard(url: model.image(item.imageUrl) ?? model.image(item.id, width: 300), title: item.name,
                       symbol: item.type == .movie ? "film" : "tv", status: nil) {
                Text(item.year.map(String.init) ?? "").foregroundStyle(Brand.quiet)
            }
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .libraryContextMenu(item)
        .accessibilityElement(children: .combine)
        .dimmed(!model.playsNow(item))
    }
}

/// Who is signed in, and signing out.
struct AccountMenu: View {
    @Environment(PhoneModel.self) private var model
    @State private var showingSettings = false

    var body: some View {
        Menu {
            if let user = model.user {
                Text(verbatim: user.name)
            }
            if let host = model.churnName {
                Text(verbatim: host)
            }
            Toggle("Captions", systemImage: "captions.bubble", isOn: CaptionsChoice.shared.binding)
            Button("Settings…", systemImage: "gearshape") { showingSettings = true }
            Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                model.signOut()
            }
        } label: {
            Image(systemName: "person.crop.circle")
                .accessibilityLabel(Text("Account"))
        }
        .sheet(isPresented: $showingSettings) { PhoneSettings() }
    }
}
