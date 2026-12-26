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
                "approvePath":"/#/pair?code=K7QX42","signInPath":"/","pollIntervalSeconds":0.2}""")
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
                {"id":"f1","name":"Arrival","type":"Movie","year":2016,"runtimeMinutes":116,"imageUrl":"/api/library/images/f1"},
                {"id":"s1","name":"The Bear","type":"Series","somethingNew":{"a":1}}]}""")
            api == "library/resume" -> json("""{"state":"ok","items":[
                {"id":"f1","kind":"movie","title":"Arrival","positionTicks":${positionSeconds * TICKS},"runtimeTicks":${6960 * TICKS},
                 "playedPercentage":2.0,"imageUrl":"/api/library/images/f1?type=Backdrop&tag=x"},
                {"id":"e2","kind":"episode","title":"The Bear","episodeTitle":"Pasta","seasonNumber":2,"episodeNumber":2,"seriesId":"s1",
                 "positionTicks":0,"runtimeTicks":null,"playedPercentage":0,"upNext":true}]}""")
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
            path == "/api/broken" -> MockResponse().setBody(Buffer().write(broken ?: ByteArray(0)))
            else -> refusal(404, "Not here")
        }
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
