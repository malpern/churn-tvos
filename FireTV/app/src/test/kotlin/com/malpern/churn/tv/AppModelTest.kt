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

    @Test fun `a soundtrack chosen while a film is being converted is the one that plays`() {
        val stops = mutableListOf<Report>()
        val slow = SlowChurn()
        val churn = object : Churn by slow {
            override suspend fun open(itemId: String, quality: Quality, sound: Int?) = slow.open(itemId, quality, sound).copy(sound = sound)
            override suspend fun report(request: PlayRequest, report: Report) {
                stops += report
            }
        }
        val model = AppModel(churn, CoroutineScope(Dispatchers.Unconfined))
        model.play("j1", "Arrival")
        val request = checkNotNull(model.playing)
        model.simplify(request, Duration.ZERO)
        model.hear(request, 2, Duration.ZERO)
        slow.converted.complete(Unit)
        assertEquals(2, model.playing?.sound)
        assertEquals(1, stops.size)
    }

    @Test fun `a film played to its end stops there, even if the player ended a little short`() {
        val stops = mutableListOf<Report>()
        val demo = DemoChurn("file:///film", pictures = false)
        val churn = object : Churn by demo {
            override suspend fun report(request: PlayRequest, report: Report) {
                stops += report
            }
        }
        val model = AppModel(churn, CoroutineScope(Dispatchers.Unconfined))
        for (finished in listOf(true, false)) {
            model.play("j1", "Arrival")
            val runtime = checkNotNull(model.playing).runtime
            model.stopped(runtime / 2, finished)
            assertEquals(if (finished) runtime else runtime / 2, stops.last().position)
        }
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
