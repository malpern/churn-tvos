package com.malpern.churn.tv

import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds

/** What the app asks Churn. Only the demo answers so far; the server's API comes next. */
interface Churn {
    suspend fun home(): Home

    /** What to play for a library or Continue Watching item. */
    suspend fun open(itemId: String): PlayRequest?

    /** Where playback stopped. */
    suspend fun stopped(itemId: String, position: Duration)
}

/**
 * A made-up Churn in memory, with the Apple apps' demo titles. Their pictures come from TMDB and
 * TheTVDB unless [pictures] is off, as in tests, which never use the network.
 */
class DemoChurn(private val stream: String = STREAM, private val pictures: Boolean = true) : Churn {
    private val positions = linkedMapOf("j1" to 150.seconds, "e202" to Duration.ZERO)

    override suspend fun home(): Home {
        val watching = positions.mapNotNull { (id, position) ->
            if (id == BEAR.id) {
                WatchingItem(id, "The Bear", BEAR.episode, picture(BEAR.still), picture(SHOW_BACKDROP), position, RUNTIME)
            } else {
                val film = LIBRARY.find { it.id == id } ?: return@mapNotNull null
                WatchingItem(id, film.name, null, picture(film.backdrop), picture(film.backdrop), position, RUNTIME)
            }
        }
        return Home(watching, LIBRARY.map { it.copy(poster = picture(it.poster), backdrop = picture(it.backdrop)) })
    }

    override suspend fun open(itemId: String): PlayRequest? {
        if (itemId == BEAR.id || itemId == "j3") {
            return PlayRequest(BEAR.id, BEAR.episode.name, "The Bear", stream, positions[BEAR.id] ?: Duration.ZERO)
        }
        val film = LIBRARY.find { it.id == itemId } ?: return null
        return PlayRequest(itemId, film.name, null, stream, positions[itemId] ?: Duration.ZERO)
    }

    override suspend fun stopped(itemId: String, position: Duration) {
        // The latest watched goes first, as on the server.
        val before = positions.toMap() - itemId
        positions.clear()
        if (position > 5.seconds) positions[itemId] = position
        positions.putAll(before)
        if (BEAR.id !in positions) positions[BEAR.id] = Duration.ZERO
    }

    private fun picture(url: String?) = url.takeIf { pictures }

    private class DemoEpisode(val id: String, val episode: Episode, val still: String)

    companion object {
        /** Apple's public test film, ten minutes long. */
        const val STREAM = "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8"
        private val RUNTIME = 10.minutes
        private const val TMDB = "https://image.tmdb.org/t/p"
        private const val TVDB = "https://artworks.thetvdb.com/banners/v4"
        private const val SHOW_BACKDROP = "$TVDB/series/403294/backgrounds/646fadd1ec73d.jpg"
        private val BEAR = DemoEpisode("e202", Episode(2, 2, "Pasta"), "$TVDB/episode/9762471/screencap/6493a8577a596.jpg")

        private fun film(id: String, name: String, poster: String, backdrop: String) =
            LibraryItem(id, name, true, "$TMDB/w342/$poster.jpg", "$TMDB/w1280/$backdrop.jpg")

        private val LIBRARY = listOf(
            film("j1", "Arrival", "pEzNVQfdzYDzVK0XqxERIw2x2se", "8MUZz7oPXQftFTslZpRP3CVMOoq"),
            film("j2", "Paddington 2", "1OJ9vkD5xPt3skC6KguyXAgagRZ", "iJgNOTSBNrC90U2xyYq9ln0b35o"),
            film("m1", "Dune: Part Two", "6izwz7rsy95ARzTR3poZ8H6c5pp", "eZ239CUp1d6OryZEBPnO2n87gMG"),
            film("m2", "Past Lives", "k3waqVXSnvCZWfJYNtdamTgTtTA", "7HR38hMBl23lf38MAN63y4pKsHz"),
            film("m3", "The Grand Budapest Hotel", "eWdyYQreja6JGCzqHWXpWHDrrPo", "xHDynIimfsgj0ZOs0j5ma8v1vmM"),
            film("m4", "Spirited Away", "jUo8cNmU400WtZiJss45HNXlQ2e", "mSDsSDwaP3E7dEfUPWy4J0djt4O"),
            film("m5", "Perfect Days", "tvUHVSTJV9ITON3oyHaWp7oaAc8", "7WBIaphEm09Z8WFBo85kWGxYYkk"),
            film("m6", "Dune", "v1tRXZ4JtD2Iv6fjkPvT4GiwslV", "xS0g3s4blsiPmtpjjb7chFjI1ip"),
            LibraryItem("j3", "The Bear", false, "$TVDB/series/403294/posters/69fdd1b91925f.jpg", SHOW_BACKDROP),
        )
    }
}
