import ChurnAPI
import SwiftUI

// The pages of the main window. The cards (`PosterCard`, `ResultCard`, their
// badges and status lines) are the iPhone and iPad app's; the pages around
// them are laid out for a Mac window.

private let posterColumns = [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 22, alignment: .top)]

/// Watching first, as on the TV and iPhone: what's in progress, then the
/// library in shelves.
struct MacHomePage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(MacNavigator.self) private var navigator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if !model.library.isEmpty { ConnectionLine().padding(.horizontal, 24) }
                if !model.continueWatching.isEmpty {
                    MacShelf("Continue Watching") {
                        ForEach(model.continueWatching) { MacContinueCard(item: $0) }
                    }
                }
                if let saved = model.watchLater.titles, !saved.isEmpty {
                    MacShelf("Watch Later") {
                        ForEach(saved) { title in
                            Group {
                                if let item = model.library.item(for: title) {
                                    MacPosterTile(item: item)
                                } else {
                                    ResultCard(result: title).contextMenu { DiscoveryMenu(result: title) }
                                }
                            }
                            .frame(width: 150)
                        }
                    }
                }
                if !model.movies.isEmpty {
                    MacShelf("Movies", count: model.movies.count, seeAll: { navigator.show(.movies, fromRoot: true) }) {
                        ForEach(model.movies) { MacPosterTile(item: $0, artOnly: true).frame(width: 160) }
                    }
                }
                if !model.shows.isEmpty {
                    MacShelf("Shows", count: model.shows.count, seeAll: { navigator.show(.shows, fromRoot: true) }) {
                        ForEach(model.shows) { MacPosterTile(item: $0, artOnly: true).frame(width: 160) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 24)
        }
        .overlay {
            if model.isOffline && model.library.isEmpty {
                ContentUnavailableView("You're Offline", systemImage: "wifi.slash",
                                       description: Text("Your library needs a connection."))
            } else if model.connection == .returning && model.library.isEmpty {
                ProgressView()
            } else if !model.reachable && model.library.isEmpty {
                ContentUnavailableView("Can't Reach Churn", systemImage: "wifi.slash",
                                       description: Text("Check that this Mac is on the same network as Churn, or connected to it with Tailscale."))
            } else if model.library.isEmpty && model.continueWatching.isEmpty {
                NothingHereYet("Nothing to Watch Yet", symbol: "play.rectangle",
                               text: "Movies and shows in Churn's library appear here.")
            }
        }
        .navigationTitle("Home")
    }
}

/// An empty page. On the Mac that shares the films, it says how to add some.
struct NothingHereYet: View {
    let title: LocalizedStringKey, symbol: String, text: LocalizedStringKey
    #if SHARES_FILMS
    @Environment(Cinema.self) private var cinema
    #endif

    init(_ title: LocalizedStringKey, symbol: String, text: LocalizedStringKey) {
        (self.title, self.symbol, self.text) = (title, symbol, text)
    }

    var body: some View {
        #if SHARES_FILMS
        if cinema.isWatchingHere {
            ContentUnavailableView {
                Label(title, systemImage: symbol)
            } description: {
                Text("Drop films or a folder of episodes on this window, or put them in Movies and TV Shows in your films folder.")
            } actions: {
                Button("Show Films in Finder") { NSWorkspace.shared.open(cinema.filmsFolder) }
            }
        } else {
            plain
        }
        #else
        plain
        #endif
    }

    private var plain: some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(text))
    }
}

/// A titled row that scrolls sideways.
struct MacShelf<Content: View>: View {
    let title: LocalizedStringKey
    let count: Int
    var seeAll: (() -> Void)?
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, count: Int = 0, seeAll: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.count = count
        self.seeAll = seeAll
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                if let seeAll {
                    Button(action: seeAll) {
                        HStack {
                            Text(title).font(.title3.bold())
                            Image(systemName: "chevron.right")
                            Text(count.formatted()).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(.isHeader)
                    .help("See All")
                } else {
                    ShelfTitle(title)
                }
            }
            .padding(.horizontal, 24)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 18) { content }
                    .scrollTargetLayout()
                    .padding(.horizontal, 24)
                    .padding(.vertical, 6)
            }
            .scrollIndicators(.automatic)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

/// A 16:9 picture, with a quiet placeholder.
struct MacStill: View {
    let url: URL?
    var symbol = "tv"

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        LinearGradient(colors: [Color(white: 0.2), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                            .overlay { Image(systemName: symbol).font(.title).foregroundStyle(.tertiary) }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 10))
    }
}

/// Something in progress or up next: a click plays it.
struct MacContinueCard: View {
    @Environment(PhoneModel.self) private var model
    let item: ContinueWatchingItem

    private var request: PlayRequest { PlayRequest(itemId: item.id, title: item.episodeTitle ?? item.title) }

    var body: some View {
        Button {
            model.play(request)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                MacStill(url: model.image(item.imageUrl) ?? model.image(item.id, item.wideImageKind, width: 640),
                         symbol: item.kind == .movie ? "film" : "tv")
                    .overlay(alignment: .bottom) {
                        if item.positionTicks > 0, item.upNext != true {
                            ProgressView(value: min(item.playedPercentage, 100), total: 100)
                                .accessibilityHidden(item.timeLeft != nil)
                                .tint(.white).padding(10)
                        }
                    }
                    .overlay {
                        Image(systemName: "play.fill").font(.title3).padding(14)
                            .glassEffect(.regular, in: .circle)
                    }
                Text(verbatim: item.title).font(.headline).lineLimit(1)
                Text(verbatim: item.resumeDetail)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 280, alignment: .leading)
        }
        .buttonStyle(.plain)
        .pointerHover()
        .draggable(DeepLink.play(itemId: item.id).url)
        .contextMenu {
            Button("Play", systemImage: "play.fill") { model.play(request) }
            if item.positionTicks > 0 {
                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                    model.play(PlayRequest(itemId: item.id, title: request.title, startSeconds: 0))
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: item.spokenResumeTitle))
        .accessibilityValue(item.spokenResumeProgress)
    }
}

/// A library title: its poster, a click opens its page.
struct MacPosterTile: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let item: ChurnAPI.LibraryItem
    var artOnly = false
	@State private var sending = false

    var body: some View {
        NavigationLink(value: Page.title(item)) {
            if artOnly {
                ShelfArtwork(item: item, url: model.image(item.id, width: 360))
            } else {
                PosterCard(url: model.image(item.id, width: 360), title: item.name,
                           symbol: item.type == .movie ? "film" : "tv", status: nil) {
                    Text(item.year.map(String.init) ?? "").foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityLabel(Text(verbatim: [item.name, item.year.map(String.init)]
            .compactMap { $0 }.joined(separator: ", ")), isEnabled: artOnly)
        .buttonStyle(.plain)
        .pointerHover()
        // Out to Notes, Messages or another Churn window, as a churn:// link.
        .draggable(DeepLink.title(itemId: item.id).url) {
            Poster(url: model.image(item.id, width: 200), title: item.name).frame(width: 100)
        }
        .contextMenu {
            LibraryMenuItems(item: item)
			if item.type == .movie {
				Button("Download to iPhone…", systemImage: "iphone.and.arrow.forward") { sending = true }
			}
            Divider()
            Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                openWindow(id: "title", value: item.id)
            }
        }
		.sheet(isPresented: $sending) { SendMovies(session: model.signOuts, selected: [item.id]) }
        .accessibilityElement(children: .combine)
    }
}

/// All the household's movies, or all its shows.
struct MacLibraryPage: View {
    @Environment(PhoneModel.self) private var model
    let kind: ChurnAPI.LibraryItem.Kind

    @State private var browse = LibraryBrowse()
	@State private var sending = false
    private var items: [ChurnAPI.LibraryItem] { kind == .movie ? model.movies : model.shows }

    var body: some View {
        let shown = browse.results(in: items, userID: model.user?.id)
        ScrollView {
            if !items.isEmpty {
                LibraryControls(browse: $browse, items: items, userID: model.user?.id, count: shown.count)
                    .padding(.horizontal, 24).padding(.top, 12)
                if shown.isEmpty { NoLibraryMatches(browse: $browse) }
            }
            LazyVGrid(columns: posterColumns, spacing: 26) {
                ForEach(shown) { MacPosterTile(item: $0) }
            }
            .padding(24)
        }
        .overlay {
            if items.isEmpty, model.isOffline {
                NeedsConnection("Your library needs a connection.")
            } else if items.isEmpty, !model.reachable, model.library.isEmpty {
                WaitingForChurn()
            } else if items.isEmpty {
                NothingHereYet(kind == .movie ? "No Movies Yet" : "No Shows Yet",
                               symbol: kind == .movie ? "film" : "tv",
                               text: "They appear here once they're in Churn's library.")
            }
        }
        .navigationTitle(kind == .movie ? "Movies" : "Shows")
		.toolbar {
			if kind == .movie && !items.isEmpty {
				Button("Download to iPhone…", systemImage: "iphone") { sending = true }
					.help("Download to iPhone")
			}
		}
		.sheet(isPresented: $sending) { SendMovies(session: model.signOuts, selected: []) }
        .onChange(of: model.user?.id) { previous, _ in browse.accountChanged(from: previous) }
    }
}

/// Everything Churn is getting, until it's ready (ChurnKit's ArrivalList).
struct MacOnItsWayPage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(MacNavigator.self) private var navigator

    var body: some View {
        ScrollView {
            LazyVGrid(columns: posterColumns, spacing: 26) {
                ForEach(model.arrivals.items) { MacArrivalTile(arrival: $0) }
            }
            .padding(24)
        }
        .overlay {
            if model.arrivals.items.isEmpty, model.isOffline {
                NeedsConnection("Seeing what's on its way needs a connection.")
            } else if model.arrivals.items.isEmpty {
                ContentUnavailableView {
                    Label("Nothing on Its Way", systemImage: "shippingbox")
                } description: {
                    Text("Movies and shows you get appear here until they're ready to watch.")
                } actions: {
                    Button("Find Something New") { navigator.show(.find) }
                        .buttonStyle(.glassProminent)
                }
            }
        }
        .navigationTitle("On Its Way")
    }
}

/// Something on its way. A ready one opens its page, and a show always
/// does, to choose seasons; a movie that didn't work offers to try again.
struct MacArrivalTile: View {
    @Environment(PhoneModel.self) private var model
    @Environment(MacNavigator.self) private var navigator
    let arrival: Arrival
    @State private var confirming = false

    var body: some View {
        let status = model.status(of: arrival)
        Button {
            if let item = model.library.item(for: arrival) {
                navigator.open(item)
            } else if let page = Page.show(arrival, in: model.library) {
                navigator.open(page)
            } else if status.canRetry {
                confirming = true
            }
        } label: {
            PosterCard(url: model.image(arrival.imageUrl), title: arrival.title,
                       symbol: arrival.kind == .movie ? "film" : "tv", status: status) {
                status.text.foregroundStyle(status.tint)
            }
        }
        .buttonStyle(.plain)
        .pointerHover()
        .accessibilityElement(children: .combine)
        .contextMenu { ArrivalMenu(arrival: arrival) }
        .confirmationDialog(Text(verbatim: arrival.title), isPresented: $confirming) {
            Button("Try Again") { Task { await model.get(arrival.result) } }
        } message: {
            if case let .noCopy(detail?) = status { Text(verbatim: detail) }
            else if case let .failed(message) = status { Text(verbatim: message) }
        }
    }
}

/// Find: titles in the library first, then ones Churn can get. The words
/// come from the toolbar's search field, or text dropped on the page.
struct MacFindPage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(MacNavigator.self) private var navigator
    @State private var search = TitleSearch()

    private var trimmed: String { navigator.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let matches = search.matches(trimmed, in: model.library, canDownload: model.canDownload)
        Group {
            if model.isOffline, matches.isEmpty {
                NeedsConnection("Search needs a connection.")
            } else if trimmed.isEmpty {
                ContentUnavailableView {
                    if model.canDownload { Label("Find Something New", systemImage: "sparkle.magnifyingglass") }
                    else { Label("Search Your Library", systemImage: "magnifyingglass") }
                } description: {
                    if model.canDownload { Text("Search for a movie or show to add to your library.") }
                    else { Text("Movies, shows and the people in them.") }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if let name = matches.didYouMean {
                            DidYouMeanLine(name: name) { navigator.query = $0 }.padding(.horizontal, 24)
                        }
                        if matches.peopleFirst {
                            PeopleFound(people: matches.people, films: search.films(for: matches))
                        }
                        grid("In Your Library", matches.inLibrary) { MacPosterTile(item: $0) }
                        grid("Closest in Your Library", matches.closest) { MacPosterTile(item: $0) }
                        if !matches.peopleFirst {
                            PeopleFound(people: matches.people, films: nil)
                        }
                        grid("Get Something New", matches.elsewhere) { ResultCard(result: $0) }
                        if let guide = matches.guide { GuideOfferCard(offer: guide).padding(.horizontal, 24) }
                        if model.isOffline {
                            Label("You're offline, so this is only what's in your library.", systemImage: "wifi.slash")
                                .foregroundStyle(.secondary).padding(.horizontal, 24)
                        } else if let problem = search.problem {
                            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                                .padding(.horizontal, 24)
                        }
                    }
                    .padding(.vertical, 24)
                }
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
        }
        .navigationTitle(model.canDownload ? "Find Something New" : "Search")
        // Text dragged in from anywhere is searched for.
        .dropDestination(for: String.self) { texts, _ in
            guard let text = texts.first?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return false }
            navigator.query = text
            return true
        }
        .task(id: TitleSearch.Question(text: trimmed, online: !model.isOffline)) {
            await search.search(trimmed, using: model)
        }
    }

    @ViewBuilder
    private func grid<Item: Identifiable>(_ title: LocalizedStringKey, _ items: [Item],
                                          @ViewBuilder tile: @escaping (Item) -> some View) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 28) {
                ShelfTitle(title)
                LazyVGrid(columns: posterColumns, spacing: 26) { ForEach(items) { tile($0) } }
            }
            .padding(.horizontal, 24)
        }
    }
}
