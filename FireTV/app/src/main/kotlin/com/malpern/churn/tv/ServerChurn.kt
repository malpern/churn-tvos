package com.malpern.churn.tv

import kotlin.time.Duration
import kotlin.time.Duration.Companion.microseconds
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.Serializable
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient

/** A real Churn server, through its API. */
class ServerChurn(private val http: ChurnHttp, private val account: Account) : Churn {
    private val base = account.server.toHttpUrl()
    private var client: String? = null

    override val films: OkHttpClient get() = http.client
    override val signedIn get() = SignedIn(base.host, account.person)

    override suspend fun home(): Home = coroutineScope {
        val resume = async { http.get<Resume>(base.api("library/resume")) }
        val library = http.get<Library>(base.api("library"))
        if (library.state != "ok") throw ChurnProblem.Refused(503, library.detail)
        Home(
            resume.await().items.map { item ->
                WatchingItem(
                    item.id, item.title,
                    if (item.kind == "episode") Episode(item.seasonNumber ?: 0, item.episodeNumber ?: 0, item.episodeTitle.orEmpty()) else null,
                    still = item.imageUrl?.let(::still),
                    backdrop = image(item.seriesId ?: item.id, "Backdrop", 1280),
                    position = ticks(item.positionTicks), runtime = ticks(item.runtimeTicks ?: 0), seriesId = item.seriesId,
                )
            },
            library.items.map(::title),
        )
    }

    private fun title(item: Title) = LibraryItem(
        item.id, item.name, item.type == "Movie", image(item.id, "Primary", 300), image(item.id, "Backdrop", 1280),
        item.runtimeMinutes?.minutes ?: Duration.ZERO, item.year, item.overview, item.officialRating,
    )

    override suspend fun commentaries(filmId: String) =
        http.get<Film>(base.api("library/movies/jellyfin/$filmId")).commentary.map { Track(it.index, it.name) }

    override suspend fun show(showId: String): ShowDetail {
        val show = http.get<Show>(base.api("library/shows/jellyfin/$showId"))
        return ShowDetail(
            show.defaultSeason, show.seasons.map { Season(it.seasonNumber, it.name, it.availableCount) },
            show.episodes.map {
                ShowEpisode(
                    it.key, it.jellyfinId.takeIf { _ -> it.availability == "jellyfin" }, it.seasonNumber, it.episodeNumber, it.title, it.overview,
                    it.runtimeMinutes?.toInt(), it.imageUrl?.let(::still), it.played, (it.progressPercent / 100).toFloat().coerceIn(0f, 1f),
                )
            },
        )
    }

    override suspend fun search(query: String): SearchAnswer {
        val found = http.get<Found>(base.api("search", "q" to query))
        val person = found.people.firstOrNull()?.takeIf { found.peopleFirst }
        // Without their films there is still the rest of the answer.
        val films = person?.let {
            try {
                http.get<PersonAnswer>(base.api("person/${it.id}")).library.map(::title)
            } catch (problem: ChurnProblem) {
                if (problem is ChurnProblem.SignedOut) throw problem else emptyList()
            }
        }
        return SearchAnswer(query, found.results.isNotEmpty() || found.people.isNotEmpty(), found.didYouMean, found.completions,
            person?.let { SearchAnswer.Person(it.name, films.orEmpty()) })
    }

    override suspend fun open(itemId: String, quality: Quality, sound: Int?): PlayRequest {
        val asked = listOfNotNull("quality" to quality.word, "client" to client(), sound?.let { "audio" to "$it" })
        val answer = http.get<PlaybackAnswer>(base.api("playback/items/$itemId", *asked.toTypedArray()))
        val item = answer.item ?: throw ChurnProblem.Refused(404, answer.detail)
        return PlayRequest(
            item.id, item.name, item.seriesName, base.resolve(item.streamUrl)?.toString() ?: throw ChurnProblem.Unreadable(), start(item),
            isHls = item.playbackMethod == "hls", quality = quality,
            session = PlaySession(item.playSessionId, item.mediaSourceId, item.playbackMethod),
            episode = item.seasonNumber?.let { Episode(it, item.episodeNumber ?: 0, item.name) },
            runtime = ticks(item.runtimeTicks ?: 0),
            segments = item.segments?.let { Segments(it.intro?.segment, it.recap?.segment, it.outro?.segment) } ?: Segments(),
            next = item.nextEpisode?.let { NextEpisode(it.id, Episode(it.seasonNumber, it.episodeNumber, it.name)) },
            subtitles = item.subtitles.mapNotNull { track ->
                track.url?.let(base::resolve)?.let { Track(track.index, track.label, track.language, track.forced, it.toString()) }
            },
            sounds = item.audioTracks.map { Track(it.index, it.label, it.language) },
            sound = sound ?: (item.audioTracks.firstOrNull { it.default } ?: item.audioTracks.firstOrNull())?.index,
        )
    }

    /** What this app can play; a Churn that hasn't heard of Android gets the Apple TV's list, the nearest. */
    private suspend fun client(): String = client ?: run {
        val known = http.get<Meta>(base.api("meta")).features
        listOf("android", "tvos").firstOrNull { "playback-client-$it" in known } ?: "web"
    }.also { client = it }

    override suspend fun report(request: PlayRequest, report: Report) {
        val session = request.session
        http.post(
            base.api("playback/items/${request.itemId}/${report.kind.word}"),
            ReportBody(report.position.inWholeMicroseconds * 10, session?.id, session?.source, report.paused, session?.method ?: "direct"),
        )
    }

    override suspend fun signOut() {
        http.post(base.api("auth/logout"), emptyMap<String, String>())
    }

    private fun still(url: String) =
        base.resolve(url)?.newBuilder()?.setQueryParameter("maxWidth", "400")?.build()?.toString()

    private fun image(id: String, type: String, width: Int) =
        base.api("library/images/$id", "type" to type, "maxWidth" to "$width").toString()

    /** As on the Apple apps: a few seconds in isn't worth coming back to, and the last stretch is credits. */
    private fun start(item: PlaybackAnswer.Item): Duration {
        val saved = ticks(item.positionTicks ?: 0)
        val runtime = ticks(item.runtimeTicks ?: 0)
        return if (saved < 30.seconds || (runtime > Duration.ZERO && saved >= runtime * 0.95)) Duration.ZERO else saved
    }

    private fun ticks(ticks: Long) = (ticks / 10).microseconds

    @Serializable private data class Library(val state: String, val detail: String? = null, val items: List<Title> = emptyList())

    @Serializable private data class Title(
        val id: String, val name: String, val type: String, val runtimeMinutes: Int? = null, val year: Int? = null,
        val overview: String? = null, val officialRating: String? = null,
    )

    @Serializable private data class Film(val commentary: List<Commentary> = emptyList()) {
        @Serializable data class Commentary(val index: Int, val name: String)
    }

    @Serializable private data class Show(
        val defaultSeason: Int? = null, val seasons: List<OfShow> = emptyList(), val episodes: List<OfSeason> = emptyList(),
    ) {
        @Serializable data class OfShow(val seasonNumber: Int, val name: String, val availableCount: Int = 0)
        @Serializable data class OfSeason(
            val key: String, val seasonNumber: Int, val episodeNumber: Int, val title: String, val overview: String? = null,
            val runtimeMinutes: Double? = null, val availability: String = "", val jellyfinId: String? = null, val imageUrl: String? = null,
            val played: Boolean = false, val progressPercent: Double = 0.0,
        )
    }

    @Serializable private data class Found(
        val results: List<Result> = emptyList(), val people: List<Person> = emptyList(), val peopleFirst: Boolean = false,
        val didYouMean: String? = null, val completions: List<String> = emptyList(),
    ) {
        @Serializable data class Result(val key: String)
        @Serializable data class Person(val id: String, val name: String)
    }

    @Serializable private data class PersonAnswer(val library: List<Title> = emptyList())

    @Serializable private data class Resume(val items: List<Item> = emptyList()) {
        @Serializable data class Item(
            val id: String, val kind: String, val title: String, val episodeTitle: String? = null, val seasonNumber: Int? = null,
            val episodeNumber: Int? = null, val seriesId: String? = null, val positionTicks: Long = 0, val runtimeTicks: Long? = null,
            val imageUrl: String? = null,
        )
    }

    @Serializable private data class PlaybackAnswer(val state: String, val detail: String? = null, val item: Item? = null) {
        @Serializable data class Item(
            val id: String, val name: String, val seriesName: String? = null, val streamUrl: String, val playbackMethod: String = "direct",
            val positionTicks: Long? = null, val runtimeTicks: Long? = null, val playSessionId: String? = null, val mediaSourceId: String? = null,
            val seasonNumber: Int? = null, val episodeNumber: Int? = null, val segments: Parts? = null, val nextEpisode: Next? = null,
            val subtitles: List<Text> = emptyList(), val audioTracks: List<Sound> = emptyList(),
        )
        @Serializable data class Parts(val intro: Part? = null, val recap: Part? = null, val outro: Part? = null)
        @Serializable data class Part(val startSec: Double, val endSec: Double) {
            val segment get() = Segment(startSec.seconds, endSec.seconds)
        }
        @Serializable data class Next(val id: String, val name: String, val seasonNumber: Int, val episodeNumber: Int)
        @Serializable data class Text(
            val index: Int, val label: String = "", val language: String? = null, val forced: Boolean = false, val url: String? = null,
        )
        @Serializable data class Sound(val index: Int, val label: String = "", val language: String? = null, val default: Boolean = false)
    }

    @Serializable private data class ReportBody(
        val positionTicks: Long, val playSessionId: String?, val mediaSourceId: String?, val isPaused: Boolean, val playbackMethod: String,
    )
}
