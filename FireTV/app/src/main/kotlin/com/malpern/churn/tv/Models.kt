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
) {
    val isUpNext get() = position <= Duration.ZERO
    val progress: Float
        get() = if (runtime <= Duration.ZERO) 0f else (position / runtime).toFloat().coerceIn(0f, 1f)
}

data class Episode(val season: Int, val number: Int, val name: String)

/** What to play, and where to start. */
data class PlayRequest(val itemId: String, val title: String, val subtitle: String?, val stream: String, val start: Duration)

data class Home(val watching: List<WatchingItem> = emptyList(), val library: List<LibraryItem> = emptyList()) {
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
