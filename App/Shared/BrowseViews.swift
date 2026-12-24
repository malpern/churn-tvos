import ChurnAPI
import SwiftUI

struct DiscoveryBrowseLinks: View {
    private let columns = [GridItem(.adaptive(minimum: Self.tileWidth), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Browse").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(BrowseSection.allCases) { section in
                    BrowseLink(route: .section(section), title: Text(section.title), symbol: section.symbol)
                }
                BrowseLink(destination: .thisDayInFiction, title: Text("Today in Fiction"), symbol: "calendar")
            }
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private static var tileWidth: CGFloat {
        #if os(tvOS)
        360
        #else
        150
        #endif
    }
}

private struct BrowseLink: View {
    #if os(tvOS)
    typealias Destination = Route
    #else
    typealias Destination = Page
    #endif

    let destination: Destination
    let title: Text
    let symbol: String

    init(destination: Destination, title: Text, symbol: String) {
        self.destination = destination
        self.title = title
        self.symbol = symbol
    }

    init(route: BrowseRoute, title: Text, symbol: String) {
        self.init(destination: .browse(route), title: title, symbol: symbol)
    }

    var body: some View {
        #if os(tvOS)
        NavigationLink(value: destination) { label }
            .buttonStyle(.borderless)
        #else
        NavigationLink(value: destination) { label }
            .buttonStyle(.plain)
            .pointerHover()
        #endif
    }

    private var label: some View {
        Label { title.font(.headline) } icon: {
            Image(systemName: symbol).foregroundStyle(.tint)
                .accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.primary.opacity(0.08), in: .rect(cornerRadius: 12))
        .contentShape(.rect(cornerRadius: 12))
    }
}

struct DiscoveryBrowsePage: View {
    #if os(tvOS)
    @Environment(AppModel.self) private var model
    #else
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    #endif

    let route: BrowseRoute
    @State private var contents: Contents?
    @State private var reload = 0
    @State private var reloading = true

    private struct LoadKey: Equatable {
        let client: ChurnClient?
        let reload: Int
    }

    private enum Contents {
        case genres([BrowseGenre], incomplete: Bool)
        case curated(CuratedBrowse)
        case unavailable

        var results: [SearchResult] {
            switch self {
            case .genres(let genres, _): genres.flatMap(\.results)
            case .curated(let browse): browse.shelves.flatMap(\.results)
            case .unavailable: []
            }
        }

        var retryMessage: LocalizedStringResource? {
            switch self {
            case .genres(let genres, let incomplete):
                incomplete ? (genres.isEmpty ? "Couldn’t load this page." : "Some titles couldn’t be loaded.") : nil
            case .curated(let browse):
                browse.incomplete ? (browse.shelves.isEmpty ? "Couldn’t load this page." : "Some titles couldn’t be loaded.") : nil
            case .unavailable:
                "Couldn’t load this page."
            }
        }
    }

    private var title: Text {
        switch route {
        case .section(let section): Text(section.title)
        case .genre(let genre): Text(verbatim: genre.name)
        case .bestPicturePeriod(let period): Text(verbatim: period.label)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                DiscoveryThemeHero(title: title, tone: heroTone, symbol: heroSymbol, feature: feature)
                browseContents
                    .padding(.vertical, spacing)
                    #if !os(tvOS)
                    .padding(.horizontal, metrics.margin)
                    #endif
            }
        }
        .navigationTitle(title)
        .onChange(of: model.client) { _, _ in contents = nil }
        .task(id: LoadKey(client: model.client, reload: reload)) { await load() }
        .watchesDownloads()
    }

    private var feature: DiscoveryFeature? {
        let results: [SearchResult]
        if case .genre(let genre) = route {
            results = genre.results
        } else {
            results = contents?.results ?? []
        }
        return DiscoveryFeature.select(from: results, library: model.library, hidden: model.hidden)
    }

    private var heroTone: Color {
        switch route {
        case .section(.genres), .genre: .teal
        case .section(.bestPicture), .bestPicturePeriod: .orange
        case .section(.cultClassics): .purple
        case .section(.series): .indigo
        }
    }

    private var heroSymbol: String {
        switch route {
        case .section(let section): section.symbol
        case .genre: "film"
        case .bestPicturePeriod: BrowseSection.bestPicture.symbol
        }
    }

    private var browseContents: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if route == .section(.bestPicture) { EarlierBestPictureLinks() }
            if case .genre(let genre) = route {
                BrowsePosterGrid(results: genre.results)
            } else if let contents {
                switch contents {
                case .genres(let genres, let incomplete):
                    if !genres.isEmpty || !incomplete {
                        BrowseGenreGrid(genres: genres)
                    }
                case .curated(let browse):
                    ForEach(browse.shelves) { shelf in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(shelf.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                            BrowsePosterGrid(results: shelf.results)
                        }
                    }
                    if browse.shelves.isEmpty && !browse.incomplete {
                        ContentUnavailableView("No Titles Found", systemImage: "film.stack")
                    }
                case .unavailable:
                    EmptyView()
                }
                if let message = contents.retryMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(message).foregroundStyle(.secondary)
                        Button("Try Again") { reload += 1 }
                            .disabled(reloading)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }

    private var spacing: CGFloat {
        #if os(tvOS)
        36
        #else
        metrics.spacing
        #endif
    }

    private func load() async {
        guard let client = model.client else {
            contents = .unavailable
            reloading = false
            return
        }
        reloading = true
        defer { if !Task.isCancelled && model.client == client { reloading = false } }

        do {
            let updated: Contents
            switch route {
            case .section(.genres):
                let feeds = try await DiscoverShelves().reloaded(using: client)
                let titles = (feeds.discover?.rows.flatMap(\.results) ?? []) + (feeds.recommended?.results ?? [])
                updated = .genres(BrowseGenre.from(titles), incomplete: feeds.problem != nil)
            case .section(let section):
                updated = .curated(try await CuratedBrowse.load(section.curatedShelves, search: client.search))
            case .bestPicturePeriod(let period):
                updated = .curated(try await CuratedBrowse.load([period.shelf], search: client.search))
            case .genre:
                return
            }
            guard !Task.isCancelled, model.client == client else { return }
            contents = updated
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, model.client == client else { return }
            if contents == nil { contents = .unavailable }
        }
    }
}

private struct EarlierBestPictureLinks: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Earlier Oscar Ceremonies").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tileWidth), spacing: 12)], spacing: 12) {
                ForEach(BestPicturePeriod.earlier) { period in
                    BrowseLink(route: .bestPicturePeriod(period), title: Text(verbatim: period.label),
                               symbol: "trophy.fill")
                }
            }
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private static var tileWidth: CGFloat {
        #if os(tvOS)
        260
        #else
        150
        #endif
    }
}

private struct BrowseGenreGrid: View {
    let genres: [BrowseGenre]

    var body: some View {
        if genres.isEmpty {
            ContentUnavailableView("No Genres Yet", systemImage: "square.grid.2x2",
                                   description: Text("Genres appear when the Discover feeds have movies."))
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tileWidth), spacing: 12)], spacing: 12) {
                ForEach(genres) { genre in
                    BrowseLink(route: .genre(genre), title: Text(verbatim: genre.name), symbol: "film")
                }
            }
        }
    }

    private static var tileWidth: CGFloat {
        #if os(tvOS)
        300
        #else
        150
        #endif
    }
}

struct BrowsePosterGrid: View {
    #if os(tvOS)
    @Environment(AppModel.self) private var model
    #else
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    #endif
    let results: [SearchResult]

    var body: some View {
        let shown = results.filter { !model.hidden.contains($0.key) }
        if shown.isEmpty {
            ContentUnavailableView("No Titles to Show", systemImage: "film.stack")
        } else {
            #if os(tvOS)
            let columns = Array(repeating: GridItem(.fixed(CardSize.posterWidth), spacing: 40), count: 6)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 60) {
                ForEach(shown) { TitleCard(result: $0) }
            }
            #else
            LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.cardWidth), spacing: 14)],
                      alignment: .leading, spacing: 20) {
                ForEach(shown) { DiscoverCard(result: $0) }
            }
            #endif
        }
    }
}
