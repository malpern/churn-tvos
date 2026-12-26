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
                    still = item.imageUrl?.let { base.resolve(it) }?.newBuilder()?.setQueryParameter("maxWidth", "400")?.build()?.toString(),
                    backdrop = image(item.seriesId ?: item.id, "Backdrop", 1280),
                    position = ticks(item.positionTicks), runtime = ticks(item.runtimeTicks ?: 0),
                )
            },
            library.items.map {
                LibraryItem(it.id, it.name, it.type == "Movie", image(it.id, "Primary", 300), image(it.id, "Backdrop", 1280),
                    it.runtimeMinutes?.minutes ?: Duration.ZERO)
            },
        )
    }

    override suspend fun open(itemId: String, quality: Quality): PlayRequest {
        val answer = http.get<PlaybackAnswer>(base.api("playback/items/$itemId", "quality" to quality.word, "client" to client()))
        val item = answer.item ?: throw ChurnProblem.Refused(404, answer.detail)
        return PlayRequest(
            item.id, item.name, item.seriesName, base.resolve(item.streamUrl).toString(), start(item),
            isHls = item.playbackMethod == "hls", quality = quality,
            session = PlaySession(item.playSessionId, item.mediaSourceId, item.playbackMethod),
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

    private fun image(id: String, type: String, width: Int) =
        base.api("library/images/$id", "type" to type, "maxWidth" to "$width").toString()

    /** As on the Apple apps: a few seconds in isn't worth coming back to, and the last stretch is credits. */
    private fun start(item: PlaybackAnswer.Item): Duration {
        val saved = ticks(item.positionTicks ?: 0)
        val runtime = ticks(item.runtimeTicks ?: 0)
        return if (saved < 30.seconds || (runtime > Duration.ZERO && saved >= runtime * 0.95)) Duration.ZERO else saved
    }

    private fun ticks(ticks: Long) = (ticks / 10).microseconds

    @Serializable private data class Library(val state: String, val detail: String? = null, val items: List<Item> = emptyList()) {
        @Serializable data class Item(val id: String, val name: String, val type: String, val runtimeMinutes: Int? = null)
    }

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
        )
    }

    @Serializable private data class ReportBody(
        val positionTicks: Long, val playSessionId: String?, val mediaSourceId: String?, val isPaused: Boolean, val playbackMethod: String,
    )
}
