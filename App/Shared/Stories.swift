import ChurnAPI
import SwiftUI

// Long reads: text, pictures and links, with the movies they're about. The
// household's own, added in Churn's Settings on the web, so a new one needs
// no new version of the app.

#if os(tvOS)
private typealias StoryModel = AppModel
typealias StoryRoute = Route
#else
private typealias StoryModel = PhoneModel
typealias StoryRoute = Page
#endif

/// Discover's stories, side by side. Nothing until the household has one.
struct StoriesShelf: View {
    @Environment(StoryModel.self) private var model
    #if !os(tvOS)
    @Environment(\.discoverMetrics) private var metrics
    #endif
    @State private var stories: [StorySummary] = []

    var body: some View {
        // A VStack, not a Group: an empty Group's task would never run.
        VStack(alignment: .leading, spacing: 10) {
            if !stories.isEmpty {
                Text("Stories").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, margin)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: Self.spacing) {
                        ForEach(stories) { StoryCard(story: $0, route: .story($0)).frame(width: Self.cardWidth) }
                    }
                    .padding(.horizontal, margin)
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                #if os(tvOS)
                .scrollClipDisabled()
                .focusSection()
                #endif
            }
        }
        .task(id: model.client) {
            guard let client = model.client else { stories = []; return }
            // A server without stories, or one that can't be reached, has none to show.
            let found = (try? await client.stories()) ?? []
            guard !Task.isCancelled, model.client == client else { return }
            stories = found
        }
    }

    #if os(tvOS)
    private var margin: CGFloat { 0 }
    private static let cardWidth: CGFloat = 560
    private static let spacing: CGFloat = 40
    #else
    private var margin: CGFloat { metrics.margin }
    private static let cardWidth: CGFloat = 290
    private static let spacing: CGFloat = 14
    #endif
}

struct StoryCard: View {
    let story: StorySummary
    /// Not under a heading that says the same.
    var showsKicker = true
    let route: StoryRoute

    var body: some View {
        #if os(tvOS)
        NavigationLink(value: route) { card }
            .buttonStyle(.card)
        #else
        NavigationLink(value: route) { card }
            .buttonStyle(.plain)
            .pointerHover()
        #endif
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let films = story.films, !films.isEmpty {
                PictureStrip(paths: films.map(\.imageUrl), ratio: 16 / 9)
            } else {
                StoryImage(path: story.imageUrl)
            }
            VStack(alignment: .leading, spacing: 4) {
                if showsKicker, let kicker = story.kicker {
                    Text(verbatim: kicker).font(.caption.weight(.semibold)).textCase(.uppercase).foregroundStyle(.tint)
                }
                Text(verbatim: story.title).font(.headline).lineLimit(2)
                if let subtitle = story.subtitle {
                    Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
        .background(.primary.opacity(0.08))
        .clipShape(.rect(cornerRadius: 14))
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

/// Posters side by side, for something better known by its films.
struct PictureStrip: View {
    @Environment(StoryModel.self) private var model
    let paths: [String?]
    let ratio: CGFloat

    var body: some View {
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .overlay(alignment: .top) {
                HStack(spacing: 2) {
                    ForEach(paths.indices, id: \.self) { picture(paths[$0]) }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private func picture(_ path: String?) -> some View {
        Color.clear.overlay(alignment: .top) {
            AsyncImage(url: path.flatMap { model.client?.resolve($0) }) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                        .overlay { Image(systemName: "film").foregroundStyle(.tertiary) }
                }
            }
        }
        .clipped()
    }
}

/// A wide picture, cropped to fit.
struct StoryImage: View {
    @Environment(StoryModel.self) private var model
    let path: String?
    var ratio: CGFloat = 16 / 9
    /// Instead of `ratio`, for a page as wide as a window.
    var height: CGFloat?
    /// Until there is a picture.
    var symbol = "book"

    var body: some View {
        shape
            .overlay {
                AsyncImage(url: path.flatMap { model.client?.resolve($0) }) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Rectangle().fill(.quaternary)
                            .overlay { Image(systemName: symbol).font(.largeTitle).foregroundStyle(.tertiary) }
                    }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    @ViewBuilder private var shape: some View {
        if let height {
            Color.clear.frame(height: height).frame(maxWidth: .infinity)
        } else {
            Color.clear.aspectRatio(ratio, contentMode: .fit)
        }
    }
}

/// A story, top to bottom.
struct StoryPage: View {
    @Environment(StoryModel.self) private var model
    let summary: StorySummary
    @State private var story: Story?
    @State private var failed = false
    @State private var attempt = 0

    private struct LoadKey: Equatable {
        let client: ChurnClient?
        let attempt: Int
    }

    var body: some View {
        StoryScreen(title: summary.title, story: story) {
            if let story {
                StoryContents(story: story)
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn’t Load This Story", systemImage: "book")
                } actions: {
                    Button("Try Again") { attempt += 1 }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
            }
        }
        .task(id: LoadKey(client: model.client, attempt: attempt)) {
            guard let client = model.client else { return }
            failed = false
            do {
                let loaded = try await client.story(summary.id)
                guard !Task.isCancelled, model.client == client else { return }
                story = loaded
            } catch {
                guard !Task.isCancelled, model.client == client else { return }
                failed = story == nil
            }
        }
    }
}

/// The page something is read on: its width, and where the links in it lead.
struct StoryScreen<Content: View>: View {
    @Environment(StoryModel.self) private var model
    #if !os(tvOS)
    @Environment(\.discoverMetrics) private var metrics
    @State private var opened: Page?
    #endif
    let title: String
    let story: Story?
    /// Its content has rows that run off the sides, and sees to its own margins.
    var isWide = false
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            Group { content }
                .frame(maxWidth: isWide ? .infinity : storyWidth, alignment: .leading)
                #if !os(tvOS)
                .padding(.horizontal, isWide ? 0 : metrics.margin)
                #endif
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
        }
        #if !os(tvOS)
        .navigationTitle(Text(verbatim: title))
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if !os(tvOS)
        // Links to movies and stories open their page here; the rest go to the browser.
        .environment(\.openURL, OpenURLAction { link in
            if let summary = story?.summary(at: link) {
                opened = .story(summary)
                return .handled
            }
            guard let result = story?.title(at: link) else { return .systemAction }
            opened = StoryTitleRow.page(for: result, in: model.library)
            return .handled
        })
        .navigationDestination(item: $opened) { PageView(page: $0).discoverMetrics() }
        #endif
        .watchesDownloads()
    }
}

/// As wide as text is easy to read.
#if os(tvOS)
let storyWidth: CGFloat = 1200
#else
let storyWidth: CGFloat = 680
#endif

struct StoryContents: View {
    let story: Story
    /// More is coming, its picture last, so the picture's place is kept.
    var isBeingWritten = false
    /// Not below something that has introduced it.
    var hasHeader = true

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            if hasHeader { StoryHeader(story: story, isBeingWritten: isBeingWritten) }
            ForEach(story.parts) { view(for: $0.block).transition(.opacity) }
            let mentioned = story.titles(for: story.mentioned)
            if !mentioned.isEmpty {
                heading(Text("Also Mentioned"))
                titles(mentioned)
            }
            #if os(tvOS)
            // Its text's links can't be followed here.
            if let others = story.stories, !others.isEmpty {
                heading(Text("Directors Mentioned"))
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 40) {
                        ForEach(others) { StoryCard(story: $0, showsKicker: false, route: .story($0)).frame(width: 560) }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .focusSection()
            }
            #else
            // At the end, where it moves nothing somebody is reading.
            if !hasHeader { StoryCredit(story: story).padding(.top, Self.spacing) }
            #endif
        }
    }

    @ViewBuilder private func view(for block: Story.Block) -> some View {
        switch block {
        case .heading(let text):
            heading(Text(verbatim: text))
        case .text(let text):
            StoryText(story: story, text: text)
        case .image(let path, let caption, let credit):
            VStack(alignment: .leading, spacing: 6) {
                StoryImage(path: path).clipShape(.rect(cornerRadius: 14))
                let line = [caption, credit].compactMap(\.self).joined(separator: " ")
                if !line.isEmpty { Text(verbatim: line).font(.caption).foregroundStyle(.secondary) }
            }
        case .titles(let keys):
            titles(story.titles(for: keys))
        case .unknown:
            EmptyView()
        }
    }

    private func heading(_ text: Text) -> some View {
        text.font(.title2.bold())
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, Self.spacing)
    }

    private func titles(_ results: [SearchResult]) -> some View {
        VStack(spacing: 12) {
            ForEach(results) { StoryTitleRow(result: $0, isWatched: story.watched?.contains($0.key) == true) }
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private static var spacing: CGFloat {
        #if os(tvOS)
        32
        #else
        18
        #endif
    }
}

private struct StoryHeader: View {
    let story: Story
    let isBeingWritten: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if story.imageUrl != nil || keepsPlace {
                StoryImage(path: story.imageUrl).clipShape(.rect(cornerRadius: 14))
                if let caption = story.imageCaption {
                    Text(verbatim: caption).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let kicker = story.kicker {
                Text(verbatim: kicker).font(.subheadline.weight(.semibold)).textCase(.uppercase).foregroundStyle(.tint)
                    .padding(.top, 6)
            }
            Text(verbatim: story.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            if let subtitle = story.subtitle {
                Text(verbatim: subtitle).font(.title3).foregroundStyle(.secondary)
            }
            if !isBeingWritten { StoryCount(story: story) }
            StoryCredit(story: story)
            Divider()
        }
        .fixedSize(horizontal: false, vertical: true)
        #if os(tvOS)
        // The page scrolls only to what can take focus.
        .focusable()
        #endif
    }

    /// On a TV it would hide the text, and focus keeps the reader's place.
    private var keepsPlace: Bool {
        #if os(tvOS)
        false
        #else
        isBeingWritten
        #endif
    }
}

/// How many of its films are here.
struct StoryCount: View {
    let story: Story

    var body: some View {
        if let (here, all) = story.onHand {
            (here == all ? Text("You have all \(all) films") : Text("You have \(here) of these \(all) films"))
                .font(.subheadline.weight(.medium))
        }
    }
}

/// Who wrote it, and from what.
struct StoryCredit: View {
    let story: Story

    var body: some View {
        let line = [story.byline, story.source?.date.map(Self.date)].compactMap(\.self).joined(separator: " · ")
        VStack(alignment: .leading, spacing: 4) {
            if !line.isEmpty { Text(verbatim: line) }
            if let source = story.source {
                #if os(tvOS)
                Text(verbatim: source.name)
                #else
                if let url = source.url {
                    Link(destination: url) { Text(verbatim: source.name) }
                } else {
                    Text(verbatim: source.name)
                }
                #endif
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private static func date(_ value: String) -> String {
        guard let day = try? Date(value, strategy: .iso8601.year().month().day()) else { return value }
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = .gmt
        return day.formatted(style)
    }
}

/// Paragraphs. On Apple TV, where text can't be selected or its links
/// followed, each takes focus so the page can scroll through a long passage;
/// the movies it names have their own rows.
private struct StoryText: View {
    let story: Story
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(Story.paragraphs(text).enumerated()), id: \.offset) { _, paragraph in
                Group {
                    #if os(tvOS)
                    StoryParagraph(text: Text(plain(paragraph)))
                    #else
                    Text(story.styled(paragraph)).lineSpacing(5).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    #endif
                }
                .transition(.opacity)
            }
        }
        #if os(macOS)
        .font(.title3)
        #endif
    }

    #if os(tvOS)
    private func plain(_ paragraph: String) -> AttributedString {
        var text = story.styled(paragraph)
        text.link = nil
        return text
    }
    #endif
}

#if os(tvOS)
private struct StoryParagraph: View {
    let text: Text
    @FocusState private var focused: Bool

    var body: some View {
        text.lineSpacing(8)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(.primary.opacity(focused ? 0.1 : 0), in: .rect(cornerRadius: 14))
            .padding(.horizontal, -24)
            .focusable()
            .focused($focused)
    }
}
#endif

/// A movie in a story: its poster and where it has got to. Opens its page,
/// to play or get it.
struct StoryTitleRow: View {
    @Environment(StoryModel.self) private var model
    let result: SearchResult
    /// By whoever is signed in.
    let isWatched: Bool

    var body: some View {
        #if os(tvOS)
        Group {
            if let item {
                NavigationLink(value: item) { row }
            } else {
                NavigationLink(value: Route.movie(result)) { row }
            }
        }
        .buttonStyle(.card)
        #else
        NavigationLink(value: Self.page(for: result, in: model.library)) { row }
            .buttonStyle(.plain)
            .pointerHover()
            .contextMenu { DiscoveryMenu(result: result) }
        #endif
    }

    #if !os(tvOS)
    static func page(for result: SearchResult, in library: [ChurnAPI.LibraryItem]) -> Page {
        library.item(for: result).map(Page.title) ?? (result.kind == .series ? .show(ShowRoute(result: result)) : .movie(result))
    }
    #endif

    private var item: ChurnAPI.LibraryItem? { model.library.item(for: result) }

    private var row: some View {
        HStack(spacing: 14) {
            AsyncImage(url: result.imageUrl.flatMap { model.client?.resolve($0) }) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary).overlay { Image(systemName: "film").foregroundStyle(.tertiary) }
                }
            }
            .frame(width: Self.posterWidth, height: Self.posterWidth * 1.5)
            .clipShape(.rect(cornerRadius: 8))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: result.title).font(.headline)
                if let year = result.year {
                    Text(verbatim: String(year)).font(.subheadline).foregroundStyle(.secondary)
                }
                status.font(.subheadline)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(12)
        .background(.primary.opacity(0.08))
        .clipShape(.rect(cornerRadius: 14))
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var status: some View {
        #if os(tvOS)
        let status = model.requestStatus(for: result)
        #else
        let status = model.status(of: result)
        #endif
        if isWatched {
            Label("Watched", systemImage: "checkmark").foregroundStyle(.secondary)
        } else if item != nil {
            Label("In your library", systemImage: "checkmark.circle.fill").foregroundStyle(.tint)
        } else if let status {
            #if os(tvOS)
            status.text.foregroundStyle(.secondary)
            #else
            status.text.foregroundStyle(status.tint)
            #endif
        }
    }

    private static var posterWidth: CGFloat {
        #if os(tvOS)
        110
        #else
        60
        #endif
    }
}
