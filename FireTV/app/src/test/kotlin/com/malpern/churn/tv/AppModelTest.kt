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
        override suspend fun open(itemId: String, quality: Quality): PlayRequest {
            if (quality == Quality.HIGH) converted.await()
            return demo.open(itemId, quality)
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
