package com.malpern.churn.tv

import android.view.KeyEvent
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.MainScope
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Film and show pages, Search, and what is offered during an episode, with real presses of the remote. */
class CoreTest : ScreenTest() {
    private val server = FakeServer(InstrumentationRegistry.getInstrumentation().targetContext.assets.open("film.mp4").use { it.readBytes() })
    private val kept = KeptInMemory()

    init {
        // The film is in progress, so Home has all its rows.
        server.positionSeconds = 60
    }

    @After fun close() = server.close()

    private fun open() {
        val account = Account(server.address, FakeServer.TOKEN, "Sam")
        val http = ChurnHttp().also { it.account = account }
        val model = AppModel(ServerChurn(http, account), MainScope(), kept)
        rule.setContent { Look { Library(model) } }
        focusIsOn(HERO)
    }

    private fun type(word: String) = word.forEach { press(KeyEvent.KEYCODE_A + (it - 'a')) }

    private fun playsEpisode(from: Long = 0) {
        server.episodeSeconds = from
        open()
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        press(if (from > 0) KeyEvent.KEYCODE_DPAD_RIGHT else KeyEvent.KEYCODE_DPAD_DOWN)
        focusIsOn(if (from > 0) "continue/e2" else "next/e2")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("player")
    }

    @Test fun aFilmsPageOffersToResumeBeginAgainOrHearACommentary() {
        open()
        repeat(3) { press(KeyEvent.KEYCODE_DPAD_DOWN) }
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("play")
        appears("▶  Resume from 1:00")
        appears("2016 · 1h 56m · PG-13")
        appears("Commentary")
        looksFocused("play")
        picture("film")
        repeat(2) { press(KeyEvent.KEYCODE_DPAD_RIGHT) }
        focusIsOn("commentary/2")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("player")
        assertTrue(server.asked("GET", "/api/v1/playback/items/f1").single().path.endsWith("audio=2"))
        eventually("start") { server.asked("POST", "/api/v1/playback/items/f1/start").size == 1 }
        assertTrue(server.asked("POST", "/api/v1/playback/items/f1/start").single().body.contains("Ticks\":6"))
    }

    @Test fun aShowOpensOnTheEpisodeToWatchNext() {
        open()
        repeat(4) { press(KeyEvent.KEYCODE_DPAD_DOWN) }
        focusIsOn("shows/s1")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("play")
        appears("▶  Play S2, E2")
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        focusIsOn("season/2")
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        focusIsOn("episode/2-2")
        appears("4. Honeydew")
        appears("Not in your library yet")
        picture("show")
        press(KeyEvent.KEYCODE_DPAD_UP)
        focusIsOn("season/2")
        press(KeyEvent.KEYCODE_DPAD_LEFT)
        focusIsOn("season/1")
        appears("2. Hands")
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        focusIsOn("episode/1-1")
        // Back leaves the page for the card it was opened from.
        press(KeyEvent.KEYCODE_BACK)
        focusIsOn("shows/s1")
    }

    @Test fun searchFindsAsItIsTypedAndForgivesASlip() {
        open()
        press(KeyEvent.KEYCODE_DPAD_UP)
        focusIsOn("search")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("key/a")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        type("rrival")
        appears("In your library")
        picture("search")
        press(KeyEvent.KEYCODE_DPAD_RIGHT)
        repeat(5) { press(KeyEvent.KEYCODE_DPAD_RIGHT) }
        focusIsOn("found/f1")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("play")
        press(KeyEvent.KEYCODE_BACK)
        focusIsOn("found/f1")
        assertEquals(listOf("Arrival"), kept.searches)

        repeat(7) { press(KeyEvent.KEYCODE_DEL) }
        type("arival")
        appears("Closest in your library")
        repeat(6) { press(KeyEvent.KEYCODE_DEL) }
        type("villeneuve")
        appears("Denis Villeneuve in your library")
        repeat(10) { press(KeyEvent.KEYCODE_DEL) }
        type("zzz")
        appears("“zzz” isn't in your library")
        picture("search-nothing")
    }

    @Test fun aSearchBeforeIsOfferedAgain() {
        kept.searches = listOf("Arrival")
        open()
        press(KeyEvent.KEYCODE_DPAD_UP)
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("key/a")
        repeat(7) { press(KeyEvent.KEYCODE_DPAD_DOWN) }
        focusIsOn("offer/Arrival")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("found/f1")
    }

    @Test fun theIntroIsSkippedWithOneButton() {
        playsEpisode()
        appears("Skip Intro")
        picture("skip-intro")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        press(KeyEvent.KEYCODE_DPAD_CENTER) // Now it pauses again.
        appears("❚❚  1:0", part = true)
    }

    @Test fun theNextEpisodeIsOfferedAsTheCreditsStart() {
        playsEpisode(from = 98)
        focusIsOn("play-now")
        looksFocused("play-now")
        appears("Sundae")
        picture("up-next")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        eventually("the next one") { server.asked("POST", "/api/v1/playback/items/e3/start").size == 1 }
        // The first counts as watched to its end.
        assertTrue(server.asked("POST", "/api/v1/playback/items/e2/stop").single().body.contains("Ticks\":1300000000,"))
        focusIsOn("player")
    }

    @Test fun theCreditsCanBeWatched() {
        playsEpisode(from = 98)
        focusIsOn("play-now")
        press(KeyEvent.KEYCODE_DPAD_RIGHT)
        focusIsOn("keep-watching")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("player")
        assertEquals(0, server.asked("GET", "/api/v1/playback/items/e3").size)
    }

    @Test fun subtitlesAndSoundAreChosenOverTheFilm() {
        playsEpisode(from = 70)
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        focusIsOn("subtitles/off")
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        focusIsOn("subtitles/4")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        eventually("subtitles") { server.asked("GET", "/api/subtitles/4").isNotEmpty() }
        assertEquals(0, server.asked("GET", "/api/subtitles/3").size)
        assertEquals("spa", kept.subtitles)
        picture("tracks")
        repeat(2) { press(KeyEvent.KEYCODE_DPAD_DOWN) }
        focusIsOn("sound/2")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        eventually("the commentary") { server.asked("GET", "/api/v1/playback/items/e2").last().path.endsWith("audio=2") }
        focusIsOn("player")
        eventually("goes on") { server.asked("POST", "/api/v1/playback/items/e2/start").size == 2 }
        picture("subtitles")
    }
}
