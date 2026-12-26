package com.malpern.churn.tv

import android.graphics.Color
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Rule
import org.junit.Test

/** The app used as a person does, with real presses of the remote, on a film kept in the app. */
class RemoteTest {
    @get:Rule val rule = createAndroidComposeRule<ComponentActivity>()

    private fun open(film: String = "asset:///film.mp4") {
        val model = AppModel(DemoChurn(film, pictures = false))
        rule.setContent { App(model) }
        focusIsOn(HERO)
        looksFocused(HERO)
    }

    @Test fun aFilmThatFailsOffersToTryAgain() {
        open("asset:///missing.mp4")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        appears("Can't play Arrival")
        focusIsOn("retry")
        looksFocused("retry")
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
        focusIsOn("player")
        press(KeyEvent.KEYCODE_DPAD_CENTER)
        appears("❚❚  0:0", part = true)
        repeat(3) { press(KeyEvent.KEYCODE_DPAD_RIGHT) }
        appears("❚❚  0:3", part = true)

        press(KeyEvent.KEYCODE_BACK)
        focusIsOn("movies/j2")
        appears("Paddington 2")
        repeat(3) { press(KeyEvent.KEYCODE_DPAD_UP) }
        focusIsOn(HERO)
        appears("▶  Resume from 0:3", part = true)
    }

    private fun press(key: Int) {
        InstrumentationRegistry.getInstrumentation().sendKeyDownUpSync(key)
        rule.waitForIdle()
    }

    private fun focusIsOn(tag: String) {
        rule.waitUntil("focus on $tag", 10_000) {
            rule.onAllNodes(hasTestTag(tag).and(isFocused())).fetchSemanticsNodes().isNotEmpty()
        }
    }

    /** A button can have the focus without showing it, so this looks at the screen: it should be white. */
    private fun looksFocused(tag: String) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        rule.waitUntil("$tag drawn in focus", 5_000) {
            val button = rule.onNodeWithTag(tag).fetchSemanticsNode().boundsInWindow
            val screen = instrumentation.uiAutomation.takeScreenshot() ?: return@waitUntil false
            screen.getPixel(button.center.x.toInt(), button.top.toInt() + 8) == Color.WHITE
        }
    }

    private fun appears(text: String, part: Boolean = false) {
        rule.waitUntil("\"$text\"", 10_000) {
            rule.onAllNodes(hasText(text, substring = part)).fetchSemanticsNodes().isNotEmpty()
        }
    }
}
