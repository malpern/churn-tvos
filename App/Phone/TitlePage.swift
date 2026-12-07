import ChurnAPI
import SwiftUI

/// A movie or show: its backdrop, facts and overview, Play or Resume, and a
/// show's seasons and episodes.
struct TitlePage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let item: ChurnAPI.LibraryItem
    @State private var detail: ShowDetail?
    @State private var seasons: [ShowSeason] = []
    @State private var season: Int?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // A wider, shorter picture on a large screen, so the title
                // and Play are still on it without scrolling.
                Still(url: model.image(item.id, .backdrop, width: 1600),
                      symbol: item.type == .movie ? "film" : "tv", ratio: layout.isLarge ? 2.4 : 16 / 9)
                    .clipShape(.rect(cornerRadius: 0))
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 80)
                    }
                    .accessibilityHidden(true)
                // On a large screen the facts and buttons sit beside the
                // seasons and episodes. One layout that changes shape, so
                // folding keeps the chosen season and scroll position.
                columns {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(verbatim: item.name).font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        let facts = Format.facts(year: item.year,
                                                 runtimeMinutes: item.type == .movie ? item.runtimeMinutes : nil,
                                                 rating: item.officialRating)
                        if !facts.isEmpty { Text(verbatim: facts).font(.subheadline).foregroundStyle(.secondary) }
                        playButtons.padding(.vertical, 4)
                        if let overview = item.overview { Text(verbatim: overview).font(.callout) }
                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: layout.titleInColumns ? layout.titleColumnWidth : nil, alignment: .leading)
                    if detail != nil { episodes.padding(.top, layout.titleInColumns ? 0 : 12) }
                }
                .padding(.horizontal, layout.margin)
            }
            .padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: item.id) { await load() }
    }

    private var columns: AnyLayout {
        layout.titleInColumns
            ? AnyLayout(HStackLayout(alignment: .top, spacing: layout.margin))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
    }

    // MARK: Play

    private struct Choice {
        let request: PlayRequest
        let label: String
    }

    /// What Play does: resume, the show's next episode, or the start.
    private var choice: Choice? {
        if item.type == .movie {
            if let resume = model.resumeItem(for: item.id) {
                return Choice(request: PlayRequest(itemId: item.id, title: item.name),
                              label: String(localized: "Resume from \(Format.clock(Ticks.seconds(resume.positionTicks)))"))
            }
            return Choice(request: PlayRequest(itemId: item.id, title: item.name, startSeconds: 0),
                          label: String(localized: "Play"))
        }
        if let resume = model.resumeItem(forSeries: item.id) {
            let which = Format.episode(resume.seasonNumber, resume.episodeNumber) ?? String(localized: "Next Episode")
            let starting = resume.upNext == true || resume.positionTicks == 0
            return Choice(request: PlayRequest(itemId: resume.id, title: resume.episodeTitle ?? item.name),
                          label: starting ? String(localized: "Play \(which)") : String(localized: "Resume \(which)"))
        }
        guard let first = detail?.episodes.first(where: { $0.playable && $0.seasonNumber > 0 }),
              let id = first.jellyfinId else { return nil }
        return Choice(request: PlayRequest(itemId: id, title: first.title, startSeconds: 0),
                      label: String(localized: "Play \(Format.episode(first.seasonNumber, first.episodeNumber) ?? "")"))
    }

    @ViewBuilder private var playButtons: some View {
        if let choice {
            VStack(spacing: 10) {
                Button {
                    model.play(choice.request)
                } label: {
                    Label { Text(verbatim: choice.label) } icon: { Image(systemName: "play.fill") }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                }
                .buttonStyle(.glassProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .controlSize(.large)
                // Everything else, smaller, in one row under Play, as in
                // the TV app: one clear thing to do, and the rest nearby.
                HStack(alignment: .top, spacing: 4) {
                    if item.type == .movie, model.resumeItem(for: item.id) != nil {
                        Button {
                            model.play(PlayRequest(itemId: item.id, title: item.name, startSeconds: 0))
                        } label: {
                            ActionLabel(Text("Start Over")) { Image(systemName: "arrow.counterclockwise") }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Play from Beginning"))
                    }
                    CaptionsButton()
                    if item.type == .movie {
                        DownloadButton(itemId: item.id, seriesId: nil)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
                if item.type == .movie, let problem = model.offline.problem(item.id) {
                    Text(verbatim: problem).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: Seasons and episodes

    private var shown: [ShowEpisode] { detail?.episodes.filter { $0.seasonNumber == season } ?? [] }

    @ViewBuilder private var episodes: some View {
        VStack(alignment: .leading, spacing: 14) {
            if seasons.count > 1 {
                // A heading that opens the list of seasons, lined up with the
                // rest of the page.
                Menu {
                    Picker("Season", selection: $season) {
                        ForEach(seasons) { Text(verbatim: $0.name).tag(Optional($0.seasonNumber)) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: seasons.first { $0.seasonNumber == season }?.name ?? "")
                        Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                }
                .accessibilityLabel(Text("Season"))
                .accessibilityValue(Text(verbatim: seasons.first { $0.seasonNumber == season }?.name ?? ""))
            } else if let only = seasons.first {
                ShelfTitle(LocalizedStringKey(only.name))
            }
            ForEach(shown) { EpisodeRow(episode: $0, seriesId: item.id) }
        }
    }

    private func load() async {
        guard item.type == .series, detail == nil, let client = model.client else { return }
        do {
            let detail = try await client.show(jellyfinId: item.id)
            let watchable = detail.seasons.filter { $0.availableCount > 0 }
            seasons = watchable.isEmpty ? detail.seasons : watchable
            season = model.resumeItem(forSeries: item.id)?.seasonNumber ?? detail.defaultSeason ?? seasons.last?.seasonNumber
            self.detail = detail
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// An episode: its still, number and title, and how far it's watched.
struct EpisodeRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let episode: ShowEpisode
    let seriesId: String

    private var playable: String? { episode.playable ? episode.jellyfinId : nil }

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            play
            if let id = playable {
                DownloadButton(itemId: id, seriesId: seriesId, compact: true)
            }
        }
    }

    private var play: some View {
        Button {
            if let id = playable { model.play(PlayRequest(itemId: id, title: episode.title)) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Still(url: playable.flatMap { model.image($0, width: 400) })
                    .frame(width: layout.episodeStillWidth)
                    .opacity(playable == nil ? 0.4 : 1)
                    .overlay(alignment: .bottom) {
                        if let percent = episode.progressPercent, percent > 0, episode.played != true {
                            ProgressView(value: min(percent, 100), total: 100).tint(.white).padding(8)
                        }
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(episode.episodeNumber). \(episode.title)")
                        .font(.subheadline.weight(.semibold)).lineLimit(2)
                    status.font(.footnote).foregroundStyle(.secondary)
                    if let overview = episode.overview {
                        Text(verbatim: overview).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(playable == nil)
        .accessibilityElement(children: .combine)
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
