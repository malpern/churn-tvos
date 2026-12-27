import ChurnAPI
import SwiftUI

// Guides to a director, a kind of film, a movement or a technique. Ten come with
// Churn. Claude writes any other when someone asks, and the household keeps it.
// Browsing them, even the ones not written yet, costs nothing.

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

/// Discover's row of guides: the finished ones, then, with Claude on, a few
/// subjects to try.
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
                        ForEach(catalogue.guides.prefix(Self.most)) { FinishedGuide(guide: $0).frame(width: Self.cardWidth) }
                        ForEach(catalogue.ideas) { SubjectCard(subject: $0).frame(width: Self.subjectWidth) }
                        #if os(tvOS)
                        // A heading can't take focus, so the way to the page ends the row.
                        if !catalogue.groups.isEmpty { seeAll.frame(width: Self.subjectWidth) }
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
            Text("Guides").font(.title3.bold()).accessibilityAddTraits(.isHeader)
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
    private static let cardWidth: CGFloat = 560
    private static let subjectWidth: CGFloat = 340
    private static let spacing: CGFloat = 40
    #else
    private var margin: CGFloat { metrics.margin }
    private static let cardWidth: CGFloat = 290
    private static let subjectWidth: CGFloat = 170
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
                Text("Guides and Stories").font(.title3).fontWeight(Self.weight).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, margin)
                ScrollView(.horizontal) {
                    // Not lazy, so every card can be as tall as the tallest.
                    HStack(alignment: .top, spacing: Self.spacing) {
                        ForEach(reading.guides) { FinishedGuide(guide: $0).frame(width: Self.cardWidth) }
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
    private static let weight = Font.Weight.semibold
    #else
    private var margin: CGFloat { metrics.margin }
    private static let cardWidth: CGFloat = 260
    private static let spacing: CGFloat = 14
    private static let headingSpacing: CGFloat = 10
    private static let weight = Font.Weight.bold
    #endif
}

/// The guides the household has, then every subject there could be one to.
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
                Text("Guides").font(.title2.bold()).accessibilityAddTraits(.isHeader)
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
            Text("Guides need Claude, which an admin can turn on in Settings.").foregroundStyle(.secondary)
        }
        if !catalogue.guides.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Ready to Read").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: Self.columns(Self.cardWidth), alignment: .leading, spacing: Self.gap) {
                    ForEach(catalogue.guides) { FinishedGuide(guide: $0) }
                }
                #if os(tvOS)
                .focusSection()
                #endif
            }
        }
        if let group = catalogue.groups.first(where: { $0.id == chosen }) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Every Subject").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text("Claude can write a guide to any of these, and then it’s here for everyone in the house.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Picker("Kind of subject", selection: $chosen) {
                    ForEach(catalogue.groups) { Text(verbatim: $0.title).tag(Optional($0.id)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: Self.pickerWidth)
                .padding(.vertical, 6)
                LazyVGrid(columns: Self.columns(Self.subjectWidth), alignment: .leading, spacing: Self.gap) {
                    ForEach(group.subjects) { SubjectCard(subject: $0) }
                }
                #if os(tvOS)
                .focusSection()
                #endif
            }
        }
    }

    private static func columns(_ width: CGFloat) -> [GridItem] {
        [GridItem(.adaptive(minimum: width), spacing: gap, alignment: .top)]
    }

    #if os(tvOS)
    private static let cardWidth: CGFloat = 500
    private static let subjectWidth: CGFloat = 340
    private static let pickerWidth: CGFloat = 1100
    private static let gap: CGFloat = 40
    private static let spacing: CGFloat = 50
    #else
    private static let cardWidth: CGFloat = 260
    private static let subjectWidth: CGFloat = 150
    private static let pickerWidth: CGFloat = 480
    private static let gap: CGFloat = 12
    private static let spacing: CGFloat = 28
    #endif
}

private struct FinishedGuide: View {
    let guide: StorySummary

    var body: some View {
        StoryCard(story: guide, showsKicker: false, route: .guide(GuideOffer(state: .ok, id: guide.id, title: guide.title, subtitle: guide.subtitle)))
    }
}

/// A subject there could be a guide to. Opening it has nothing written; the
/// button on its page does.
private struct SubjectCard: View {
    let subject: GuideOffer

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
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: subject.title).font(.headline).lineLimit(2)
            Spacer(minLength: 0)
            Group {
                switch subject.state {
                case .ok: Label("Ready to read", systemImage: "book").foregroundStyle(.tint)
                case .writing: Text("Being written now").foregroundStyle(.secondary)
                case .ready: Text("Not written yet").foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
        .multilineTextAlignment(.leading)
        .padding(Self.padding)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: .infinity, alignment: .leading)
        .background(.primary.opacity(0.08))
        .clipShape(.rect(cornerRadius: 14))
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    #if os(tvOS)
    static let height: CGFloat = 170
    private static let padding: CGFloat = 24
    #else
    static let height: CGFloat = 92
    private static let padding: CGFloat = 14
    #endif
}

/// Under the results of a search for a subject: its guide, or the way to have
/// one written.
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

    private var route: StoryRoute {
        offer.isStory ? .story(StorySummary(id: offer.id, title: offer.title, subtitle: offer.subtitle)) : .guide(offer, asks: offer.state == .ready)
    }

    private var card: some View {
        HStack(spacing: Self.gap) {
            Image(systemName: "book").font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if offer.state == .ready {
                    Text("Write a guide to \(offer.title)").font(.headline)
                } else {
                    Text("A guide to \(offer.title)").font(.headline)
                }
                detail.font(.subheadline).foregroundStyle(.secondary)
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
        if offer.state == .writing { return Text("Being written now") }
        if let subtitle = offer.subtitle { return Text(verbatim: subtitle) }
        return Text("By Claude, from around the web. Takes about two minutes.")
    }

    #if os(tvOS)
    private static let gap: CGFloat = 28
    private static let width: CGFloat = 1000
    #else
    private static let gap: CGFloat = 16
    private static let width: CGFloat = 560
    #endif
}

/// A guide, section by section while it is written.
struct GuidePage: View {
    @Environment(GuideModel.self) private var model
    let offer: GuideOffer
    @State private var request: GuideRequest
    @State private var attempt = 0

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
        StoryScreen(title: offer.title, story: guide?.story) {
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
            // Fades in only while someone watches it being written.
            .animation(request.watched ? .easeOut(duration: 0.5) : nil, value: request.pieces)
        }
        .task(id: LoadKey(client: model.client, attempt: attempt)) {
            if let client = model.client { await request.follow(offer.id, client: client) }
        }
    }

    /// Before there is anything to read.
    private var beginning: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Guide").font(.subheadline.weight(.semibold)).textCase(.uppercase).foregroundStyle(.tint)
                Text(verbatim: guide?.title ?? offer.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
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
                explanation(state).foregroundStyle(.secondary)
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
        default: state.problem ?? Text("Claude couldn't write this just now. Try again in a while.")
        }
    }

    private var lostTouch: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Churn didn't answer.").foregroundStyle(.secondary)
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
        .font(.callout).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}
