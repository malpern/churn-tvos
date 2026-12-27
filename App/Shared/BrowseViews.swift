import ChurnAPI
import SwiftUI

/// Ways into the catalogue, each by a picture.
struct DiscoveryBrowseLinks: View {
    #if os(tvOS)
    @Environment(AppModel.self) private var model
    #else
    @Environment(PhoneModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    #endif
    @State private var catalogue: GuideCatalogue?

    var body: some View {
        VStack(alignment: .leading, spacing: Self.headingGap) {
            Text("Browse").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.gap), count: isCompact ? 2 : 5), spacing: Self.gap) {
                ForEach(BrowseSection.allCases) { section in
                    let subject = section.subject.flatMap { catalogue?.subjects([$0]).first }
                    BrowseLink(destination: destination(of: section, subject: subject), title: Text(section.title),
                               symbol: section.symbol, picture: section == .series ? seriesPicture : subject?.imageUrl)
                }
                if !isCompact { today() }
            }
            // Fifth of five, so across both columns.
            if isCompact { today(ratio: 3).padding(.top, Self.gap - Self.headingGap) }
        }
        #if os(tvOS)
        .focusSection()
        #endif
        .task(id: model.client) {
            guard let client = model.client else { catalogue = nil; return }
            let found = try? await client.guides()
            guard !Task.isCancelled, model.client == client else { return }
            if let found { catalogue = found }
        }
    }

    private func today(ratio: CGFloat = 3 / 2) -> some View {
        BrowseLink(destination: .thisDayInFiction, title: Text("Today in Fiction"), symbol: "calendar",
                   picture: catalogue?.subjects(["time-travel-in-films"]).first?.imageUrl, ratio: ratio)
    }

    /// Cult Classics is a subject of its own, with more films than the short list
    /// kept here for a Churn without subjects.
    private func destination(of section: BrowseSection, subject: GuideOffer?) -> BrowseLink.Destination {
        if section == .cultClassics, let subject { return .guide(subject) }
        return .browse(.section(section))
    }

    private var isCompact: Bool {
        #if os(tvOS)
        false
        #else
        width == .compact
        #endif
    }

    /// Breaking Bad, first on that page. No subject is about television.
    private var seriesPicture: String? {
        let still = "https://artworks.thetvdb.com/banners/fanart/original/81189-21.jpg"
        #if DEBUG
        if model.client?.baseURL == Demo.baseURL {
            // The offline UI tests turn demo artwork off entirely.
            return catalogue?.subjects(["cult-films"]).first?.imageUrl == nil ? nil : still
        }
        #endif
        return "/api/search/images/sonarr?url=\(still)"
    }

    #if os(tvOS)
    private static let gap: CGFloat = 40
    private static let headingGap: CGFloat = 24
    #else
    private static let gap: CGFloat = 12
    private static let headingGap: CGFloat = 10
    #endif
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
    var picture: String?
    var ratio: CGFloat = 3 / 2

    var body: some View {
        NavigationLink(value: destination) {
            PictureCard(title: title, picture: picture, symbol: symbol, ratio: ratio)
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        .pointerHover()
        #endif
    }
}

/// A span of years, which has no picture of its own.
private struct BrowseYearsLink: View {
    let period: BestPicturePeriod

    var body: some View {
        NavigationLink(value: BrowseLink.Destination.browse(.bestPicturePeriod(period))) {
            Label { Text(verbatim: period.label).font(.headline) } icon: {
                Image(systemName: "trophy.fill").foregroundStyle(.tint).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.primary.opacity(0.08), in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
        }
        #if os(tvOS)
        .buttonStyle(.borderless)
        #else
        .buttonStyle(.plain)
        .pointerHover()
        #endif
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
    @State private var catalogue: GuideCatalogue?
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
                KeepExploring(subjects: catalogue?.subjects(route.related) ?? [])
                    .padding(.bottom, spacing)
            }
        }
        .navigationTitle(title)
        .task(id: model.client) {
            guard let client = model.client, let found = try? await client.guides(),
                  !Task.isCancelled, model.client == client else { return }
            catalogue = found
        }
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
                        BrowseGenreGrid(genres: genres, catalogue: catalogue)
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
                // Each shelf as it is found, but nothing taken away while trying again.
                let isFirst = contents == nil
                var found = CuratedBrowse(shelves: [], incomplete: false)
                for shelf in section.curatedShelves {
                    let next = try await CuratedBrowse.load([shelf], search: client.search)
                    guard !Task.isCancelled, model.client == client else { return }
                    found = CuratedBrowse(shelves: found.shelves + next.shelves, incomplete: found.incomplete || next.incomplete)
                    if isFirst, !found.shelves.isEmpty { contents = .curated(found) }
                }
                updated = .curated(found)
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
                    BrowseYearsLink(period: period)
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
    let catalogue: GuideCatalogue?

    var body: some View {
        if genres.isEmpty {
            ContentUnavailableView("No Genres Yet", systemImage: "square.grid.2x2",
                                   description: Text("Genres appear when the Discover feeds have movies."))
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tileWidth), spacing: Self.gap)], spacing: Self.gap) {
                ForEach(genres) { genre in
                    BrowseLink(destination: .browse(.genre(genre)), title: Text(verbatim: genre.name), symbol: "film",
                               picture: BrowseGenre.subjects[genre.id].flatMap { catalogue?.subjects($0).first?.imageUrl })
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

    #if os(tvOS)
    private static let gap: CGFloat = 40
    #else
    private static let gap: CGFloat = 12
    #endif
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
