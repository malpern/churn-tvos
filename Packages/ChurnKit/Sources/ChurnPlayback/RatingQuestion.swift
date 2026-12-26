import ChurnAPI

/// What to ask "What did you think?" about once playback stops, if anything:
/// a movie that was mostly watched, or the show when a season was finished.
/// Someone who stopped early is asked nothing; it says nothing about the title.
public enum RatingQuestion: Hashable, Sendable {
    /// Jellyfin's id of the movie, or of the show the season is from.
    case movie(String)
    case show(String)

    /// Without marked credits, how much of it counts as having watched it.
    public static let mostOfIt = 0.9

    public var itemId: String {
        switch self {
        case let .movie(id), let .show(id): id
        }
    }

    /// - Parameter position: where playback stopped, in seconds.
    public static func after(_ item: PlaybackItem, position: Double) -> RatingQuestion? {
        guard watched(to: position, runtimeTicks: item.runtimeTicks, segments: item.segments) else { return nil }
        if item.type == "Movie" { return .movie(item.id) }
        // Specials aren't a season anyone finishes.
        guard item.type == "Episode", let show = item.seriesId, let season = item.seasonNumber, season > 0,
              item.nextEpisode?.seasonNumber != season, item.seasonContinues != true else { return nil }
        return .show(show)
    }

    /// A saved copy: movies only, since the next episode may just not be saved.
    public static func after(_ saved: OfflineTitle, position: Double) -> RatingQuestion? {
        guard saved.seasonNumber == nil, saved.seriesName == nil, saved.seriesId == nil,
              watched(to: position, runtimeTicks: saved.runtimeTicks, segments: saved.segments) else { return nil }
        return .movie(saved.id)
    }

    private static func watched(to position: Double, runtimeTicks: Int?, segments: Segments?) -> Bool {
        guard let runtimeTicks, runtimeTicks > 0 else { return false }
        let runtime = Ticks.seconds(runtimeTicks)
        // Credits marked in the first half are a mistake, as for the next-episode offer.
        if let outro = segments?.outro, outro.startSec >= runtime / 2, position >= outro.startSec { return true }
        return position >= runtime * mostOfIt
    }
}
