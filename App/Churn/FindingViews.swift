import ChurnAPI
import SwiftUI

// MARK: Cards

/// A title from Discover, Learn, search or a person page. One the household
/// has opens its page; any other can be requested, and shows its download.
struct TitleCard: View {
    @Environment(AppModel.self) private var model
    let result: SearchResult
    /// The film this person loved that led to it.
    var because: String?

    var body: some View {
        if let item = model.library.item(for: result) {
            PosterCard(item: item)
        } else if result.kind == .series {
            ShowResultCard(result: result)
        } else {
            RequestCard(result: result, because: because)
        }
    }
}

/// A title the household doesn't have. Pressing a movie opens its page;
/// pressing and holding offers Download, Favourite and Not interested. Once
/// asked for, it shows how far it has got, here and in On its way on Home,
/// until it is in the library.
struct RequestCard: View {
    @Environment(AppModel.self) private var model
    let result: SearchResult
    var because: String?
    @State private var confirming = false
    @State private var asking = false
    @State private var stopping = false

    private var status: Arrival.Status? { model.requestStatus(for: result) }
    private var arrival: Arrival { model.arrival(for: result) ?? Arrival(result, at: .now) }
    private var canGet: Bool { model.canRequest(result) }

    private var line: Text {
        if let status { return status.text }
        if result.available == true { return Text("Downloaded, on its way to the library") }
        if canGet { return Text(result.kind == .movie ? "Hold to download" : "Press to request") }
        return Text(result.inLibrary == true ? "Requested" : "Not available")
    }

    private var name: String {
        [result.title, result.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Group {
            if result.kind == .movie {
                NavigationLink(value: Route.movie(result)) { card }
            } else {
                Button { if canGet { confirming = true } } label: { card }
            }
        }
        .buttonStyle(.borderless)
        .contextMenu {
            if result.kind == .movie, canGet {
                Button("Download", systemImage: "arrow.down.circle") {
                    if status == .cinemaOnly { asking = true } else { confirming = true }
                }
            } else if model.canStop(arrival) {
                Button("Stop Download", systemImage: "xmark.circle", role: .destructive) { stopping = true }
            }
            DiscoveryMenu(result: result)
        }
        .arrivalQuestions(arrival, asking: $asking, stopping: $stopping)
        .confirmationDialog(Text(result.kind == .movie ? "Download \(name)?" : "Request \(name)?"),
                            isPresented: $confirming, titleVisibility: .visible) {
            Button(result.kind == .movie ? "Download" : "Request") { Task { await model.get(result) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(result.kind == .movie
                 ? "Churn downloads a copy to your library. Follow it in On its way on Home; it moves to your library when it's ready."
                 : "Churn adds the show. Choose which seasons to download on its page.")
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            Artwork(url: result.imageUrl.flatMap { model.client?.resolve($0) },
                    symbol: result.kind == .movie ? "film" : "tv",
                    width: CardSize.posterWidth, height: CardSize.posterHeight)
                .overlay(alignment: .bottom) { ArrivalProgress(status: status) }
                .overlay(alignment: .topTrailing) {
                    if model.favourites.contains(result.key) {
                        Image(systemName: "heart.fill").padding(14).foregroundStyle(.pink)
                            .accessibilityLabel(Text("Favourite"))
                    }
                }
            ShelfTitleLabel(title: name)
            Group { if status == nil, let because { BecauseYouLoved(title: because) } else { line } }
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: CardSize.posterWidth, alignment: .leading)
    }
}

/// A show the household doesn't have: opens its page, where seasons and
/// episodes are got.
struct ShowResultCard: View {
    @Environment(AppModel.self) private var model
    let result: SearchResult

    private var name: String {
        [result.title, result.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        NavigationLink(value: ShowRoute(result: result)) {
            VStack(alignment: .leading, spacing: 12) {
                Artwork(url: result.imageUrl.flatMap { model.client?.resolve($0) }, symbol: "tv",
                        width: CardSize.posterWidth, height: CardSize.posterHeight)
                ShelfTitleLabel(title: name)
                Text("Choose seasons").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: CardSize.posterWidth, alignment: .leading)
        }
        .buttonStyle(.borderless)
        .contextMenu { DiscoveryMenu(result: result) }
    }
}

/// A row of titles from Churn, without the ones marked Not interested.
struct TitleShelf: View {
    @Environment(AppModel.self) private var model
    let title: Text
    var subtitle: String?
    let results: [SearchResult]
    /// The loved film behind a title, by its key.
    var because: [SearchResult.ID: String] = [:]

    init(_ title: LocalizedStringKey, results: [SearchResult], subtitle: String? = nil, because: [SearchResult.ID: String] = [:]) {
        self.init(title: Text(title), results: results)
        self.subtitle = subtitle
        self.because = because
    }

    init(title: Text, results: [SearchResult]) {
        self.title = title
        self.results = results
    }

    var body: some View {
        let shown = results.filter { !model.hidden.contains($0.key) }
        if !shown.isEmpty {
            Shelf(title: title, subtitle: subtitle) { ForEach(shown) { TitleCard(result: $0, because: because[$0.id]) } }
        }
    }
}

extension View {
    /// Keeps download progress current while the view is on screen.
    func watchesDownloads() -> some View { modifier(DownloadWatcher()) }
}

private struct DownloadWatcher: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.task {
            while !Task.isCancelled {
                await model.refreshDownloads()
                // Churn's own page refreshes this often; downloads move slowly.
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}

// MARK: Discover

/// Radarr's suggestions for this person, then Discover's rows, with Learn
/// just below Trending.
struct DiscoverView: View {
    @Environment(AppModel.self) private var model
    @State private var shelves = DiscoverShelves()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                DiscoveryBrowseLinks()
                DirectorsShelf()
                GuidesShelf()
                StoriesShelf()
                let rows = rowsAroundLearn(shelves.discover?.rows ?? [])
                if let problem = shelves.problem { Text(problem).foregroundStyle(.secondary) }
                if let recommended = shelves.recommended {
                    TitleShelf("Recommended for you", results: recommended.results,
                               subtitle: recommended.explanation(hiding: model.hidden), because: recommended.lovedFilms)
                }
                ForEach(rows.above) { row in
                    TitleShelf(title: Text(verbatim: row.title), results: row.results)
                }
                // Full width and its own focus section, so moving up or down
                // lands on it rather than on the nearest poster.
                LearnBanner().focusSection()
                ForEach(rows.below) { row in
                    TitleShelf(title: Text(verbatim: row.title), results: row.results)
                }
                if shelves.recommended == nil && shelves.discover == nil && shelves.problem == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
        }
        .task { await load() }
        .watchesDownloads()
    }

    private func load() async {
        guard let client = model.client,
              let updated = try? await shelves.reloaded(using: client),
              model.client == client else { return }
        shelves = updated
    }
}

// MARK: Learn

/// Documentaries and docuseries: a shelf per interest, then popular,
/// acclaimed and subjects to browse.
// MARK: People

/// Cast and crew on a title page; each opens their page.
struct CreditsShelf: View {
    @Environment(AppModel.self) private var model
    let itemId: String
    @State private var people: [PersonCredit] = []

    var body: some View {
        // A VStack, not a Group: an empty Group has no view, so its task
        // would never run and the shelf would never load.
        VStack(alignment: .leading) {
            if !people.isEmpty {
                Shelf("Cast & crew") { ForEach(people) { PersonCard(person: $0) } }
            }
        }
        .task(id: itemId) {
            guard let client = model.client, let credits = try? await client.credits(itemId: itemId) else { return }
            // Someone both acts and directs: show them once, as cast.
            var seen = Set<String>()
            people = (credits.cast + credits.crew).filter { seen.insert($0.id).inserted }
        }
    }
}

struct PersonCard: View {
    @Environment(AppModel.self) private var model
    let person: PersonCredit

    var body: some View {
        NavigationLink(value: Route.person(id: person.id, name: person.name)) {
            VStack(spacing: 10) {
                PersonPhoto(url: person.imageUrl.flatMap { model.client?.resolve($0) }, name: person.name, size: 180)
                Text(verbatim: person.name).font(.caption).lineLimit(1)
                if let role = person.role {
                    Text(verbatim: role).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: 220)
        }
        .buttonStyle(.borderless)
    }
}

struct PersonPhoto: View {
    let url: URL?
    let name: String
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(contentMode: .fill)
            } else {
                Text(verbatim: String(name.prefix(1))).font(.system(size: size * 0.4, weight: .semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
    }
}

/// Someone's page: their titles in the library, then their other films.
struct PersonView: View {
    @Environment(AppModel.self) private var model
    let id: String
    let name: String
    @State private var page: PersonResponse?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                HStack(alignment: .top, spacing: 48) {
                    PersonPhoto(url: page?.person.imageUrl.flatMap { model.client?.resolve($0) }, name: name, size: 260)
                    VStack(alignment: .leading, spacing: 16) {
                        Text(verbatim: page?.person.name ?? name).font(.system(size: 56, weight: .bold))
                        if let line = facts { Text(verbatim: line).font(.callout).foregroundStyle(.secondary) }
                        if let overview = page?.person.overview {
                            Text(verbatim: overview).font(.body).lineLimit(5).frame(maxWidth: 1100, alignment: .leading)
                        }
                    }
                }
                .focusable()
                if let problem { Text(problem).foregroundStyle(.secondary) }
                if let story = page?.story {
                    StoryCard(story: story, route: .story(story)).frame(width: 560).focusSection()
                }
                if let page, !page.library.isEmpty {
                    Shelf("In your library") { ForEach(page.library) { PosterCard(item: $0) } }
                }
                if let page {
                    TitleShelf(title: Text("More from \(page.person.name)"), results: page.more.results)
                }
                if page == nil && problem == nil { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .task(id: id) { await load() }
        .watchesDownloads()
    }

    private var facts: String? {
        guard let person = page?.person else { return nil }
        // A date with no time is midnight UTC; shown in local time it would
        // be the day before anywhere west of Greenwich.
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = .gmt
        let born = person.born.flatMap { try? Date(String($0.prefix(10)), strategy: .iso8601.year().month().day()) }
            .map { String(localized: "Born \($0.formatted(style))") }
        return [born, person.birthplace].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
    }

    private func load() async {
        guard let client = model.client else { return }
        do { page = try await client.person(id) } catch { problem = error.localizedDescription }
    }
}

// MARK: Movie page extras

/// "More like this" and the film's series, under a movie's page.
struct MovieExtras: View {
    @Environment(AppModel.self) private var model
    let tmdbId: Int
    @State private var similar: [SearchResult] = []
    @State private var collection: CollectionResponse.Collection?

    var body: some View {
        VStack(alignment: .leading, spacing: 56) {
            if let collection {
                TitleShelf(title: Text(verbatim: collection.name), results: collection.results)
            }
            TitleShelf("More like this", results: similar)
        }
        .task(id: tmdbId) {
            guard let client = model.client else { return }
            async let s = client.similar(tmdbId: tmdbId)
            async let c = client.collection(tmdbId: tmdbId)
            similar = (try? await s)?.results ?? []
            collection = (try? await c)?.collection
        }
    }
}
