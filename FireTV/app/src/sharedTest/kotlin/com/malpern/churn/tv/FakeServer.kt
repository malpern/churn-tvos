package com.malpern.churn.tv

import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okio.Buffer

/** A Churn server with one film and one show, answering as the real one does, on a port of its own. */
class FakeServer(private val film: ByteArray = ByteArray(0)) : AutoCloseable {
    private val server = MockWebServer()
    val port get() = server.port
    val address get() = "http://127.0.0.1:$port"

    val requests = CopyOnWriteArrayList<Asked>()
    data class Asked(val method: String, val path: String, val authorization: String?, val body: String)

    @Volatile var features = listOf("device-pairing", "playback-client-android")
    @Volatile var approved = false
    @Volatile var denied = false
    /** Sign-in has stopped answering. */
    @Volatile var failing = false
    @Volatile var tokenWorks = true
    /** The film as it is can't be played, only converted. */
    @Volatile var broken: ByteArray? = null
    /** The film stops arriving after this much of it. */
    @Volatile var stallsAfter: Long? = null
    @Volatile var positionSeconds = 0L

    @Volatile var approvePath = "/#/pair?code=K7QX42"

    /** Where the episode S2, E2 was left. */
    @Volatile var episodeSeconds = 0L

    init {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) = answer(request)
        }
        server.start()
    }

    fun asked(method: String, path: String) = requests.filter { it.method == method && it.path.startsWith(path) }

    private fun answer(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty()
        val asked = Asked(request.method.orEmpty(), path, request.getHeader("Authorization"), request.body.readUtf8())
        requests += asked
        val api = path.removePrefix("/api/v1/").substringBefore('?')
        when {
            path == "/" -> return MockResponse().setBody("<html>")
            api == "meta" -> return json("""{"api":{"versions":[1],"current":1},"features":[${features.joinToString { "\"$it\"" }}]}""")
            api == "tv/pair/start" -> return json("""{"code":"K7QX42","pollToken":"poll","expiresAt":"2030-01-01T00:00:00Z",
                "approvePath":"$approvePath","signInPath":"/","pollIntervalSeconds":0.2}""")
            api == "tv/pair/K7QX42" -> return when {
                failing -> refusal(500, "Something broke")
                request.getHeader("x-churn-pair-token") != "poll" -> refusal(404, "No such code")
                approved -> json("""{"status":"approved","token":"$TOKEN","user":{"id":"u1","name":"Sam","isAdmin":false}}""")
                denied -> json("""{"status":"denied"}""").also { denied = false }
                else -> json("""{"status":"pending"}""")
            }
            asked.authorization != "Bearer $TOKEN" || !tokenWorks -> return refusal(401, "Sign in")
        }
        return when {
            api == "auth/logout" -> MockResponse().setResponseCode(204)
            api == "library" -> json("""{"state":"ok","items":[
                {"id":"f1","name":"Arrival","type":"Movie","year":2016,"runtimeMinutes":116,"officialRating":"PG-13",
                 "overview":"A linguist is asked to talk to visitors.","imageUrl":"/api/library/images/f1"},
                {"id":"s1","name":"The Bear","type":"Series","somethingNew":{"a":1}}]}""")
            api == "library/resume" -> json("""{"state":"ok","items":[
                {"id":"f1","kind":"movie","title":"Arrival","positionTicks":${positionSeconds * TICKS},"runtimeTicks":${6960 * TICKS},
                 "playedPercentage":2.0,"imageUrl":"/api/library/images/f1?type=Backdrop&tag=x"},
                {"id":"e2","kind":"episode","title":"The Bear","episodeTitle":"Pasta","seasonNumber":2,"episodeNumber":2,"seriesId":"s1",
                 "positionTicks":${episodeSeconds * TICKS},"runtimeTicks":null,"playedPercentage":0,"upNext":true}]}""")
            api == "library/movies/jellyfin/f1" -> json("""{"source":"jellyfin","state":"ok","movie":{},"commentary":[{"index":2,"name":"Director"}]}""")
            api == "library/shows/jellyfin/s1" -> json("""{"source":"jellyfin","state":"ok","series":{"title":"The Bear"},"defaultSeason":1,
                "seasons":[{"seasonNumber":1,"name":"Season 1","episodeCount":2,"availableCount":2,"downloadingCount":0},
                           {"seasonNumber":2,"name":"Season 2","episodeCount":4,"availableCount":3,"downloadingCount":0}],
                "episodes":[${listOf("1-1 System", "1-2 Hands", "2-1 Beef", "2-2 Pasta", "2-3 Sundae", "2-4 Honeydew").joinToString { episode(it) }}]}""")
            api == "search" -> when (request.requestUrl?.queryParameter("q")) {
                "arival" -> json("""{"query":"arival","results":[{"key":"m1","kind":"movie","title":"Arrival"}],"services":[],"didYouMean":"Arrival"}""")
                "villeneuve" -> json("""{"query":"villeneuve","results":[],"services":[],"peopleFirst":true,"people":[{"id":"tmdb-1","name":"Denis Villeneuve"}]}""")
                else -> json("""{"query":"x","results":[],"services":[],"completions":["Arrested Development"]}""")
            }
            api == "person/tmdb-1" -> json("""{"person":{"id":"tmdb-1","name":"Denis Villeneuve"},"library":[{"id":"f1","name":"Arrival","type":"Movie"}],
                "more":{"state":"ok","results":[]}}""")
            asked.method == "GET" && api.startsWith("playback/items/e") -> {
                val number = api.last().digitToInt()
                json("""{"state":"ok","item":{"id":"e$number","type":"Episode","name":"${if (number == 2) "Pasta" else "Sundae"}","seriesName":"The Bear",
                    "seasonNumber":2,"episodeNumber":$number,"streamUrl":"/api/film","playbackMethod":"direct","quality":"max",
                    "positionTicks":${if (number == 2) episodeSeconds * TICKS else 0},"runtimeTicks":${130 * TICKS},"playSessionId":"p$number","mediaSourceId":"m1",
                    "segments":{"intro":{"startSec":1,"endSec":60},"outro":{"startSec":100,"endSec":130}},
                    ${if (number == 2) """"nextEpisode":{"id":"e3","name":"Sundae","seasonNumber":2,"episodeNumber":3},""" else ""}
                    "audioTracks":[{"index":1,"label":"English 5.1","language":"eng","default":true},{"index":2,"label":"Commentary","language":"eng","default":false}],
                    "subtitles":[{"index":3,"label":"English","language":"eng","forced":false,"burnIn":false,"url":"/api/subtitles/3"},
                                 {"index":4,"label":"Español","language":"spa","forced":false,"burnIn":false,"url":"/api/subtitles/4"},
                                 {"index":5,"label":"Pictures","language":"fra","forced":false,"burnIn":true}]}}""")
            }
            api == "playback/items/nowhere" -> json("""{"state":"ok","item":{"id":"nowhere","type":"Movie","name":"Nowhere","streamUrl":"http://[",
                "playbackMethod":"direct","quality":"max"}}""")
            api == "playback/items/gone" -> refusal(404, "That film is no longer in the library.")
            asked.method == "GET" && api.startsWith("playback/items/") -> {
                val high = "quality=high" in path
                val stream = if (broken != null && !high) "broken" else "film"
                json("""{"state":"ok","item":{"id":"${api.substringAfterLast('/')}","type":"Movie","name":"Arrival","streamUrl":"/api/$stream",
                    "playbackMethod":"direct","quality":"${if (high) "high" else "max"}","positionTicks":${positionSeconds * TICKS},
                    "runtimeTicks":${6960 * TICKS},"playSessionId":"p1","mediaSourceId":"m1","subtitles":[]}}""")
            }
            asked.method == "POST" && api.startsWith("playback/items/") -> MockResponse().setResponseCode(204)
            path == "/api/film" -> MockResponse().setHeader("Content-Type", "video/mp4").setBody(Buffer().write(film)).apply { stallsAfter?.let { throttleBody(it, 1, TimeUnit.MINUTES) } }
            path.startsWith("/api/subtitles/") -> MockResponse().setHeader("Content-Type", "text/vtt")
                .setBody("WEBVTT\n\n00:00.000 --> 02:00.000\nWords in track ${path.last()}\n")
            path == "/api/broken" -> MockResponse().setBody(Buffer().write(broken ?: ByteArray(0)))
            else -> refusal(404, "Not here")
        }
    }

    /** "2-3 Sundae"; the last one isn't in the library, and the first season has been watched. */
    private fun episode(line: String): String {
        val (season, number) = line.substringBefore(' ').split('-')
        val here = if (number == "4") """"availability":"upcoming"""" else """"availability":"jellyfin","jellyfinId":"${if (season == "1") "d" else "e"}$number""""
        return """{"key":"$season-$number","seasonNumber":$season,"episodeNumber":$number,"title":"${line.substringAfter(' ')}","runtimeMinutes":30.4,
            "played":${season == "1"},$here}"""
    }

    private fun json(body: String) = MockResponse().setHeader("Content-Type", "application/json").setBody(body)
    private fun refusal(status: Int, said: String) = json("""{"error":{"code":"x","message":"$said"}}""").setResponseCode(status)

    /** One that is stalling is slow to stop, and says so. */
    override fun close() {
        try { server.shutdown() } catch (problem: IOException) { if (stallsAfter == null) throw problem }
    }

    companion object {
        const val TOKEN = "tv-token"
        const val TICKS = 10_000_000L
    }
}
