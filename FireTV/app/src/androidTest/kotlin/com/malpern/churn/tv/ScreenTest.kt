package com.malpern.churn.tv

import android.graphics.Bitmap
import android.graphics.Color
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.junit.Rule

/** What a test needs to use the app as a person does. */
abstract class ScreenTest {
    @get:Rule val rule = createAndroidComposeRule<ComponentActivity>()

    protected fun press(key: Int) {
        InstrumentationRegistry.getInstrumentation().sendKeyDownUpSync(key)
        rule.waitForIdle()
    }

    protected fun focusIsOn(tag: String) {
        rule.waitUntil("focus on $tag", 10_000) {
            rule.onAllNodes(hasTestTag(tag).and(isFocused())).fetchSemanticsNodes().isNotEmpty()
        }
    }

    /** A button can have the focus without showing it, so this looks at the screen: it should be white. */
    protected fun looksFocused(tag: String) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        rule.waitUntil("$tag drawn in focus", 5_000) {
            val button = rule.onNodeWithTag(tag).fetchSemanticsNode().boundsInWindow
            val screen = instrumentation.uiAutomation.takeScreenshot() ?: return@waitUntil false
            screen.getPixel(button.center.x.toInt(), button.top.toInt() + 8) == Color.WHITE
        }
    }

    /** Sound alone isn't a film playing: the middle of the screen has to be something other than black. */
    protected fun showsAPicture() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        rule.waitUntil("a picture", 10_000) {
            val screen = instrumentation.uiAutomation.takeScreenshot() ?: return@waitUntil false
            (1..9).any { part -> screen.getPixel(screen.width * part / 10, screen.height / 2) != Color.BLACK }
        }
    }

    /** Kept for a person to look at: Scripts/test-firetv.sh copies them to FireTV/app/build/screens. */
    protected fun picture(name: String) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        rule.waitUntil("the app in front", 10_000) { rule.activity.hasWindowFocus() }
        rule.waitForIdle()
        // What is ready to draw reaches the screen a few frames later on an old Android.
        SystemClock.sleep(300)
        val folder = File(instrumentation.targetContext.getExternalFilesDir(null), "screens").apply { mkdirs() }
        instrumentation.uiAutomation.takeScreenshot()?.let { screen ->
            File(folder, "$name.png").outputStream().use { screen.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
    }

    /** For what happens at the server rather than on the screen. */
    protected fun eventually(what: String, happened: () -> Boolean) = rule.waitUntil(what, 10_000, happened)

    protected fun appears(text: String, part: Boolean = false) {
        rule.waitUntil("\"$text\"", 10_000) {
            rule.onAllNodes(hasText(text, substring = part)).fetchSemanticsNodes().isNotEmpty()
        }
    }
}
