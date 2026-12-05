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
    private var next: (request: PlayRequest, label: LocalizedStringResource)? {
        if let resume = model.resumeItem(forSeries: item.id) {
            let which = Format.episode(resume.seasonNumber, resume.episodeNumber) ?? String(localized: "next episode")
            let label: LocalizedStringResource = resume.upNext == true || resume.positionTicks == 0
                ? "Play \(which)" : "Resume \(which)"
            return (PlayRequest(itemId: resume.id, title: resume.episodeTitle ?? item.name), label)
        }
        let first = (detail?.episodes ?? []).first { $0.availability == .jellyfin && $0.jellyfinId != nil && $0.seasonNumber > 0 }
        guard let first, let id = first.jellyfinId else { return nil }
        return (PlayRequest(itemId: id, title: first.title, startSeconds: 0),
                "Play \(Format.episode(first.seasonNumber, first.episodeNumber) ?? "")")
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
                        .focused($playFocused)
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
                if let detail {
                    // Its own view, so choosing a season redraws only the seasons and episodes.
                    SeasonBrowser(seasons: seasons, episodes: detail.episodes, initialSeason: firstSeason)
                }
                CreditsShelf(itemId: item.id)
            }
        }
        .defaultFocus($playFocused, true)
        .task(id: item.id) { await load() }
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

/// The season buttons and the chosen season's episodes.
struct SeasonBrowser: View {
    let seasons: [ShowSeason]
    let episodes: [ShowEpisode]
    @State private var season: Int?

    init(seasons: [ShowSeason], episodes: [ShowEpisode], initialSeason: Int?) {
        self.seasons = seasons
        self.episodes = episodes
        _season = State(initialValue: initialSeason)
    }

    var body: some View {
        let shown = episodes.filter { $0.seasonNumber == season }
        VStack(alignment: .leading, spacing: 48) {
            if seasons.count > 1 {
                SeasonPicker(seasons: seasons, selection: $season)
            }
            if !shown.isEmpty {
                Shelf(title: seasons.first { $0.seasonNumber == season }.map { Text(verbatim: $0.name) } ?? Text("Episodes")) {
                    ForEach(shown) { EpisodeCard(episode: $0) }
                }
            }
        }
    }
}

struct SeasonPicker: View {
    let seasons: [ShowSeason]
    @Binding var selection: Int?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 20) {
                ForEach(seasons) { s in
                    Button(s.name) { selection = s.seasonNumber }
                        .buttonStyle(.bordered)
                        .tint(s.seasonNumber == selection ? .accentColor : nil)
                }
            }
        }
        .scrollClipDisabled()
        .focusSection()
    }
}

struct EpisodeCard: View {
    @Environment(AppModel.self) private var model
    let episode: ShowEpisode

    private var playable: String? { episode.availability == .jellyfin ? episode.jellyfinId : nil }

    var body: some View {
        Button {
            if let id = playable { model.play(PlayRequest(itemId: id, title: episode.title)) }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Artwork(url: playable.flatMap { model.imageURL($0, width: 800) }, symbol: "tv",
                        width: CardSize.stillWidth, height: CardSize.stillHeight)
                    .opacity(playable == nil ? 0.4 : 1)
                    .overlay(alignment: .bottom) {
                        if let percent = episode.progressPercent, percent > 0, episode.played != true {
                            ProgressView(value: min(percent, 100), total: 100).padding(16)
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
