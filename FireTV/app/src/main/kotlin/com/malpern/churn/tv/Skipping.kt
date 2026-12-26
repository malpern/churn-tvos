package com.malpern.churn.tv

import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/**
 * Where Left and Right take the film. Presses add up to one place to go, so the film is moved once,
 * when they stop, rather than loading a new place for every press: that is slow on an old stick.
 */
class Skipping(private val length: Duration) {
    /** Where it is heading, or null when nothing is being skipped. */
    var target: Duration? = null
        private set

    /** [held] is how many times the remote has repeated a held button; holding goes faster. */
    fun press(forward: Boolean, from: Duration, held: Int = 0): Duration {
        val step = when {
            held >= 30 -> 60.seconds
            held >= 10 -> 30.seconds
            else -> 10.seconds
        }
        // Stop short of the very end, so holding Right doesn't finish the film.
        val last = (length - 5.seconds).coerceAtLeast(Duration.ZERO)
        val to = (target ?: from) + if (forward) step else -step
        return to.coerceIn(Duration.ZERO, last).also { target = it }
    }

    /** The place to go now that the presses have stopped. */
    fun finish(): Duration? = target.also { target = null }
}
