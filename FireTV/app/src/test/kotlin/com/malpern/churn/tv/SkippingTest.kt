package com.malpern.churn.tv

import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SkippingTest {
    private val skipping = Skipping(10.minutes)

    @Test fun `presses add up to one move`() {
        // The film plays on between presses, which mustn't matter.
        skipping.press(forward = true, from = 60.seconds)
        skipping.press(forward = true, from = 61.seconds)
        assertEquals(80.seconds, skipping.press(forward = true, from = 62.seconds) - 10.seconds)
        assertEquals(90.seconds, skipping.finish())
        assertNull(skipping.finish())
    }

    @Test fun `it stays within the film`() {
        assertEquals(Duration.ZERO, skipping.press(forward = false, from = 4.seconds))
        skipping.finish()
        assertEquals(595.seconds, skipping.press(forward = true, from = 594.seconds))
    }

    @Test fun `holding the button goes faster`() {
        assertEquals(30.seconds, skipping.press(forward = true, from = Duration.ZERO, held = 10))
        assertEquals(90.seconds, skipping.press(forward = true, from = Duration.ZERO, held = 30))
    }
}
