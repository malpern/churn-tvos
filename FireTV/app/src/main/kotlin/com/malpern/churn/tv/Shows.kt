package com.malpern.churn.tv

/** A show's seasons and episodes. */
data class ShowDetail(val defaultSeason: Int?, val seasons: List<Season>, val episodes: List<ShowEpisode>) {
    /** Those with something to watch, or all of them when there is nothing. */
    val shownSeasons = seasons.filter { it.available > 0 }.ifEmpty { seasons }

    /** The season to open on: [preferred] if it is there, else Churn's pick, else the last. */
    fun startingSeason(preferred: Int?): Int? {
        val shown = shownSeasons.map { it.number }
        return preferred?.takeIf { it in shown } ?: defaultSeason?.takeIf { it in shown } ?: shown.lastOrNull { it > 0 } ?: shown.lastOrNull()
    }

    fun episodesIn(season: Int?) = episodes.filter { it.season == season }.sortedBy { it.number }

    /** What Play starts when nothing is in progress. */
    val first get() = episodes.sortedWith(compareBy({ it.season }, { it.number })).firstOrNull { it.playable && it.season > 0 }
}

data class Season(val number: Int, val name: String, val available: Int)

data class ShowEpisode(
    val key: String,
    /** What to play; null when it isn't in the library. */
    val itemId: String?,
    val season: Int,
    val number: Int,
    val title: String,
    val overview: String?,
    val minutes: Int?,
    val still: String?,
    val played: Boolean,
    /** How much of it has been watched, from 0 to 1. */
    val progress: Float,
) {
    val playable get() = itemId != null
}

/**
 * Where a season's row starts: the episode in progress or up next, then the first one not yet watched
 * after the last watched (so a gap left long ago doesn't win), then the first not watched, then the
 * first that can play, then simply the first.
 */
fun List<ShowEpisode>.startingAt(resumeId: String?): ShowEpisode? {
    if (resumeId != null) firstOrNull { it.itemId == resumeId }?.let { return it }
    return drop(indexOfLast { it.played } + 1).firstOrNull { it.playable && !it.played }
        ?: firstOrNull { it.playable && !it.played } ?: firstOrNull { it.playable } ?: firstOrNull()
}
