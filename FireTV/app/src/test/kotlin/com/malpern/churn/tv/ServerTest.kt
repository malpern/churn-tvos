package com.malpern.churn.tv

import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class ServerTest {
    private val server = FakeServer()
    private val http = ChurnHttp()
    private val churn by lazy {
        val account = Account(server.address, FakeServer.TOKEN, "Sam")
        http.account = account
        ServerChurn(http, account)
    }

    @After fun close() = server.close()

    private fun discovery(name: String = "http://127.0.0.1:1", near: List<String> = emptyList()) =
        Discovery(http, name, server.port) { near }

    @Test fun whatSomeoneTypes() {
        fun typed(text: String) = Discovery.typed(text).map { it.toString() }
        assertEquals(listOf("https://10.0.0.5/", "http://10.0.0.5/", "http://10.0.0.5:4000/"), typed(" 10.0.0.5 "))
        assertEquals(listOf("https://10.0.0.5:4100/", "http://10.0.0.5:4100/"), typed("10.0.0.5:4100"))
        assertEquals(listOf("https://films.example/"), typed("https://films.example/#/home"))
        assertEquals(emptyList<String>(), typed("  "))
    }

    @Test fun findsChurnBehindARedirectOrInTheHome() = runBlocking {
        val found = Found.Server("${server.address}/".toHttpUrl())
        MockWebServer().use { name ->
            name.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "${server.address}/"))
            assertEquals(found, discovery(name.url("/").toString()).look())
        }
        assertEquals(found, discovery(near = listOf("127.0.0.1")).look())
        assertEquals(Found.Nothing, discovery().look())
        server.features = emptyList()
        assertEquals(Found.TooOld, discovery().check(server.address))
        assertEquals(Found.TooOld, discovery(near = listOf("127.0.0.1")).look())
    }

    @Test fun anotherWebsiteIsNotChurn() = runBlocking {
        MockWebServer().use { other ->
            repeat(2) { other.enqueue(MockResponse().setBody("<html>hello</html>")) }
            assertEquals(Found.Nothing, discovery().check(other.url("/").toString()))
        }
    }

    @Test fun onlyItsOwnServerGetsTheToken() = runBlocking {
        churn.home()
        assertEquals("Bearer ${FakeServer.TOKEN}", server.asked("GET", "/api/v1/library").first().authorization)
        MockWebServer().use { other ->
            other.enqueue(MockResponse())
            http.client.newCall(Request.Builder().url(other.url("/poster.jpg")).build()).answer { }
            assertNull(other.takeRequest().getHeader("Authorization"))
        }
    }

    @Test fun homeHasWhatIsBeingWatchedAndTheLibrary() = runBlocking {
        server.positionSeconds = 150
        val home = churn.home()
        assertEquals(150.seconds, home.hero?.position)
        assertEquals(listOf(Episode(2, 2, "Pasta")), home.upNext.map { it.episode })
        assertTrue(home.upNext.single().backdrop!!.contains("/library/images/s1?type=Backdrop"))
        assertEquals(listOf("Arrival"), home.movies.map { it.name })
        assertEquals(listOf("The Bear"), home.shows.map { it.name })
        assertEquals("${server.address}/api/library/images/f1?type=Backdrop&tag=x&maxWidth=400", home.hero?.still)
    }

    @Test fun aFilmStartsWhereItStopped() = runBlocking {
        fun startsAt(saved: Long): Duration {
            server.positionSeconds = saved
            return runBlocking { churn.open("f1").start }
        }
        assertEquals(150.seconds, startsAt(150))
        assertEquals("a few seconds in", Duration.ZERO, startsAt(20))
        assertEquals("in the credits", Duration.ZERO, startsAt(6900))
        assertEquals("${server.address}/api/film", churn.open("f1").stream)
        assertTrue(server.requests.last().path.endsWith("quality=max&client=android"))
    }

    @Test fun anOlderChurnGetsTheNearestList() = runBlocking {
        server.features = listOf("playback-client-tvos")
        churn.open("f1")
        assertTrue(server.requests.last().path.endsWith("client=tvos"))
    }

    @Test fun churnHearsWherePlaybackIs() = runBlocking {
        churn.report(churn.open("f1"), Report(Report.Kind.PROGRESS, 90.seconds, paused = true))
        val told = server.asked("POST", "/api/v1/playback/items/f1/progress").single()
        assertEquals("""{"positionTicks":900000000,"playSessionId":"p1","mediaSourceId":"m1","isPaused":true,"playbackMethod":"direct"}""", told.body)
    }

    @Test fun aShowHasItsSeasonsAndEpisodes() = runBlocking {
        val show = churn.show("s1")
        assertEquals(listOf("Season 1", "Season 2"), show.shownSeasons.map { it.name })
        assertEquals(listOf("e1", "e2", "e3", null), show.episodesIn(2).map { it.itemId })
        assertEquals("d1", show.first?.itemId)
        assertTrue(show.episodesIn(1).all { it.played && it.minutes == 30 })
    }

    @Test fun anEpisodeComesWithItsPartsAndTracks() = runBlocking {
        val request = churn.open("e2")
        assertEquals(Episode(2, 2, "Pasta"), request.episode)
        assertEquals(Segment(1.seconds, 60.seconds), request.segments.intro)
        assertEquals("e3", request.next?.id)
        // Subtitles that are pictures can't be drawn over the film here.
        assertEquals(listOf(3, 4), request.subtitles.map { it.index })
        assertEquals("${server.address}/api/subtitles/3", request.subtitles.first().url)
        assertEquals(1, request.sound)
        assertEquals(2, churn.open("e2", sound = 2).sound)
        assertTrue(server.requests.last().path.endsWith("&audio=2"))
    }

    @Test fun subtitlesStartAsLastChosen() = runBlocking {
        val request = churn.open("e2")
        assertNull(request.subtitlesToStart(null))
        assertEquals(4, request.subtitlesToStart("spa"))
        assertNull(request.subtitlesToStart(Kept.OFF))
        // Only the lines the sound leaves in another language.
        val foreign = request.copy(subtitles = request.subtitles + Track(9, "Forced", "eng", forced = true))
        assertEquals(9, foreign.subtitlesToStart(null))
        // One without a language is remembered by its name.
        val unnamed = Track(10, "Signs and songs")
        assertEquals(10, request.copy(subtitles = request.subtitles + unnamed).subtitlesToStart(unnamed.spoken))
        assertEquals(3, foreign.subtitlesToStart("eng"))
    }

    @Test fun searchFindsAPersonsFilms() = runBlocking {
        val answer = churn.search("villeneuve")
        assertEquals("Denis Villeneuve", answer.person?.name)
        assertEquals(listOf("Arrival"), answer.person?.films?.map { it.name })
        assertEquals("Arrival", churn.search("arival").didYouMean)
        assertEquals(listOf(Track(2, "Director")), churn.commentaries("f1"))
    }

    @Test fun aFilmWithAnAddressThatMakesNoSenseSaysSo() = runBlocking {
        try {
            churn.open("nowhere")
            fail()
        } catch (_: ChurnProblem.Unreadable) {
        }
    }

    @Test fun whyItDidNotWork() = runBlocking {
        try {
            churn.open("gone")
            fail()
        } catch (problem: ChurnProblem.Refused) {
            assertEquals("That film is no longer in the library.", problem.said)
        }
        server.tokenWorks = false
        try {
            churn.home()
            fail()
        } catch (_: ChurnProblem.SignedOut) {
        }
    }
}
