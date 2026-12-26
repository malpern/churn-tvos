package com.malpern.churn.tv

import android.view.KeyEvent
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTextReplacement
import androidx.test.platform.app.InstrumentationRegistry
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** From nothing to a film playing, against a made-up server on the TV itself. */
class SignInTest : ScreenTest() {
    private val server = FakeServer(asset("film.mp4"))
    private val store = object : AccountStore { override var account: Account? = null }

    private fun asset(name: String) = InstrumentationRegistry.getInstrumentation().targetContext.assets.open(name).use { it.readBytes() }

    @After fun close() = server.close()

    private fun open(near: Boolean = true, signedIn: Boolean = false, codeLasts: Duration = 1.minutes) {
        if (signedIn) store.account = Account(server.address, FakeServer.TOKEN, "Sam")
        val http = ChurnHttp()
        // Never the real network: a name nobody answers to, and no neighbours but the made-up server.
        val discovery = Discovery(http, "http://127.0.0.1:1", server.port) { if (near) listOf("127.0.0.1") else emptyList() }
        val connecting = Connecting(http, store, discovery, "Test TV", codeLasts = codeLasts)
        rule.setContent { App(connecting) }
    }

    @Test fun signsInByCodeAndPlays() {
        open()
        appears("K7QX42")
        looksFocused("other")
        picture("sign-in")
        assertTrue(server.asked("POST", "/api/v1/tv/pair/start").single().body.contains("Test TV"))
        server.denied = true
        appears("That sign-in was turned down")
        // Each code alerts the household's phones, so the next is only for someone at the TV to ask for.
        assertEquals(1, server.asked("POST", "/api/v1/tv/pair/start").size)
        server.approved = true
        focusIsOn("choice0")
        press(KeyEvent.KEYCODE_DPAD_CENTER)

        focusIsOn(HERO)
        looksFocused(HERO)
        assertEquals(FakeServer.TOKEN, store.account?.token)
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("player")
        eventually("start") { server.asked("POST", "/api/v1/playback/items/f1/start").isNotEmpty() }
        press(KeyEvent.KEYCODE_BACK)
        eventually("stop") { server.asked("POST", "/api/v1/playback/items/f1/stop").size == 1 }
        focusIsOn(HERO)
    }

    @Test fun aCodeRunsOutWhenChurnStopsAnswering() {
        server.failing = true
        open(codeLasts = 2.seconds)
        appears("K7QX42")
        appears("That code ran out")
        focusIsOn("choice0")
    }

    @Test fun aCodeWithNowhereToApproveItSaysSo() {
        server.approvePath = "http://["
        open()
        focusIsOn("choice0")
    }

    @Test fun anAddressCanBeTyped() {
        open(near = false)
        appears("Where is your Churn?")
        picture("address")
        rule.onNodeWithTag("address").performTextReplacement("127.0.0.1:1")
        press(KeyEvent.KEYCODE_ENTER)
        appears("Nothing there answered as Churn. Check the address, and that Churn is running.")
        rule.onNodeWithTag("address").performTextReplacement("127.0.0.1:${server.port}")
        press(KeyEvent.KEYCODE_ENTER)
        appears("K7QX42")
    }

    @Test fun aFilmThisTvCannotReadIsConverted() = converts("not a film".toByteArray())

    /** Its picture would play, but no Fire TV has DTS sound. */
    @Test fun aFilmThisTvCannotPlayTheSoundOfIsConverted() = converts(asset("film-dts.mkv"))

    private fun converts(film: ByteArray) {
        server.broken = film
        open(signedIn = true)
        focusIsOn(HERO)
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        eventually("asks for it converted") { server.asked("GET", "/api/v1/playback/items/f1?quality=high").size == 1 }
        eventually("start") { server.asked("POST", "/api/v1/playback/items/f1/start").isNotEmpty() }
        showsAPicture()
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        appears("❚❚  0:0", part = true)
        picture("converted")
    }

    /** On a slow network the length is known well before there is a picture. */
    @Test fun skippingBeforeThePictureComesKeepsThePlace() {
        server.stallsAfter = 62_000 // What the film says of itself, and hardly any of it.
        open(signedIn = true)
        focusIsOn(HERO)
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("player")
        press(KeyEvent.KEYCODE_DPAD_CENTER) // Paused, so that Back leaves at once.
        eventually("skips") {
            press(KeyEvent.KEYCODE_DPAD_RIGHT)
            rule.onAllNodes(hasText("0:3", substring = true)).fetchSemanticsNodes().isNotEmpty()
        }
        press(KeyEvent.KEYCODE_BACK)
        eventually("stop") { server.asked("POST", "/api/v1/playback/items/f1/stop").size == 1 }
        val ticks = server.asked("POST", "/api/v1/playback/items/f1/stop").single().body.substringAfter("positionTicks\":").substringBefore(',').toLong()
        assertTrue("$ticks", ticks >= 30 * FakeServer.TICKS)
    }

    @Test fun signedOutElsewhereItSignsInAgain() {
        server.tokenWorks = false
        open(signedIn = true)
        appears("This TV was signed out of Churn")
        assertTrue(server.asked("POST", "/api/v1/tv/pair/start").isEmpty())
        focusIsOn("choice0")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        appears("K7QX42")
        assertNull(store.account)
    }

    @Test fun signsOut() {
        open(signedIn = true)
        focusIsOn(HERO)
        repeat(4) { press(KeyEvent.KEYCODE_DPAD_DOWN) }
        focusIsOn("account")
        picture("home-end")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("choice0")
        looksFocused("choice0")
        picture("sign-out")
        press(KeyEvent.KEYCODE_DPAD_RIGHT)
        focusIsOn("choice1")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        appears("You're signed out")
        assertNull(store.account)
        assertEquals(1, server.asked("POST", "/api/v1/auth/logout").size)
    }
}
