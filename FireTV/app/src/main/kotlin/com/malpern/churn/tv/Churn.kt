package com.malpern.churn.tv

import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import okhttp3.OkHttpClient

/** What the app asks Churn. Everything may throw a [ChurnProblem]. */
interface Churn {
    /** Fetches films, as Churn must know who is asking. */
    val films: OkHttpClient
    val signedIn: SignedIn?

    suspend fun home(): Home

    /** What to play for a library or Continue Watching item. */
    suspend fun open(itemId: String, quality: Quality = Quality.MAX, sound: Int? = null): PlayRequest

    /** Commentaries recorded for a film. */
    suspend fun commentaries(filmId: String): List<Track>

    suspend fun show(showId: String): ShowDetail

    suspend fun search(query: String): SearchAnswer

    suspend fun report(request: PlayRequest, report: Report)

    suspend fun signOut()
}

/**
 * A made-up Churn in memory, with the Apple apps' demo titles. Their pictures come from TMDB and
 * TheTVDB unless [pictures] is off, as in tests, which never use the network.
 */
class DemoChurn(private val stream: String = STREAM, private val pictures: Boolean = true) : Churn {
    private val positions = linkedMapOf("j1" to 150.seconds, "e202" to Duration.ZERO)

    override val films by lazy { OkHttpClient() }
    override val signedIn = null

    override suspend fun home(): Home {
        val watching = positions.mapNotNull { (id, position) ->
            if (id == BEAR.id) {
                WatchingItem(id, "The Bear", BEAR.episode, picture(BEAR.still), picture(SHOW_BACKDROP), position, RUNTIME, "j3")
            } else {
                val film = LIBRARY.find { it.id == id } ?: return@mapNotNull null
                WatchingItem(id, film.name, null, picture(film.backdrop), picture(film.backdrop), position, RUNTIME)
            }
        }
        return Home(watching, LIBRARY.map { it.copy(poster = picture(it.poster), backdrop = picture(it.backdrop)) })
    }

    override suspend fun open(itemId: String, quality: Quality, sound: Int?): PlayRequest {
        if (itemId == BEAR.id) {
            return PlayRequest(BEAR.id, BEAR.episode.name, "The Bear", stream, positions[BEAR.id] ?: Duration.ZERO, stream.endsWith(".m3u8"), quality)
        }
        val film = LIBRARY.find { it.id == itemId } ?: throw ChurnProblem.Refused(404, null)
        return PlayRequest(itemId, film.name, null, stream, positions[itemId] ?: Duration.ZERO, stream.endsWith(".m3u8"), quality)
    }

    override suspend fun commentaries(filmId: String) = if (filmId == "j1") listOf(Track(2, "Commentary")) else emptyList()

    override suspend fun show(showId: String): ShowDetail {
        val seasons = listOf(1 to listOf("System", "Hands", "Brigade"), 2 to listOf("Beef", "Pasta", "Sundae"))
        val episodes = seasons.flatMap { (season, names) ->
            names.mapIndexed { index, name ->
                val here = season == 2 && index == 1
                ShowEpisode("$season-${index + 1}", BEAR.id.takeIf { here }, season, index + 1, name, null, 30,
                    picture(BEAR.still).takeIf { here }, season == 1, 0f)
            }
        }
        return ShowDetail(2, seasons.map { (season, names) -> Season(season, "Season $season", names.size) }, episodes)
    }

    override suspend fun search(query: String) = SearchAnswer(query)

    override suspend fun signOut() = Unit

    override suspend fun report(request: PlayRequest, report: Report) {
        if (report.kind != Report.Kind.STOP) return
        val itemId = request.itemId
        // The latest watched goes first, as on the server.
        val before = positions.toMap() - itemId
        positions.clear()
        if (report.position > 5.seconds && !report.finished) positions[itemId] = report.position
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
            LibraryItem(id, name, true, "$TMDB/w342/$poster.jpg", "$TMDB/w1280/$backdrop.jpg", year = 2016, overview = "A film to look at the app with.")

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
