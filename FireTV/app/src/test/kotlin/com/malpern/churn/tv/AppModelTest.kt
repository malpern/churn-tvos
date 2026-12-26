package com.malpern.churn.tv

import kotlin.time.Duration
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class AppModelTest {
    /** Converting takes until [converted]. */
    private class SlowChurn(private val demo: DemoChurn = DemoChurn("file:///film", pictures = false)) : Churn by demo {
        val converted = CompletableDeferred<Unit>()
        override suspend fun open(itemId: String, quality: Quality, sound: Int?): PlayRequest {
            if (quality == Quality.HIGH) converted.await()
            return demo.open(itemId, quality, sound)
        }
    }

    @Test fun `leaving while a film is being converted doesn't bring it back`() {
        val churn = SlowChurn()
        val model = AppModel(churn, CoroutineScope(Dispatchers.Unconfined))
        model.play("j1", "Arrival")
        model.simplify(checkNotNull(model.playing), Duration.ZERO)
        model.stopped(Duration.ZERO, finished = false)
        churn.converted.complete(Unit)
        assertNull(model.playing)
    }

    @Test fun `titles opened from Search are kept, newest first and once each`() {
        val model = AppModel(DemoChurn("file:///film", pictures = false), CoroutineScope(Dispatchers.Unconfined))
        val (one, two) = checkNotNull(model.home).movies
        for (film in listOf(one, two, one)) {
            model.go(Page.Search)
            model.go(Page.Title(film))
            model.back()
            model.back()
        }
        model.go(Page.Title(two)) // Not from Search.
        assertEquals(listOf(one.name, two.name), model.kept.searches)
    }

    @Test fun `focus that Android gives by itself isn't where a page starts`() {
        val model = AppModel(DemoChurn("file:///film", pictures = false), CoroutineScope(Dispatchers.Unconfined))
        val focus = PageFocus(model, HOME, first = HERO)
        focus.landedOn("search")
        assertEquals(false, focus.landed)
        assertNull(model.lastFocus[HOME])
        focus.landedOn(HERO)
        focus.landedOn("search")
        assertEquals("search", model.lastFocus[HOME])
        // A film that left Continue watching has no card to come back to.
        assertEquals(HERO, PageFocus(model, "title/x", first = HERO).start)
    }

    @Test fun `staying gets the converted one`() {
        val churn = SlowChurn()
        val model = AppModel(churn, CoroutineScope(Dispatchers.Unconfined))
        model.play("j1", "Arrival")
        model.simplify(checkNotNull(model.playing), Duration.ZERO)
        churn.converted.complete(Unit)
        assertNotNull(model.playing)
        assertEquals(Quality.HIGH, model.playing?.quality)
    }
}
