import ChurnAPI
import SwiftUI

// Guides to a director, a kind of film, a movement or a technique. Ten come with
// Churn. Claude writes any other when someone asks, and the household keeps it.
// Every subject has films to see either way, and browsing them costs nothing.

#if os(tvOS)
private typealias GuideModel = AppModel
private typealias GuidesRoute = Route
#else
private typealias GuideModel = PhoneModel
private typealias GuidesRoute = Page
#endif

/// Follows a guide until it is finished, and has it written only when someone
/// pressed something to ask for it.
@MainActor @Observable
final class GuideRequest {
    private(set) var guide: Guide?
    /// Churn didn't answer.
    private(set) var failed = false
    /// Whether it was written while this page was open, when its parts fade in.
    private(set) var watched = false
    private var asking = false
    /// Pressed, and not yet asked for.
    @ObservationIgnored private var pressed: Bool
    @ObservationIgnored private let pause: @Sendable () async throws -> Void

    init(pressed: Bool, pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }) {
        self.pressed = pressed
        self.pause = pause
    }

    var writing: Bool { asking || guide?.state == .writing }

    /// Changes as each part arrives.
    var pieces: Int {
        (guide?.story?.blocks ?? []).reduce(0) { count, block in
            if case .text(let text) = block { count + Story.paragraphs(text).count } else { count + 1 }
        }
    }

    /// Ask the next time the page looks.
    func press() { pressed = true }

    /// For as long as the page is open. Coming back to it asks for nothing again.
    func follow(_ id: String, client: ChurnClient) async {
        failed = false
        var next: Guide?
        if pressed {
            pressed = false
            asking = true
            watched = true
            next = try? await client.askForGuide(id)
            asking = false
        } else {
            next = try? await client.guide(id)
        }
        var missed = 0
        while !Task.isCancelled {
            if let next {
                guide = next
                missed = 0
                guard next.state == .writing else { return }
                watched = true
            } else {
                missed += 1
                // The server goes on writing; only this page has lost touch.
                if guide?.state != .writing || missed > 5 { return failed = true }
            }
            do { try await pause() } catch { return }
            next = try? await client.guide(id)
        }
    }
}

/// Discover's row of guides: the finished ones, then a few subjects to try.
struct GuidesShelf: View {
    @Environment(GuideModel.self) private var model
    #if !os(tvOS)
    @Environment(\.discoverMetrics) private var metrics
    #endif
    @State private var catalogue: GuideCatalogue?

    var body: some View {
        // A VStack, not a Group: an empty Group's task would never run.
        VStack(alignment: .leading, spacing: 10) {
            if let catalogue, !catalogue.isEmpty {
                header(hasMore: !catalogue.groups.isEmpty)
                ScrollView(.horizontal) {
                    // Not lazy, so every card can be as tall as the tallest.
                    HStack(alignment: .top, spacing: Self.spacing) {
                        ForEach(catalogue.guides.prefix(Self.most)) { SubjectCard(subject: $0.offer).frame(width: Self.cardWidth) }
                        ForEach(catalogue.ideas) { SubjectCard(subject: $0).frame(width: Self.cardWidth) }
                        #if os(tvOS)
                        // A heading can't take focus, so the way to the page ends the row.
                        if !catalogue.groups.isEmpty { seeAll.frame(width: Self.cardWidth) }
                        #endif
                    }
                    .fixedSize(horizontal: false, vertical: true)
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
            guard let client = model.client else { catalogue = nil; return }
            let found = try? await client.guides()
            guard !Task.isCancelled, model.client == client else { return }
            catalogue = found
        }
    }

    private func header(hasMore: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Guides").heading(.shelf).accessibilityAddTraits(.isHeader)
            #if !os(tvOS)
            Spacer()
            if hasMore {
                NavigationLink(value: GuidesRoute.guides) { Text("See All").font(.subheadline) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("See All Guides")
            }
            #endif
        }
        .padding(.horizontal, margin)
    }

    #if os(tvOS)
    private var seeAll: some View {
        NavigationLink(value: GuidesRoute.guides) { SeeAllCard() }
            .buttonStyle(.card)
            .accessibilityLabel("See All Guides")
    }

    private var margin: CGFloat { 0 }
    private static let cardWidth: CGFloat = 400
    private static let spacing: CGFloat = 40
    #else
    private var margin: CGFloat { metrics.margin }
    private static let cardWidth: CGFloat = 230
    private static let spacing: CGFloat = 14
    #endif
    private static let most = 20
}

/// On a movie's page: the guides, directors and stories that recommend it.
/// Nothing when none does, or with an older Churn.
struct MovieGuides: View {
    @Environment(GuideModel.self) private var model
    #if !os(tvOS)
    @Environment(\.discoverMetrics) private var metrics
    #endif
    let tmdbId: Int
    /// With the movie it is for: another's must not show while this one's loads.
    @State private var loaded: (tmdbId: Int, reading: MovieReading)?

    var body: some View {
        VStack(alignment: .leading, spacing: Self.headingSpacing) {
            if let loaded, loaded.tmdbId == tmdbId, case let reading = loaded.reading, !(reading.guides.isEmpty && reading.stories.isEmpty) {
                Text("Guides and Stories")
                    #if os(tvOS)
                    .font(.title3).fontWeight(.semibold)
                    #else
                    .heading(.shelf)
                    #endif
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, margin)
                ScrollView(.horizontal) {
                    // Not lazy, so every card can be as tall as the tallest.
                    HStack(alignment: .top, spacing: Self.spacing) {
                        ForEach(reading.guides) { StoryCard(story: $0, showsKicker: false, route: .guide($0.offer)).frame(width: Self.cardWidth) }
                        ForEach(reading.stories) { StoryCard(story: $0, route: .story($0)).frame(width: Self.cardWidth) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, margin)
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                #if os(tvOS)
                .scrollClipDisabled()
                #endif
            }
        }
        #if os(tvOS)
        .focusSection()
        #endif
        .task(id: tmdbId) {
            // This also runs on coming back to the page, where clearing what is
            // there would cost a TV its place.
            guard let client = model.client, let found = try? await client.reading(recommending: tmdbId),
                  !Task.isCancelled else { return }
            loaded = (tmdbId, found)
        }
    }

    #if os(tvOS)
    private var margin: CGFloat { 0 }
    private static let cardWidth: CGFloat = 480
    private static let spacing: CGFloat = 40
    private static let headingSpacing: CGFloat = 20
    #else
    private var margin: CGFloat { metrics.margin }
    private static let cardWidth: CGFloat = 260
    private static let spacing: CGFloat = 14
    private static let headingSpacing: CGFloat = 10
    #endif
}

/// One finished guide, then every subject to explore.
struct GuidesPage: View {
    @Environment(GuideModel.self) private var model
    #if !os(tvOS)
    @Environment(\.discoverMetrics) private var metrics
    #endif
    @State private var catalogue: GuideCatalogue?
    @State private var chosen: String?
    @State private var failed = false
    @State private var attempt = 0

    private struct LoadKey: Equatable {
        let client: ChurnClient?
        let attempt: Int
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Self.spacing) {
                #if os(tvOS)
                Text("Guides").heading(.part).accessibilityAddTraits(.isHeader)
                #endif
                if let catalogue {
                    contents(catalogue)
                } else if failed {
                    ContentUnavailableView {
                        Label("Couldn’t Load the Guides", systemImage: "book")
                    } actions: {
                        Button("Try Again") { attempt += 1 }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
                }
            }
            #if !os(tvOS)
            .padding(.horizontal, metrics.margin)
            #endif
            .padding(.vertical, 20)
        }
        #if !os(tvOS)
        .navigationTitle("Guides")
        #endif
        .task(id: LoadKey(client: model.client, attempt: attempt)) {
            guard let client = model.client else { return }
            failed = false
            do {
                let found = try await client.guides()
                guard !Task.isCancelled, model.client == client else { return }
                if !found.groups.contains(where: { $0.id == chosen }) { chosen = found.groups.first?.id }
                catalogue = found
            } catch {
                guard !Task.isCancelled, model.client == client else { return }
                failed = catalogue == nil
            }
        }
    }

    @ViewBuilder
    private func contents(_ catalogue: GuideCatalogue) -> some View {
        if catalogue.isEmpty {
            Text("There are no guides here yet.").foregroundStyle(Brand.quiet)
        }
        if !catalogue.guides.isEmpty {
            // Another finished one each day.
            let day = Int(Date.now.timeIntervalSince1970 / 86_400)
            SubjectCard(subject: catalogue.guides[day % catalogue.guides.count].offer, isLarge: true)
                #if os(tvOS)
                .focusSection()
                #endif
        }
        if let group = catalogue.groups.first(where: { $0.id == chosen }) {
            VStack(alignment: .leading, spacing: SubjectGrid.gap) {
                Picker("Kind of subject", selection: $chosen) {
                    ForEach(catalogue.groups) { Text(verbatim: $0.title).tag(Optional($0.id)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: Self.pickerWidth)
                SubjectGrid(subjects: group.subjects)
            }
        }
    }

    #if os(tvOS)
    private static let pickerWidth: CGFloat = 1100
    private static let spacing: CGFloat = 50
    #else
    private static let pickerWidth: CGFloat = 480
    private static let spacing: CGFloat = 24
    #endif
}

extension GuideCatalogue {
    /// The subjects among these that this Churn has, in the same order.
    func subjects(_ ids: [String]) -> [GuideOffer] {
        let all = groups.flatMap(\.subjects)
        return ids.compactMap { id in all.first { $0.id == id } }
    }
}

private extension StorySummary {
    /// A finished guide, as something to open.
    var offer: GuideOffer { GuideOffer(state: .ok, id: id, title: title, subtitle: subtitle, imageUrl: imageUrl) }
}

/// Subjects by their pictures: two across on an iPhone, more where there is room.
private struct SubjectGrid: View {
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) private var width
    #endif
    let subjects: [GuideOffer]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: Self.gap) {
            ForEach(subjects) { SubjectCard(subject: $0) }
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private var columns: [GridItem] {
        #if os(tvOS)
        Array(repeating: GridItem(.flexible(), spacing: Self.gap), count: 4)
        #else
        width == .compact
            ? Array(repeating: GridItem(.flexible(), spacing: Self.gap), count: 2)
            : [GridItem(.adaptive(minimum: 200), spacing: Self.gap)]
        #endif
    }

    #if os(tvOS)
    static let gap: CGFloat = 40
    #else
    static let gap: CGFloat = 12
    #endif
}

/// A subject, by a still from one of its films. Opening it asks Claude for nothing.
private struct SubjectCard: View {
    let subject: GuideOffer
    /// Alone at the top of a page, with its line.
    var isLarge = false

    var body: some View {
        NavigationLink(value: GuidesRoute.guide(subject)) { card }
            #if os(tvOS)
            .buttonStyle(.card)
            #else
            .buttonStyle(.plain)
            .pointerHover()
            #endif
    }

    private var card: some View {
        PictureCard(title: Text(verbatim: subject.title), subtitle: isLarge ? subject.subtitle : nil,
                    picture: subject.imageUrl, isLarge: isLarge)
    }
}

/// A picture with its name over it: a way into a subject or a collection.
struct PictureCard: View {
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) private var width
    #endif
    let title: Text
    var subtitle: String?
    let picture: String?
    var symbol = "book"
    var ratio: CGFloat = 3 / 2
    /// Alone at the top of a page.
    var isLarge = false

    var body: some View {
        StoryImage(path: picture, ratio: isLarge ? 4 / 3 : ratio, height: isLarge ? Self.height(isCompact) : nil, symbol: symbol)
            .overlay(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    title
                        .font(isLarge ? .largeTitle.bold() : .headline)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                    if let subtitle {
                        Text(verbatim: subtitle).font(.title3).opacity(0.85)
                    }
                }
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(isLarge ? Self.padding * 1.6 : Self.padding)
                .padding(.top, Self.padding * 2)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(.rect(cornerRadius: 14))
            .contentShape(.rect(cornerRadius: 14))
            .accessibilityElement(children: .combine)
    }

    private var isCompact: Bool {
        #if os(tvOS)
        false
        #else
        width == .compact
        #endif
    }

    #if os(tvOS)
    private static func height(_ isCompact: Bool) -> CGFloat? { 520 }
    private static let padding: CGFloat = 24
    #else
    private static func height(_ isCompact: Bool) -> CGFloat? { isCompact ? nil : 400 }
    private static let padding: CGFloat = 12
    #endif
}

/// Under the results of a search for a subject: its films and guide or, about a
/// director, the way to have one written.
struct GuideOfferCard: View {
    let offer: GuideOffer

    var body: some View {
        NavigationLink(value: route) { card }
            #if os(tvOS)
            .buttonStyle(.card)
            #else
            .buttonStyle(.plain)
            .pointerHover()
            #endif
    }

    /// With films to see, opening it asks for nothing.
    private var asks: Bool { offer.state == .ready && offer.imageUrl == nil }

    private var route: StoryRoute {
        offer.isStory ? .story(StorySummary(id: offer.id, title: offer.title, subtitle: offer.subtitle)) : .guide(offer, asks: asks)
    }

    private var card: some View {
        HStack(spacing: Self.gap) {
            if let picture = offer.imageUrl {
                StoryImage(path: picture, ratio: 3 / 2).frame(width: Self.picture).clipShape(.rect(cornerRadius: 8))
            } else {
                Image(systemName: "book").font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                if offer.imageUrl != nil {
                    Text(verbatim: offer.title).font(.headline)
                } else if offer.state == .ready {
                    Text("Write a guide to \(offer.title)").font(.headline)
                } else {
                    Text("A guide to \(offer.title)").font(.headline)
                }
                detail.font(.subheadline).foregroundStyle(Brand.quiet)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(Self.gap)
        .background(.primary.opacity(0.08))
        .clipShape(.rect(cornerRadius: 14))
        .contentShape(.rect(cornerRadius: 14))
        .frame(maxWidth: Self.width)
        .accessibilityElement(children: .combine)
    }

    private var detail: Text {
        if let subtitle = offer.subtitle { return Text(verbatim: subtitle) }
        if offer.state == .writing { return Text("Being written now") }
        return Text("By Claude, from around the web. Takes about two minutes.")
    }

    #if os(tvOS)
    private static let gap: CGFloat = 28
    private static let width: CGFloat = 1000
    private static let picture: CGFloat = 180
    #else
    private static let gap: CGFloat = 16
    private static let width: CGFloat = 560
    private static let picture: CGFloat = 96
    #endif
}

/// A subject: its films at once or, when there is one, its guide first. Either
/// way it leads on to others. A guide written while someone is here appears
/// under the films, section by section, and moves nothing above it.
struct GuidePage: View {
    @Environment(GuideModel.self) private var model
    #if os(tvOS)
    @FocusState private var restsOnProgress: Bool
    #else
    @Environment(\.discoverMetrics) private var metrics
    #endif
    let offer: GuideOffer
    @State private var request: GuideRequest
    @State private var attempt = 0
    /// Asked for once: when a guide is finished they are arranged differently,
    /// which must not happen under someone reading.
    @State private var films: GuideFilms?
    @State private var filmsAnswered = false

    private struct LoadKey: Equatable {
        let client: ChurnClient?
        let attempt: Int
    }

    /// `asks` when "Write a guide to…" was pressed to get here. Writing one
    /// costs money, so nothing else may set it.
    init(offer: GuideOffer, asks: Bool) {
        self.offer = offer
        _request = State(initialValue: GuideRequest(pressed: asks))
    }

    private var guide: Guide? { request.guide }

    var body: some View {
        StoryScreen(title: offer.title, story: guide?.story, isWide: true) {
            VStack(alignment: .leading, spacing: Self.spacing) {
                if let page = films?.films, page.imageUrl != nil {
                    SubjectHeader(films: page)
                    rows(page)
                    underTheFilms
                    KeepExploring(subjects: films?.related ?? [])
                } else if filmsAnswered || offer.imageUrl == nil || guide?.state == .ok {
                    reading.frame(maxWidth: storyWidth, alignment: .leading)
                        .padding(.horizontal, margin)
                        .frame(maxWidth: .infinity)
                    if guide?.state == .ok, let page = films?.films { rows(page) }
                    if !request.writing { KeepExploring(subjects: films?.related ?? []) }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Fades in only while someone watches it being written.
            .animation(request.watched ? .easeOut(duration: 0.5) : nil, value: request.pieces)
        }
        .task(id: LoadKey(client: model.client, attempt: attempt)) {
            if let client = model.client { await request.follow(offer.id, client: client) }
        }
        .task(id: model.client) {
            // This also runs on coming back to the page.
            guard let client = model.client, films == nil else { return }
            let found = try? await client.guideFilms(offer.id)
            guard !Task.isCancelled else { return }
            films = found
            filmsAnswered = true
        }
    }

    /// The guide by itself, or the way to have one written.
    private var reading: some View {
        VStack(alignment: .leading, spacing: 28) {
            if let story = guide?.story {
                StoryContents(story: story, isBeingWritten: request.writing)
                if request.writing { progress(Text("Writing…")) }
                if request.failed { lostTouch }
            } else {
                beginning
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rows(_ page: Story) -> some View {
        ForEach(page.rows) { row in
            #if os(tvOS)
            // The shelf is as tall as its first card, and a longer title runs below it.
            TitleShelf(title: Text(verbatim: row.title), results: row.films).focusSection().padding(.bottom, 40)
            #else
            TitleRow(title: Text(verbatim: row.title), results: row.films)
            #endif
        }
    }

    /// Under a subject's films: the offer of a guide, then the guide.
    @ViewBuilder private var underTheFilms: some View {
        let state = guide?.state
        VStack(alignment: .leading, spacing: 20) {
            #if os(tvOS)
            // Above the text, so that the remote has somewhere to rest and
            // reading starts at the beginning.
            if request.writing || guide?.story != nil {
                Group {
                    if request.writing { progress(progressText) } else if let story = guide?.story { StoryCredit(story: story) }
                }
                .focusable()
                .focused($restsOnProgress)
            }
            #endif
            if let story = guide?.story {
                StoryContents(story: story, isBeingWritten: request.writing, hasHeader: false)
            }
            #if !os(tvOS)
            if request.writing { progress(progressText) }
            #endif
            if request.failed, request.watched {
                lostTouch
            } else if !request.writing, state == .ready || state == .unavailable {
                WriteCard(problem: request.watched ? state?.problem ?? Text(Self.failure) : nil) {
                    request.press()
                    attempt += 1
                    #if os(tvOS)
                    restsOnProgress = true
                    #endif
                }
            }
        }
        .frame(maxWidth: storyWidth, alignment: .leading)
        .padding(.horizontal, margin)
    }

    private var progressText: Text { guide?.story == nil ? Text("Reading about it…") : Text("Writing…") }

    private static let failure: LocalizedStringKey = "Claude couldn't write this just now. Try again in a while."

    #if os(tvOS)
    private var margin: CGFloat { 0 }
    private static let spacing: CGFloat = 50
    #else
    private var margin: CGFloat { metrics.margin }
    private static let spacing: CGFloat = 28
    #endif

    /// Before there is anything to read.
    private var beginning: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Guide").font(.subheadline.weight(.semibold)).textCase(.uppercase).foregroundStyle(.tint)
                Text(verbatim: guide?.title ?? offer.title).heading(.page).accessibilityAddTraits(.isHeader)
                if request.writing {
                    progress(Text("Reading about it…"))
                } else if guide == nil, !request.failed {
                    ProgressView()
                }
            }
            #if os(tvOS)
            // Something for the remote to rest on until there is text.
            .focusable(request.writing)
            #endif
            if request.failed {
                lostTouch
            } else if let state = guide?.state, !request.writing {
                explanation(state).foregroundStyle(Brand.quiet)
                if state == .ready || state == .unavailable {
                    Button(state == .ready ? "Write the Guide" : "Try Again") {
                        request.press()
                        attempt += 1
                    }
                    .buttonStyle(.borderedProminent)
                    #if !os(tvOS)
                    // White can't be read on the pale accent.
                    .foregroundStyle(Brand.onAccent)
                    #endif
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func explanation(_ state: TitleNotes.State) -> Text {
        switch state {
        case .ready: Text("Nobody has asked for this guide yet. Claude writes it from around the web, which takes about two minutes.")
        case .off: Text("Guides need Claude, which an admin can turn on in Settings.")
        case .unsourced: Text("Too little has been written about this to make a guide.")
        default: state.problem ?? Text(Self.failure)
        }
    }

    private var lostTouch: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Churn didn't answer.").foregroundStyle(Brand.quiet)
            Button("Try Again") { attempt += 1 }
        }
    }

    private func progress(_ text: Text) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                #if !os(tvOS)
                .controlSize(.small)
                #endif
            text
        }
        .font(.callout).foregroundStyle(Brand.quiet)
        .accessibilityElement(children: .combine)
    }
}

/// What a subject opens to: its picture, a line about it, and how many of its
/// films are here.
private struct SubjectHeader: View {
    #if !os(tvOS)
    @Environment(\.discoverMetrics) private var metrics
    @Environment(\.horizontalSizeClass) private var width
    #endif
    let films: Story

    var body: some View {
        #if os(tvOS)
        // Over the picture, so that the first films are on screen too.
        StoryImage(path: films.imageUrl, height: 520)
            .overlay(alignment: .bottom) {
                words.foregroundStyle(.white)
                    .padding(40).padding(.top, 80)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(.rect(cornerRadius: 20))
        #else
        VStack(alignment: .leading, spacing: 16) {
            StoryImage(path: films.imageUrl, height: width == .compact ? nil : 400).clipShape(.rect(cornerRadius: 14))
            words
        }
        .padding(.horizontal, metrics.margin)
        #endif
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: films.title).heading(.page).accessibilityAddTraits(.isHeader)
            if let line = films.subtitle { Text(verbatim: line).font(.title3).opacity(0.75) }
            StoryCount(story: films)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The one thing here that costs money, so it says who does it and waits to be pressed.
private struct WriteCard: View {
    /// What went wrong for whoever just tried.
    let problem: Text?
    let write: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 24) {
                words
                Spacer(minLength: 0)
                button
            }
            VStack(alignment: .leading, spacing: 16) {
                words
                button
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Self.padding)
        .background(.primary.opacity(0.08), in: .rect(cornerRadius: 14))
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Want the story behind them?").font(.headline)
            (problem ?? Text("Claude can write a guide in about two minutes."))
                .font(.subheadline).foregroundStyle(Brand.quiet)
        }
    }

    private var button: some View {
        Button(problem == nil ? "Write the Guide" : "Try Again", action: write)
            .buttonStyle(.borderedProminent)
            #if !os(tvOS)
            // White can't be read on the pale accent.
            .foregroundStyle(Brand.onAccent)
            #endif
    }

    #if os(tvOS)
    private static let padding: CGFloat = 32
    #else
    private static let padding: CGFloat = 18
    #endif
}

/// At the end of every guide, so that there is always somewhere to go next.
struct KeepExploring: View {
    #if !os(tvOS)
    @Environment(\.discoverMetrics) private var metrics
    #endif
    let subjects: [GuideOffer]

    var body: some View {
        if !subjects.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Keep Exploring").heading(.shelf).accessibilityAddTraits(.isHeader)
                SubjectGrid(subjects: subjects)
            }
            #if !os(tvOS)
            .padding(.horizontal, metrics.margin)
            #endif
        }
    }
}
