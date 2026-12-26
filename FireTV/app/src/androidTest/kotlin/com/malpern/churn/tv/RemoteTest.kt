package com.malpern.churn.tv

import android.view.KeyEvent
import kotlinx.coroutines.MainScope
import org.junit.Test

/** The app used as a person does, with real presses of the remote, on a film kept in the app. */
class RemoteTest : ScreenTest() {
    private fun open(film: String = "asset:///film.mp4") {
        val model = AppModel(DemoChurn(film, pictures = false), MainScope())
        rule.setContent { Look { Library(model) } }
        focusIsOn(HERO)
        looksFocused(HERO)
        picture("home")
    }

    @Test fun aFilmThatFailsOffersToTryAgain() {
        open("asset:///missing.mp4")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        appears("Can't play Arrival")
        focusIsOn("retry")
        looksFocused("retry")
        picture("cannot-play")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("retry")
        press(KeyEvent.KEYCODE_BACK)
        focusIsOn(HERO)
        looksFocused(HERO)
    }

    @Test fun aRowIsLeftAndComeBackTo() {
        open()
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        focusIsOn("continue/j1")
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        focusIsOn("next/e202")
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        press(KeyEvent.KEYCODE_DPAD_RIGHT)
        focusIsOn("movies/j2")
        press(KeyEvent.KEYCODE_DPAD_DOWN)
        focusIsOn("shows/j3")
        press(KeyEvent.KEYCODE_DPAD_UP)
        focusIsOn("movies/j2")
    }

    @Test fun aFilmPlaysPausesSkipsAndComesBackToItsCard() {
        open()
        repeat(3) { press(KeyEvent.KEYCODE_DPAD_DOWN) }
        press(KeyEvent.KEYCODE_DPAD_RIGHT)
        focusIsOn("movies/j2")

        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("play")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        focusIsOn("player")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        appears("❚❚  0:0", part = true)
        repeat(3) { press(KeyEvent.KEYCODE_DPAD_RIGHT) }
        appears("❚❚  0:3", part = true)
        picture("player")

        press(KeyEvent.KEYCODE_BACK)
        focusIsOn("play")
        appears("▶  Resume from 0:3", part = true)
        press(KeyEvent.KEYCODE_BACK)
        focusIsOn("movies/j2")
        appears("Paddington 2")
        repeat(3) { press(KeyEvent.KEYCODE_DPAD_UP) }
        focusIsOn(HERO)
        appears("▶  Resume from 0:3", part = true)
    }
}
