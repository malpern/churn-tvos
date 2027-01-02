import ChurnAPI
import ChurnPlayback
import Foundation

/// An episode waiting its turn to be saved on this device, or a movie Churn is
/// still getting ready.
struct QueuedEpisode: Codable, Hashable, Identifiable {
    /// Jellyfin's id, as for playback. A file Churn repackages gets a new one.
    private(set) var id: String
    let seriesId: String?
    let show: String?
    let title: String
    let season: Int?
    let number: Int?
    let runtimeMinutes: Int?
    /// What Radarr knows a movie by.
    var tmdbId: Int? = nil

    /// The same title in Jellyfin now, if it's there under another id.
    func found(in show: ShowDetail) -> QueuedEpisode? {
        moved(to: show.episodes.first { $0.playable && $0.seasonNumber == season && $0.episodeNumber == number }?.jellyfinId)
    }
    func found(in library: [LibraryItem]) -> QueuedEpisode? {
        // An episode of a show nobody named.
        guard season == nil, number == nil else { return nil }
        let matches = library.filter { $0.type == .movie && (tmdbId == nil ? $0.name == title : $0.tmdbId == tmdbId) }
        return moved(to: matches.count == 1 ? matches[0].id : nil)
    }
    private func moved(to new: String?) -> QueuedEpisode? {
        guard let new, new != id else { return nil }
        var moved = self
        moved.id = new
        return moved
    }

    init(_ item: PlaybackItem, seriesId: String?, tmdbId: Int? = nil) {
        self.tmdbId = tmdbId
        id = item.id
        self.seriesId = seriesId ?? item.seriesId
        show = item.seriesName
        title = item.name
        season = item.seasonNumber
        number = item.episodeNumber
        runtimeMinutes = item.runtimeTicks.map { Int((Ticks.seconds($0) / 60).rounded(.up)) }
    }

    init?(_ episode: ShowEpisode, seriesId: String, show: String) {
        guard episode.playable, let id = episode.jellyfinId else { return nil }
        self.id = id
        self.seriesId = seriesId
        self.show = show
        title = episode.title
        season = episode.seasonNumber
        number = episode.episodeNumber
        runtimeMinutes = episode.runtimeMinutes
    }

    /// The most it can take up. One whose original is small takes less.
    var bytes: Int64 { OfflineStorage.mediaBytes(runtimeTicks: runtimeMinutes.map { Ticks.ticks(Double($0) * 60) }) }
}

/// What the ⋯ menu can do with a season on this device.
struct SeasonSaves: Equatable {
    /// In the library and not here yet, in order.
    private(set) var missing: [QueuedEpisode] = []
    /// Waiting or under way.
    private(set) var moving: [String] = []
    private(set) var saved: [String] = []

    var isEmpty: Bool { missing.isEmpty && moving.isEmpty && saved.isEmpty }
    var bytes: Int64 { missing.reduce(0) { $0 + $1.bytes } }

    @MainActor
    init(_ episodes: [ShowEpisode], seriesId: String?, getting: ShowGetting, model: PhoneModel) {
        guard let seriesId else { return }
        let show = getting.detail?.series.title ?? ""
        // One file can hold two episodes.
        var seen = Set<String>()
        for episode in episodes {
            guard let entry = QueuedEpisode(episode, seriesId: seriesId, show: show), seen.insert(entry.id).inserted else { continue }
            let title = model.offline.title(entry.id)
            // Being removed: neither here nor to be got until it's gone.
            if title?.removalRequested == true { continue }
            if case .downloading = title?.state { moving.append(entry.id) }
            else if title?.isReady == true { saved.append(entry.id) }
            else if model.isQueued(entry.id) { moving.append(entry.id) }
            // One just got for Churn is already on its way here too.
            else if !model.episodeSaves.contains(where: { $0.matches(episode, showID: getting.sonarrId) }) { missing.append(entry) }
        }
    }
}

/// A season that won't fit on this device.
struct SeasonTooBig: Equatable {
    let needed: Int64
    let free: Int64
}
