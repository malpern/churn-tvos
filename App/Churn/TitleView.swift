import ChurnAPI
import SwiftUI

/// A movie or show: backdrop, facts, overview, and Play/Resume focused first.
struct TitleView: View {
    let item: LibraryItem

    var body: some View {
        switch item.type {
        case .movie: MoviePage(item: item)
        case .series: ShowPage(item: item)
        }
    }
}

/// The top of a title page, shared by movies and shows.
struct TitleHeader<Actions: View>: View {
    @Environment(AppModel.self) private var model
    let itemId: String
    let title: String
    let facts: String
    let overview: String?
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Spacer(minLength: 260)
            Text(title).font(.system(size: 64, weight: .bold)).lineLimit(2)
            if !facts.isEmpty { Text(facts).font(.callout).foregroundStyle(.secondary) }
            if let overview {
                Text(overview).font(.body).lineLimit(4).frame(maxWidth: 1100, alignment: .leading)
            }
            HStack(spacing: 24) { actions }.padding(.top, 12)
        }
        .frame(maxWidth: .infinity, minHeight: 640, alignment: .bottomLeading)
        .background(alignment: .top) { Backdrop(url: model.imageURL(itemId, .backdrop, width: 1920)) }
    }
}

struct MoviePage: View {
    @Environment(AppModel.self) private var model
    let item: LibraryItem
    @FocusState private var playFocused: Bool

    var body: some View {
        let resume = model.resumeItem(for: item.id)
        ScrollView {
          VStack(alignment: .leading, spacing: 56) {
            TitleHeader(itemId: item.id, title: item.name,
                        facts: Format.facts(year: item.year, runtimeMinutes: item.runtimeMinutes, rating: item.officialRating),
                        overview: item.overview) {
                if let resume {
                    Button {
                        model.play(PlayRequest(itemId: item.id, title: item.name))
                    } label: {
                        Label("Resume from \(Format.clock(Ticks.seconds(resume.positionTicks)))", systemImage: "play.fill")
                    }
                    .focused($playFocused)
                    Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                        model.play(PlayRequest(itemId: item.id, title: item.name, startSeconds: 0))
                    }
                } else {
                    Button("Play", systemImage: "play.fill") {
                        model.play(PlayRequest(itemId: item.id, title: item.name, startSeconds: 0))
                    }
                    .focused($playFocused)
                }
            }
            CreditsShelf(itemId: item.id)
            if let tmdbId = item.tmdbId { MovieExtras(tmdbId: tmdbId) }
          }
        }
        .defaultFocus($playFocused, true)
        .watchesDownloads()
    }
}

struct ShowPage: View {
    @Environment(AppModel.self) private var model
    let item: LibraryItem
    @State private var detail: ShowDetail?
    /// Seasons with something to watch (all of them if none has), worked out once on load.
    @State private var seasons: [ShowSeason] = []
    @State private var firstSeason: Int?
    @State private var problem: String?
    @FocusState private var playFocused: Bool

    /// What Play does: the episode in progress or up next, else the first one available.
    private var next: (request: PlayRequest, label: LocalizedStringResource, spoken: LocalizedStringResource)? {
        if let resume = model.resumeItem(forSeries: item.id) {
            let which = Format.episode(resume.seasonNumber, resume.episodeNumber) ?? String(localized: "next episode")
            let spoken = Format.spokenEpisode(resume.seasonNumber, resume.episodeNumber) ?? which
            let starting = resume.upNext == true || resume.positionTicks == 0
            return (PlayRequest(itemId: resume.id, title: resume.episodeTitle ?? item.name),
                    starting ? "Play \(which)" : "Resume \(which)",
                    starting ? "Play \(spoken)" : "Resume \(spoken)")
        }
        let first = (detail?.episodes ?? []).first { $0.playable && $0.seasonNumber > 0 }
        guard let first, let id = first.jellyfinId else { return nil }
        return (PlayRequest(itemId: id, title: first.title, startSeconds: 0),
                "Play \(Format.episode(first.seasonNumber, first.episodeNumber) ?? "")",
                "Play \(Format.spokenEpisode(first.seasonNumber, first.episodeNumber) ?? "")")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 48) {
                TitleHeader(itemId: item.id, title: item.name,
                            facts: Format.facts(year: item.year, runtimeMinutes: nil, rating: item.officialRating),
                            overview: item.overview) {
                    if let next {
                        Button {
                            model.play(next.request)
                        } label: {
                            Label { Text(next.label) } icon: { Image(systemName: "play.fill") }
                        }
                        .accessibilityLabel(Text(next.spoken))
                        .focused($playFocused)
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
                if let detail {
                    // Its own view, so choosing a season redraws only the seasons and episodes.
                    SeasonBrowser(seasons: seasons, episodes: detail.episodes, initialSeason: firstSeason,
                                  resumeId: model.resumeItem(forSeries: item.id)?.id)
                }
                CreditsShelf(itemId: item.id)
            }
        }
        .defaultFocus($playFocused, true)
        .task(id: item.id) {
            model.markSeen(item)
            await load()
        }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            let detail = try await client.show(jellyfinId: item.id)
            let watchable = detail.seasons.filter { $0.availableCount > 0 }
            seasons = watchable.isEmpty ? detail.seasons : watchable
            let resumeSeason = model.resumeItem(forSeries: item.id)?.seasonNumber
            firstSeason = resumeSeason ?? detail.defaultSeason ?? seasons.last?.seasonNumber
            self.detail = detail
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Season tabs and the chosen season's episodes, opened at the episode to
/// watch next: moving down onto the row lands on it.
struct SeasonBrowser: View {
    let seasons: [ShowSeason]
    let episodes: [ShowEpisode]
    /// The show's episode in progress or up next.
    let resumeId: String?
    @State private var season: Int?
    @FocusState private var focusedEpisode: String?

    init(seasons: [ShowSeason], episodes: [ShowEpisode], initialSeason: Int?, resumeId: String?) {
        self.seasons = seasons
        self.episodes = episodes
        self.resumeId = resumeId
        _season = State(initialValue: initialSeason)
    }

    private func shown(_ season: Int?) -> [ShowEpisode] { episodes.filter { $0.seasonNumber == season } }
    private func start(_ season: Int?) -> ShowEpisode? { ShowEpisode.start(in: shown(season), resumeId: resumeId) }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if seasons.count > 1 {
                SeasonTabs(seasons: seasons, selection: $season)
            } else if let only = seasons.first {
                Text(verbatim: only.name).font(.title3).fontWeight(.semibold)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 40) {
                        ForEach(shown(season)) { episode in
                            EpisodeCard(episode: episode).focused($focusedEpisode, equals: episode.id)
                        }
                    }
                }
                .scrollClipDisabled()
                .focusSection()
                .defaultFocus($focusedEpisode, start(season)?.id, priority: .userInitiated)
                .onAppear { scroll(proxy) }
                .onChange(of: season) { scroll(proxy) }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let id = start(season)?.id else { return }
        proxy.scrollTo(id, anchor: .leading)
    }
}

/// A row of season names above the episodes. As in Apple's TV app, moving
/// along it changes the season; there's nothing to press.
struct SeasonTabs: View {
    let seasons: [ShowSeason]
    @Binding var selection: Int?
    @FocusState private var focused: Int?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(seasons) { s in
                    Button { selection = s.seasonNumber } label: { Text(verbatim: s.name) }
                        .buttonStyle(SeasonTabStyle(selected: s.seasonNumber == selection))
                        .focused($focused, equals: s.seasonNumber)
                        .accessibilityAddTraits(s.seasonNumber == selection ? .isSelected : [])
                }
            }
        }
        .scrollClipDisabled()
        .focusSection()
        .defaultFocus($focused, selection, priority: .userInitiated)
        .onChange(of: focused) { _, season in
            if let season { selection = season }
        }
    }
}

struct SeasonTabStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Tab(label: configuration.label, selected: selected)
    }

    private struct Tab: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: ButtonStyleConfiguration.Label
        let selected: Bool

        var body: some View {
            label
                .font(.headline)
                .foregroundStyle(focused ? AnyShapeStyle(.black) : selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 28)
                .padding(.vertical, 12)
                .background(Capsule().fill(focused ? AnyShapeStyle(.white) : selected ? AnyShapeStyle(.white.opacity(0.18)) : AnyShapeStyle(.clear)))
                .scaleEffect(focused && !reduceMotion ? 1.06 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

struct EpisodeCard: View {
    @Environment(AppModel.self) private var model
    let episode: ShowEpisode

    private var playable: String? { episode.playable ? episode.jellyfinId : nil }

    private func play() {
        if let id = playable { model.play(PlayRequest(itemId: id, title: episode.title)) }
    }

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 10) {
                Artwork(url: playable.flatMap { model.imageURL($0, width: 800) }, symbol: "tv",
                        width: CardSize.stillWidth, height: CardSize.stillHeight)
                    .opacity(playable == nil ? 0.4 : 1)
                    .overlay(alignment: .bottom) {
                        if let percent = episode.progressPercent, percent > 0, episode.played != true {
                            ProgressView(value: min(percent, 100), total: 100).padding(16).accessibilityHidden(true)
                        }
                    }
                Text("\(episode.episodeNumber). \(episode.title)").font(.caption).lineLimit(1)
                status.font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: CardSize.stillWidth, alignment: .leading)
        }
        // Not .disabled: a disabled card can't take focus, which stops the
        // row scrolling past it. Pressing one we don't have does nothing.
        .buttonStyle(.borderless)
        .onPlayPauseCommand(perform: play)
        .accessibilityLabel(Text("Episode \(episode.episodeNumber), \(episode.title)"))
        .accessibilityValue(spokenStatus)
    }

    private var spokenStatus: Text {
        if episode.playable, episode.played != true, let percent = episode.progressPercent, percent > 0 {
            return Text(verbatim: Format.watched(percent: percent))
        }
        return status
    }

    private var status: Text {
        switch episode.availability {
        case .jellyfin:
            if episode.played == true { Text("Watched") }
            else { Text(verbatim: episode.runtimeMinutes.map(Format.duration(minutes:)) ?? "") }
        case .missing: Text("Not downloaded")
        case .upcoming: Text("Coming soon")
        }
    }
}
