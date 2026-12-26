package com.malpern.churn.tv

import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes

/** A film or show in the library, as Churn's API describes it. */
data class LibraryItem(
    val id: String,
    val name: String,
    val isMovie: Boolean,
    val poster: String?,
    val backdrop: String?,
    val runtime: Duration = 100.minutes,
    val year: Int? = null,
    val overview: String? = null,
    /** As "PG-13". */
    val rating: String? = null,
)

/** Something partly watched, or the episode to go on to. */
data class WatchingItem(
    val id: String,
    val title: String,
    val episode: Episode? = null,
    val still: String?,
    val backdrop: String?,
    val position: Duration,
    val runtime: Duration,
    val seriesId: String? = null,
) {
    val isUpNext get() = position <= Duration.ZERO
    val progress: Float
        get() = if (runtime <= Duration.ZERO) 0f else (position / runtime).toFloat().coerceIn(0f, 1f)
}

data class Episode(val season: Int, val number: Int, val name: String)

/** What to play, and where to start. */
data class PlayRequest(
    val itemId: String,
    val title: String,
    /** The show it is an episode of. */
    val subtitle: String?,
    val stream: String,
    val start: Duration,
    val isHls: Boolean = false,
    val quality: Quality = Quality.MAX,
    val session: PlaySession? = null,
    val episode: Episode? = null,
    val runtime: Duration = Duration.ZERO,
    val segments: Segments = Segments(),
    val next: NextEpisode? = null,
    val subtitles: List<Track> = emptyList(),
    val sounds: List<Track> = emptyList(),
    /** Which of [sounds] is playing. */
    val sound: Int? = null,
) {
    /** The subtitles to start with: the language last chosen here, else only lines the sound leaves foreign. */
    fun subtitlesToStart(language: String?): Int? {
        if (language == Kept.OFF) return null
        val chosen = subtitles.firstOrNull { it.spoken == language && !it.forced }
        val spoken = sounds.firstOrNull { it.index == sound }?.language
        return (chosen ?: subtitles.firstOrNull { it.forced && it.language != null && it.language == spoken })?.index
    }
}

/** Subtitles, or a sound such as another language or a commentary. */
data class Track(
    val index: Int, val label: String, val language: String? = null, val forced: Boolean = false, val url: String? = null,
) {
    /** What to remember a choice by. Some have no language, only a name. */
    val spoken get() = language ?: label
}

/** MAX is the film as it is wherever possible; HIGH is converted to what any TV can show. */
enum class Quality(val word: String) { MAX("max"), HIGH("high") }

/** What Churn calls this playing of it. */
data class PlaySession(val id: String?, val source: String?, val method: String)

/** Where playback is, for Churn to remember. */
data class Report(val kind: Kind, val position: Duration, val paused: Boolean, val finished: Boolean = false) {
    enum class Kind(val word: String) { START("start"), PROGRESS("progress"), STOP("stop") }
}

data class SignedIn(val server: String, val person: String)

data class Home(val watching: List<WatchingItem> = emptyList(), val library: List<LibraryItem> = emptyList()) {
    val isEmpty get() = watching.isEmpty() && library.isEmpty()

    /** The large one at the top. */
    val hero get() = watching.firstOrNull()
    val inProgress get() = watching.filterNot { it.isUpNext }
    val upNext get() = watching.filter { it.isUpNext }
    val movies get() = library.filter { it.isMovie }
    val shows get() = library.filterNot { it.isMovie }
}

/** 198 seconds is "3:18" and 4000 is "1:06:40". */
fun clock(time: Duration): String = time.coerceAtLeast(Duration.ZERO).toComponents { hours, minutes, seconds, _ ->
    val two = { n: Int -> n.toString().padStart(2, '0') }
    if (hours > 0) "$hours:${two(minutes)}:${two(seconds)}" else "$minutes:${two(seconds)}"
}
