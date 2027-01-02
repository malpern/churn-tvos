import ChurnAPI
import SwiftUI

// Finding something new, as on the TV: Discover (recommendations and
// Radarr's rows), Learn (documentaries by subject), people, and "More like
// this" under a movie. The same views on iPhone, iPad and Mac; only their
// sizes differ, and the title page each one opens.

/// A page a NavigationStack can open.
enum Page: Hashable {
    #if os(iOS)
    case library(LibraryView.Kind)
    #endif
    case title(ChurnAPI.LibraryItem)
    case person(id: String, name: String)
    case learn
    case subject(LearnSubject)
    case browse(BrowseRoute)
    case thisDayInFiction
    case story(StorySummary)
    case guide(GuideOffer, asks: Bool = false)
    case guides
    case directors
    /// A show from search or Discover: its seasons and episodes, to get.
    case show(ShowRoute)
    /// A movie from search or Discover, before it's downloaded.
    case movie(SearchResult)

    /// The page of a show on its way, where its seasons are got: the library's
    /// once some of it is here, else the one search opens. None for a movie, or
    /// for a download Churn hasn't matched to a show yet.
    static func show(_ arrival: Arrival, in library: [ChurnAPI.LibraryItem]) -> Page? {
        guard arrival.kind == .series else { return nil }
        if let item = library.item(for: arrival) { return .title(item) }
        return arrival.tvdbId == nil ? nil : .show(ShowRoute(result: arrival.result))
    }

    /// The page a movie on its way opens: the library's once it's here, else
    /// the one search opens. None for a download Churn hasn't matched to a movie yet.
    static func movie(_ arrival: Arrival, in library: [ChurnAPI.LibraryItem]) -> Page? {
        guard arrival.kind == .movie else { return nil }
        if let item = library.item(for: arrival) { return .title(item) }
        return arrival.tmdbId == nil ? nil : .movie(arrival.result)
    }
}

/// What every NavigationStack in the app opens a `Page` with.
struct PageView: View {
    let page: Page

    var body: some View {
        // Here, not where it's opened, so every way in has the page's color.
        content.onChurnPage()
    }

    @ViewBuilder private var content: some View {
        switch page {
        #if os(iOS)
        case let .library(kind): LibraryPage(kind: kind)
        #endif
        case let .title(item):
            #if os(macOS)
            MacTitlePage(item: item)
            #else
            TitlePage(item: item)
            #endif
        case let .person(id, name): PersonPage(id: id, name: name)
        case .learn: LearnPage()
        case let .subject(subject): LearnSubjectPage(subject: subject)
        case let .browse(route): DiscoveryBrowsePage(route: route)
        case .thisDayInFiction: ThisDayInFictionPage()
        case let .story(story): StoryPage(summary: story)
        case let .guide(offer, asks): GuidePage(offer: offer, asks: asks)
        case .guides: GuidesPage()
        case .directors: DirectorsPage()
        case let .movie(result): MoviePreviewPage(result: result)
        case let .show(route):
            #if os(macOS)
            MacShowPage(route: route)
            #else
            ShowPage(route: route)
            #endif
        }
    }
}

extension View {
    /// Opens the app's pages from links inside this stack.
    func opensPages() -> some View {
        onChurnPage()
            .navigationDestination(for: Page.self) { PageView(page: $0).discoverMetrics() }
    }

    /// Pull to refresh that always finishes. SwiftUI can cancel the pull's own task when the
    /// list redraws, which stopped the refresh partway and left the page as it was.
    func refreshesWhenPulled(_ refresh: @escaping @MainActor () async -> Void) -> some View {
        refreshable { await Task { await refresh() }.value }
    }
}

// MARK: Sizes

/// The discovery pages' sizes: the iPhone's or iPad's layout, or a Mac window's.
struct DiscoverMetrics {
    var margin: CGFloat
    var cardWidth: CGFloat
    var personSize: CGFloat
    var spacing: CGFloat

    static let mac = DiscoverMetrics(margin: 24, cardWidth: 150, personSize: 96, spacing: 30)
}

extension EnvironmentValues {
    @Entry var discoverMetrics = DiscoverMetrics.mac
}

extension View {
    /// Sizes the discovery views inside for this screen.
    func discoverMetrics() -> some View {
        #if os(iOS)
        modifier(PhoneMetrics())
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct PhoneMetrics: ViewModifier {
    @Environment(\.screenLayout) private var layout

    func body(content: Content) -> some View {
        content.environment(\.discoverMetrics, DiscoverMetrics(
            margin: layout.margin, cardWidth: layout.shelfPosterWidth,
            personSize: layout.isLarge ? 96 : 76, spacing: 28))
    }
}
#endif

// MARK: Cards and rows

/// A title from Discover, Learn or a person page. One the household has opens
/// its page; any other can be downloaded or requested, as in search. A movie's
/// menu has Favourite and Not interested.
struct DiscoverCard: View {
    @Environment(PhoneModel.self) private var model
    let result: SearchResult
    /// The film this person loved that led to it.
    var because: String?

    var body: some View {
        Group {
            if let item = model.library.item(for: result) {
                NavigationLink(value: Page.title(item)) {
                    PosterCard(url: model.image(item.id, width: 300), title: item.name,
                               symbol: item.type == .movie ? "film" : "tv", status: nil, inLibrary: true) {
                        Text("In your library").foregroundStyle(Brand.quiet)
                    }
                }
                .buttonStyle(.plain)
                .pointerHover()
                .accessibilityElement(children: .combine)
            } else {
                ResultCard(result: result, because: because)
                    .overlay(alignment: .topTrailing) {
                        if model.favourites.contains(result.key) {
                            Image(systemName: "heart.fill")
                                .font(.caption)
                                .foregroundStyle(.pink)
                                .padding(6)
                                .background(.black.opacity(0.4), in: .circle)
                                .padding(6)
                                .accessibilityLabel(Text("Favourite"))
                        }
                    }
            }
        }
        .contextMenu { DiscoveryMenu(result: result) }
    }
}

/// A titled row of titles from Churn that scrolls sideways, without the ones
/// marked Not interested. Nothing at all when it would be empty.
struct TitleRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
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

    init(title: Text, subtitle: String? = nil, results: [SearchResult]) {
        self.title = title
        self.subtitle = subtitle
        self.results = results
    }

    var body: some View {
        let shown = results.filter { !model.hidden.contains($0.key) }
        if !shown.isEmpty {
            ShelfRow(title: title, subtitle: subtitle) {
                ForEach(shown) { DiscoverCard(result: $0, because: because[$0.id]).frame(width: metrics.cardWidth) }
            }
        }
    }
}

/// A row of titles the household has, each opening its page.
struct LibraryRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let title: Text
    let items: [ChurnAPI.LibraryItem]

    var body: some View {
        ShelfRow(title: title) {
            ForEach(items) { item in
                NavigationLink(value: Page.title(item)) {
                    PosterCard(url: model.image(item.id, width: 300), title: item.name,
                               symbol: item.type == .movie ? "film" : "tv", status: nil) {
                        Text(item.year.map(String.init) ?? "").foregroundStyle(Brand.quiet)
                    }
                }
                .buttonStyle(.plain)
                .pointerHover()
                .frame(width: metrics.cardWidth)
            }
        }
    }
}

/// A titled row that scrolls sideways, edge to edge.
struct ShelfRow<Content: View>: View {
    @Environment(\.discoverMetrics) private var metrics
    let title: Text
    var subtitle: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                title.heading(.shelf).accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(verbatim: subtitle).font(.callout).foregroundStyle(Brand.quiet)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, metrics.margin)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) { content }
                    .scrollTargetLayout()
                    .padding(.horizontal, metrics.margin)
                    .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

extension View {
    /// Keeps download progress current while the page is on screen.
    func watchesDownloads() -> some View { modifier(DownloadWatcher()) }
}

private struct DownloadWatcher: ViewModifier {
	@Environment(\.scenePhase) private var phase
    @Environment(PhoneModel.self) private var model

    @State private var id = UUID()
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                visible = true
                model.watchDownloads(id, active: phase == .active)
            }
            .onChange(of: phase) {
                if visible { model.watchDownloads(id, active: phase == .active) }
            }
            .onDisappear {
                visible = false
                model.watchDownloads(id, active: false)
            }
    }
}

/// A page's note, its spinner while loading, or nothing.
private struct LoadState: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let loading: Bool
    let problem: String?

    var body: some View {
        if let problem = problem ?? (loading && model.isOffline ? "" : nil) {
            ProblemLabel(problem)
                .font(.callout).foregroundStyle(Brand.quiet)
                .padding(.horizontal, metrics.margin)
        } else if loading {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
        }
    }
}

// MARK: Discover

/// Learn first, then Radarr's suggestions for this person, then Discover's
/// rows: trending, popular, and the household's own lists.
struct DiscoverPage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    @State private var shelves = DiscoverShelves()

    var body: some View {
        Group {
            if model.isOffline { NeedsConnection("Finding something new needs a connection.") }
            else { page }
        }
        .navigationTitle("Discover")
        .task(id: model.isOffline) { await load() }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.spacing) {
                DiscoveryBrowseLinks().padding(.horizontal, metrics.margin)
                DirectorsShelf()
                GuidesShelf()
                StoriesShelf()
                let rows = rowsAroundLearn(shelves.discover?.rows ?? [])
                if let recommended = shelves.recommended {
                    TitleRow("Recommended for You", results: recommended.results,
                               subtitle: recommended.explanation(hiding: model.hidden), because: recommended.lovedFilms)
                }
                ForEach(rows.above) { row in
                    TitleRow(title: Text(verbatim: row.title), subtitle: row.subtitle, results: row.results)
                }
                LearnBanner().padding(.horizontal, metrics.margin)
                ForEach(rows.below) { row in
                    TitleRow(title: Text(verbatim: row.title), subtitle: row.subtitle, results: row.results)
                }
                LoadState(loading: shelves.recommended == nil && shelves.discover == nil,
                          problem: shelves.problem)
            }
            .padding(.vertical, 16)
        }
        .refreshesWhenPulled { await load() }
        .watchesDownloads()
    }

    private func load() async {
        guard let client = model.client, !model.isOffline else { return }
        await model.watchingConnection {
            guard let updated = try? await shelves.reloaded(using: client), model.client == client else { return true }
            shelves = updated
            return updated.answered
        }
    }
}

/// Discover's way into Learn: a wide card with a few subjects' symbols.
struct LearnBanner: View {
    var body: some View {
        NavigationLink(value: Page.learn) {
            ZStack(alignment: .leading) {
                LinearGradient(colors: [Color(red: 0.10, green: 0.35, blue: 0.60), Color(red: 0.35, green: 0.15, blue: 0.55)],
                               startPoint: .leading, endPoint: .trailing)
                Image(systemName: "atom")
                    .font(.system(size: 72))
                    .foregroundStyle(.white.opacity(0.18))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 16)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Label("Learn Something", systemImage: "graduationcap.fill")
                        .heading(.shelf, in: .white)
                    Text("Documentaries on science, space, history, music and more")
                        .font(.footnote).foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.trailing, 72)
            }
            .frame(maxWidth: .infinity, minHeight: 96)
            .clipShape(.rect(cornerRadius: 16))
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .pointerHover()
    }
}

// MARK: Learn

/// A subject's tile: its colours, its symbol and its name.
struct TopicTile: View {
    let topic: Topic

    var body: some View {
        NavigationLink(value: Page.subject(topic.subject)) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: topic.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: topic.symbol)
                    .font(.system(size: 64))
                    .foregroundStyle(.white.opacity(0.18))
                    .offset(x: 16, y: 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: topic.symbol).font(.title3.weight(.semibold)).accessibilityHidden(true)
                    Text(verbatim: topic.label).font(.headline).lineLimit(2)
                }
                .foregroundStyle(.white)
                .padding(12)
            }
            .frame(height: 104)
            .clipShape(.rect(cornerRadius: 14))
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .pointerHover()
        .accessibilityLabel(Text(verbatim: topic.label))
    }
}

/// Documentaries and docuseries: subjects to explore, then shelves picked for
/// this person's interests and for being good.
struct LearnPage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    @State private var learn: LearnResponse?
    @State private var problem: String?

    /// Churn lists only subjects with something in them; until it answers,
    /// or without a TMDB key, every subject is offered.
    private var topics: [Topic] {
        guard let subjects = learn?.subjects, !subjects.isEmpty else { return Topic.all }
        return subjects.map(Topic.of)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.spacing) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Documentaries and docuseries worth an evening. Pick a subject to explore.")
                        .foregroundStyle(Brand.quiet)
                    if let interests = learn?.interests?.topics, !interests.isEmpty {
                        interestsLine(interests)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(topics) { TopicTile(topic: $0) }
                    }
                }
                .padding(.horizontal, metrics.margin)
                ForEach(learn?.rows ?? []) { row in
                    TitleRow(title: Text(verbatim: row.title), subtitle: row.subtitle, results: row.results)
                }
                LoadState(loading: learn == nil, problem: problem)
            }
            .padding(.vertical, 16)
        }
        .navigationTitle("Learn Something")
        .loads("learn", failed: learn == nil && problem != nil, load)
        .watchesDownloads()
    }

    private func interestsLine(_ interests: [String]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Text("Your interests:").foregroundStyle(Brand.quiet)
                ForEach(interests.prefix(6), id: \.self) { topic in
                    Text(verbatim: topic)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.quaternary, in: .capsule)
                }
            }
            .font(.footnote)
        }
        .scrollIndicators(.hidden)
    }

    private func load() async {
        guard let client = model.client, !model.isOffline else { return }
        await model.watchingConnection {
            do {
                let answer = try await client.learn()
                learn = answer
                problem = serviceNote(answer.state, detail: nil)
                return true
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
                return false
            }
        }
    }
}

/// One subject: a banner in its colours, then Churn's shelves for it.
struct LearnSubjectPage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let subject: LearnSubject
    @State private var answer: LearnSubjectResponse?
    @State private var problem: String?

    var body: some View {
        let topic = Topic.of(subject)
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.spacing) {
                banner(topic).padding(.horizontal, metrics.margin)
                ForEach(answer?.rows ?? []) { row in
                    TitleRow(title: Text(verbatim: row.title), subtitle: row.subtitle, results: row.results)
                }
                LoadState(loading: answer == nil, problem: problem)
                if let answer, answer.rows.isEmpty, answer.state == "ok" {
                    ContentUnavailableView("Nothing Here Yet", systemImage: topic.symbol,
                                           description: Text("Churn found no documentaries for this subject."))
                }
            }
            .padding(.vertical, 16)
        }
        .navigationTitle(Text(verbatim: topic.label))
        .loads(subject.id, failed: answer == nil && problem != nil, load)
        .watchesDownloads()
    }

    private func banner(_ topic: Topic) -> some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: topic.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: topic.symbol)
                .font(.system(size: 120))
                .foregroundStyle(.white.opacity(0.14))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .padding(.trailing, 24)
                .accessibilityHidden(true)
            Label(topic.label, systemImage: topic.symbol)
                .heading(.banner, in: .white)
                .padding(20)
        }
        .frame(height: 160)
        .clipShape(.rect(cornerRadius: 18))
    }

    private func load() async {
        guard let client = model.client, !model.isOffline else { return }
        await model.watchingConnection {
            do {
                let answer = try await client.learnSubject(subject.id)
                self.answer = answer
                problem = serviceNote(answer.state, detail: nil)
                return true
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
                return false
            }
        }
    }
}

// MARK: People

/// Cast and crew on a title page; each opens their page.
struct CreditsRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let itemId: String
    @State private var people: [PersonCredit] = []

    var body: some View {
        // A VStack, not a Group: an empty Group has no view, so its task
        // would never run and the row would never load.
        VStack(alignment: .leading) {
            if !people.isEmpty {
                ShelfRow(title: Text("Cast & Crew")) {
                    ForEach(people) { PersonCard(person: $0) }
                }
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
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let person: PersonCredit

    var body: some View {
        NavigationLink(value: Page.person(id: person.id, name: person.name)) {
            VStack(spacing: 6) {
                PersonPhoto(url: model.image(person.imageUrl), name: person.name, size: metrics.personSize)
                Text(verbatim: person.name).font(.footnote.weight(.semibold)).foregroundStyle(Brand.text).multilineTextAlignment(.center)
                    .lineLimit(person.role == nil ? 2 : 1)
                if let role = person.role {
                    Text(verbatim: role).font(.caption).foregroundStyle(Brand.quiet).lineLimit(1)
                }
            }
            .frame(width: metrics.personSize + 24)
        }
        .buttonStyle(.plain)
        .pointerHover()
        .accessibilityElement(children: .combine)
    }
}

struct PersonPhoto: View {
    let url: URL?
    let name: String
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Text(verbatim: String(name.prefix(1)))
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }
}

/// Someone's page: their titles in the library, then their other films.
struct PersonPage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let id: String
    let name: String
    @State private var page: PersonResponse?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.spacing) {
                header.padding(.horizontal, metrics.margin)
                if let story = page?.story {
                    StoryCard(story: story, route: .story(story)).frame(maxWidth: 340).padding(.horizontal, metrics.margin)
                }
                if let page, !page.library.isEmpty {
                    LibraryRow(title: Text("In Your Library"), items: page.library)
                }
                if let page {
                    TitleRow(title: Text("More from \(page.person.name)"), results: page.more.results)
                }
                LoadState(loading: page == nil, problem: problem)
            }
            .padding(.vertical, 16)
        }
        .navigationTitle(Text(verbatim: page?.person.name ?? name))
        .loads(id, failed: page == nil && problem != nil, load)
        .watchesDownloads()
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            PersonPhoto(url: model.image(page?.person.imageUrl), name: name, size: metrics.personSize * 1.3)
            VStack(alignment: .leading, spacing: 6) {
                if let facts { Text(verbatim: facts).font(.callout).foregroundStyle(Brand.quiet) }
                if let overview = page?.person.overview {
                    Text(verbatim: overview).font(.callout).foregroundStyle(Brand.text).lineLimit(8)
                }
            }
        }
    }

    private var facts: String? {
        guard let person = page?.person else { return nil }
        // A date with no time is midnight UTC; shown in local time it would
        // be the day before anywhere west of Greenwich.
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = .gmt
        let born = person.born.flatMap { try? Date(String($0.prefix(10)), strategy: .iso8601.year().month().day()) }
            .map { String(localized: "Born \($0.formatted(style))") }
        let line = [born, person.birthplace].compactMap { $0 }.joined(separator: " · ")
        return line.isEmpty ? nil : line
    }

    private func load() async {
        guard let client = model.client, !model.isOffline else { return }
        await model.watchingConnection {
            do {
                page = try await client.person(id)
                problem = nil
                return true
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
                return false
            }
        }
    }
}

// MARK: Under a title page

/// Under a movie or show's page: what critics thought, its cast and crew,
/// then for a movie its series, "More like this" and where to go next.
struct TitleExtras: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let item: ChurnAPI.LibraryItem
    @State private var similar: [SearchResult] = []
    @State private var collection: CollectionResponse.Collection?

    private var kind: SearchResult.Kind { item.type == .movie ? .movie : .series }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing) {
            if let tmdbId = item.tmdbId { CriticsRow(kind: kind, tmdbId: tmdbId) }
            if kind == .movie, let tmdbId = item.tmdbId { TitleNotesRow(tmdbId: tmdbId) }
            if kind == .movie, let tmdbId = item.tmdbId { MovieGuides(tmdbId: tmdbId) }
            CreditsRow(itemId: item.id)
            if let collection {
                TitleRow(title: Text(verbatim: collection.name), results: collection.results)
            }
            TitleRow("More Like This", results: similar)
            if kind == .movie, let tmdbId = item.tmdbId { FilmIdeasRow(tmdbId: tmdbId) }
            if item.tmdbId != nil { ExtraHint(kind: kind) }
        }
        .task(id: item.id) {
            guard item.type == .movie, let tmdbId = item.tmdbId, let client = model.client else { return }
            async let s = client.similar(tmdbId: tmdbId)
            async let c = client.collection(tmdbId: tmdbId)
            similar = (try? await s)?.results ?? []
            collection = (try? await c)?.collection
        }
    }
}
