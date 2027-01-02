import ChurnAPI
import ChurnPlayback
import SwiftUI

/// A show's seasons and episodes, with what each one offers: Play, Get, or
/// how far along its download is, as the iTunes Store sells a show by the
/// season or by the episode.
struct ShowEpisodes: View {
    @Environment(PhoneModel.self) private var model
    let getting: ShowGetting
    /// The season to open on, when there's a reason (where watching left off).
    var preferredSeason: Int?
    /// Jellyfin's id for the show, for saving episodes to this iPhone.
    var seriesId: String?
    @State private var season: Int?
    @State private var confirmingAll = false
    /// A season that won't fit here.
    @State private var tooBig: SeasonTooBig?
    /// What was saved when it was asked about: a download that ends meanwhile isn't included.
    @State private var removing: Removal?

    private var seasons: [ShowSeason] { getting.shownSeasons }
    private var current: ShowSeason? { seasons.first { $0.seasonNumber == season } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let current, let button = getting.seasonButton(for: current) {
                seasonButton(current, title: button.title, detail: button.detail)
            }
			if UIDevice.current.userInterfaceIdiom == .phone,
			   getting.episodes(in: season ?? -1).contains(where: { getting.action(for: $0) == .get }) {
				Text("Get adds an episode to the library, then saves it on this iPhone over Wi-Fi.")
					.font(.footnote).foregroundStyle(Brand.quiet)
			}
            if getting.scanning { ProgressView("Scanning for episodes…") }
            if getting.libraryDelayed {
                Button("Check Library Again") { Task { await getting.checkLibraryAgain() } }
            }
            if let notice = getting.notice {
                Label(notice, systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(Brand.quiet)
            }
            VStack(alignment: .leading, spacing: 14) {
                ForEach(getting.episodes(in: season ?? -1)) { episode in
                    EpisodeRow(episode: episode, seriesId: seriesId, getting: getting)
                }
            }
            .swipeableRows()
        }
        .onChange(of: getting.detail?.seasons.count, initial: true) {
            if season == nil { season = getting.startingSeason(preferring: preferredSeason) }
        }
        .task(id: season) {
            getting.clearNotice()
            if let season { await getting.prepare(season: season) }
        }
        .modifier(SeasonEstimateRefresh(getting: getting, season: season))
        .task { await getting.watch() }
        .confirmationDialog(Text("Get Every Season?"), isPresented: $confirmingAll, titleVisibility: .visible) {
            Button("Get All Seasons") { Task { await getting.getAllSeasons() } }
        } message: {
            let offer = getting.allSeasonsOffer
            Text(verbatim: String(localized: "Churn downloads \(ShowGetting.amount(episodes: offer.episodes, bytes: offer.bytes)) to your library."))
        }
        .alert("Not Enough Space", isPresented: Binding(get: { tooBig != nil }, set: { if !$0 { tooBig = nil } }), presenting: tooBig) { _ in
            Button("OK") {}
        } message: { season in
            Text("This needs up to \(season.needed.formatted(.byteCount(style: .file))), and \(season.free.formatted(.byteCount(style: .file))) is free for downloads. Free up space, or download fewer episodes.")
        }
        .confirmationDialog(Text("Remove \(removing?.name ?? "") from this \(ThisDevice.name)?"),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { season in
            Button("Remove ^[\(season.ids.count) Download](inflect: true)", role: .destructive) {
                Task { await model.removeSaved(season.ids) }
            }
        } message: { _ in
            Text("It stays in your library.")
        }
    }

    @ViewBuilder private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            if seasons.count > 1 {
                // A heading that opens the list of seasons, lined up with the
                // rest of the page.
                Menu {
                    Picker("Season", selection: $season) {
                        ForEach(seasons) { Text(verbatim: $0.name).tag(Optional($0.seasonNumber)) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: current?.name ?? "")
                        Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold))
                            .foregroundStyle(Brand.quiet)
                    }
                    .heading(.shelf)
                }
                .accessibilityLabel(Text("Season"))
                .accessibilityValue(Text(verbatim: current?.name ?? ""))
            } else if let only = seasons.first {
                ShelfTitle(LocalizedStringKey(only.name))
            }
            Spacer(minLength: 0)
            let saves = saves
            let offersAll = seasons.count > 1 && getting.allSeasonsOffer.episodes > 0
            if offersAll || !saves.isEmpty {
                Menu {
                    if let current { savingChoices(current.name, saves) }
                    if offersAll {
                        Button("Get All Seasons", systemImage: "square.stack.3d.down.right") { confirmingAll = true }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(Text("More"))
            }
        }
    }

    private var saves: SeasonSaves {
        SeasonSaves(getting.episodes(in: season ?? -1), seriesId: seriesId, getting: getting, model: model)
    }

    /// Saves the whole season here, stops that, or takes it off again.
    @ViewBuilder private func savingChoices(_ name: String, _ saves: SeasonSaves) -> some View {
        if !saves.missing.isEmpty, model.client != nil {
            Button {
                tooBig = model.saveSeason(saves.missing)
            } label: {
                Label("Download \(name) to \(ThisDevice.name)", systemImage: "arrow.down.circle")
                Text("^[\(saves.missing.count) episode](inflect: true) · up to \(saves.bytes.formatted(.byteCount(style: .file)))")
            }
        }
        if !saves.moving.isEmpty {
            Button("Stop Downloading \(name)", systemImage: "stop.circle") {
                Task { await model.stopSaving(saves.moving) }
            }
        }
        if !saves.saved.isEmpty {
            Button("Remove \(name) from \(ThisDevice.name)", systemImage: "trash", role: .destructive) {
                removing = Removal(name: name, ids: saves.saved)
            }
        }
    }

    private struct Removal {
        let name: String
        let ids: [String]
    }

    private func seasonButton(_ season: ShowSeason, title: String, detail: String) -> some View {
        Button {
            Task { await getting.getSeason(season.seasonNumber) }
        } label: {
            HStack(spacing: 12) {
                if case .working = getting.action(for: season.seasonNumber) {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.down.circle.fill").font(.title2)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.headline)
                    Text(verbatim: detail).font(.footnote).foregroundStyle(Brand.quiet)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        .tint(Brand.accent)
        .downloadOptions { await getting.getSeason(season.seasonNumber, quality: $0) }
        .disabled({ if case .working = getting.action(for: season.seasonNumber) { true } else { false } }())
    }
}

/// An episode: its still, number and title, how far it's watched, and Get or
/// its download's progress when it isn't here yet. Swiping right gets or
/// downloads it; swiping left stops or removes it. Pressing and holding
/// offers the same, and Play.
struct EpisodeRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let episode: ShowEpisode
    let seriesId: String?
    let getting: ShowGetting
    @State private var confirmingCancel = false

	private var phone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
	private var pending: PhoneModel.EpisodeSave? {
		model.episodeSaves.first { $0.matches(episode, showID: getting.sonarrId) }
	}

	private var requesting: Bool {
		phone && model.requesting.contains([model.signOuts,getting.sonarrId ?? -1,episode.seasonNumber,episode.episodeNumber])
	}

	private func get() {
		if phone { model.getAndSave(episode, getting:getting, seriesId:seriesId) }
		else { Task { await getting.getEpisode(episode) } }
	}

    private var playable: String? { episode.playable ? episode.jellyfinId : nil }

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
			VStack(alignment: .leading, spacing: 4) {
				play
				if let pending {
					let failed = model.failedRequests["episode." + pending.id.uuidString] != nil ||
						pending.itemID.flatMap { model.offline.problems[$0] } != nil
					Text(failed ? "Couldn’t save to iPhone. Retry in Downloads." : "Queued for iPhone")
						.font(.footnote).foregroundStyle(Brand.quiet)
						.padding(.leading, layout.episodeStillWidth + 12)
						.accessibilityActions {
							if !model.submitting.contains(pending.id) {
								Button("Cancel iPhone Download") { model.cancelSave(pending.id) }
							}
						}
				} else if queued {
					Text("Queued for \(ThisDevice.name)")
						.font(.footnote).foregroundStyle(Brand.quiet)
						.padding(.leading, layout.episodeStillWidth + 12)
				}
			}
			if pending == nil, let id = playable, let seriesId {
                DownloadButton(itemId: id, seriesId: seriesId, compact: true)
            }
            action
        }
        .contentShape(.rect)
        .swipeActions(edge: .leading) { fetch(swiped: true).tint(.blue) }
        // Not on a full swipe: a slip shouldn't cost a finished download.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { drop(swiped: true).tint(.red) }
        .contextMenu {
            if let id = playable {
                Button("Play", systemImage: "play.fill") { model.play(PlayRequest(itemId: id, title: episode.title)) }
                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                    model.play(PlayRequest(itemId: id, title: episode.title, startSeconds: 0))
                }
                TVChoices(itemId: id)
            }
            fetch(swiped: false)
            drop(swiped: false)
        }
        .sensoryFeedback(.warning, trigger: confirmingCancel) { _, asking in asking }
        .confirmationDialog(Text("Stop downloading this episode?"), isPresented: $confirmingCancel, titleVisibility: .visible) {
			Button("Stop Download", role: .destructive) {
				let id = pending?.id
				Task {
					await getting.cancel(episode) {
						if let id { model.cancelSave(id) }
					}
				}
			}
        }
    }

    private var queued: Bool { playable.map(model.isQueued) ?? false }

    private var saved: OfflineTitle? { playable.flatMap { model.offline.title($0) } }

    /// Get it for Churn, or once it's there, save it on this device.
    @ViewBuilder private func fetch(swiped: Bool) -> some View {
        if getting.action(for: episode) == .get {
            RowAction(full: String(localized: "Get Episode"), short: String(localized: "Get"),
					  symbol: phone ? "plus.circle" : "arrow.down.circle", swiped: swiped) { get() }.disabled(requesting)
		} else if pending == nil, !queued, let id = playable, let seriesId, model.client != nil {
            switch saved?.state {
            case nil:
                RowAction(full: String(localized: "Download to \(ThisDevice.name)"), short: String(localized: "Save"),
                          symbol: "arrow.down.circle", swiped: swiped) { model.download(id, seriesId: seriesId) }
            case .failed:
                Button("Try Again", systemImage: "arrow.clockwise") { model.download(id, seriesId: seriesId) }
            case .downloading, .ready:
                EmptyView()
            }
        }
    }

    /// Stop its download, or remove it from this device.
    @ViewBuilder private func drop(swiped: Bool) -> some View {
        if case .downloading = getting.action(for: episode) {
            RowAction(full: String(localized: "Stop Download"), short: String(localized: "Stop"), symbol: "stop.circle",
                      role: swiped ? nil : .destructive, swiped: swiped) { confirmingCancel = true }
        } else if queued, let id = playable {
            RowAction(full: String(localized: "Stop Download"), short: String(localized: "Stop"), symbol: "stop.circle",
                      role: swiped ? nil : .destructive, swiped: swiped) { model.unqueue([id]) }
        } else if let saved {
            // The episode stays, so a swipe mustn't animate its row away.
            RemoveDownload(title: saved, swiped: swiped, role: swiped ? nil : .destructive)
        }
    }

    @ViewBuilder private var action: some View {
        switch getting.action(for: episode) {
        case .get:
			Button(action: get) {
				if phone {
					Text("Get").font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
				} else {
					Image(systemName: "arrow.down.circle").font(.title2).frame(width: 44, height: 44)
				}
            }
            .buttonStyle(.plain)
            .foregroundStyle(Brand.accent)
            .disabled(requesting)
            .accessibilityLabel(Text("Get Episode \(episode.episodeNumber)"))
        case .working, .importing:
            ProgressView().frame(width: 44, height: 44)
        case let .downloading(progress):
            Button {
                confirmingCancel = true
            } label: {
                ZStack {
                    Circle().stroke(.secondary.opacity(0.3), lineWidth: 3)
                    Circle().trim(from: 0, to: max(progress, 0.03))
                        .stroke(Brand.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(Brand.accent)
                }
                .frame(width: 26, height: 26)
                .frame(width: 44, height: 44)
                .animation(.smooth, value: progress)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Stop Downloading"))
            .accessibilityValue(Text(verbatim: "\(Int((progress * 100).rounded()))%"))
        case .play, .upcoming, .notFound, .delayed:
            EmptyView()
        }
    }

    private var play: some View {
        Button {
            if let id = playable { model.play(PlayRequest(itemId: id, title: episode.title)) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Still(url: playable.flatMap { model.image($0, width: 400) } ?? model.image(episode.imageUrl))
                    .frame(width: layout.episodeStillWidth)
                    .opacity(playable == nil ? 0.4 : 1)
                    .overlay(alignment: .bottom) {
                        if let percent = episode.progressPercent, percent > 0, episode.played != true {
                            ProgressView(value: min(percent, 100), total: 100).tint(.white).padding(8)
                        }
                    }
                    .showsFindingOut(playable)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(episode.episodeNumber). \(episode.title)")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Brand.text).lineLimit(2)
                    Text(verbatim: getting.statusLine(for: episode, runtime: Format.duration(minutes:)))
                        .font(.footnote).foregroundStyle(Brand.quiet)
                    if let overview = episode.overview {
                        Text(verbatim: overview).font(.footnote).foregroundStyle(Brand.quiet).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .dimmed(playable.map { !model.playsNow($0) && model.findingOut != $0 } ?? false)
        .disabled(playable == nil)
        .accessibilityElement(children: .combine)
    }
}

/// A show from search: added to Churn when it opens, so its seasons and
/// episodes can be got one by one or a season at a time.
struct ShowPage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let route: ShowRoute
    @State private var getting: ShowGetting?
    @State private var trailer: Trailer?

    private var result: SearchResult { route.result }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    Still(url: model.image(getting?.detail?.series.imageUrl ?? result.imageUrl), symbol: "tv", ratio: 2 / 3)
                        .frame(width: 120)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: result.title).heading(.part).accessibilityAddTraits(.isHeader)
                        let facts = [result.year.map(String.init), getting?.detail?.series.network].compactMap { $0 }
                        if !facts.isEmpty {
                            Text(verbatim: facts.joined(separator: " · ")).font(.subheadline).foregroundStyle(Brand.quiet)
                        }
                    }
                }
                FictionContext()
                if let overview = getting?.detail?.series.overview ?? result.overview {
                    Text(verbatim: overview).font(.callout).foregroundStyle(Brand.text)
                }
                ActionRow { _ in
                    TrailerButton(trailer: trailer, title: TrailerOf(result), art: model.image(result.imageUrl),
                                  client: model.client) { model.stopPlaying() }
                    WatchLaterButton(title: result, named: true)
                }
                .buttonStyle(.glass)
                .tint(.primary)
                .hoverEffect(.highlight)
                if let getting {
                    if let problem = model.problem(with: getting) {
                        ProblemLabel(problem).font(.footnote).foregroundStyle(Brand.quiet)
                    } else if getting.detail == nil {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 24)
                    } else {
                        ShowEpisodes(getting: getting).padding(.top, 8)
                    }
                }
            }
            .padding(layout.margin)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(Text(verbatim: result.title))
        .navigationBarTitleDisplayMode(.inline)
        .findsTrailer(of: TrailerOf(result), client: model.client, revision: model.extras.revision, into: $trailer)
        .loads(route, failed: getting?.problem != nil) {
            // What's here stays when the connection goes, and a season being got keeps its place.
            getting = model.showGetting(.search(result), keeping: getting)
            await model.load(getting)
        }
    }
}
