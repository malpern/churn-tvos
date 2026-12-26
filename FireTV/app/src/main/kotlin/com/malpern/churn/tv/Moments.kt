package com.malpern.churn.tv

import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds

/** A stretch of an episode or film that Churn knows the meaning of. */
data class Segment(val start: Duration, val end: Duration)

data class Segments(val intro: Segment? = null, val recap: Segment? = null, val outro: Segment? = null)

data class NextEpisode(val id: String, val episode: Episode)

/** The skip button to show at a moment, and where it goes. */
data class SkipAction(val kind: Kind, val to: Duration) {
    enum class Kind(val label: Int) {
        RECAP(R.string.skip_recap), INTRO(R.string.skip_intro), CREDITS(R.string.skip_credits)
    }

    companion object {
        fun at(position: Duration, segments: Segments): SkipAction? =
            listOf(Kind.RECAP to segments.recap, Kind.INTRO to segments.intro, Kind.CREDITS to segments.outro).firstNotNullOfOrNull { (kind, part) ->
                // Not in the last half second, where it would do nothing.
                part?.takeIf { position >= it.start && it.end - position > 500.milliseconds }?.let { SkipAction(kind, it.end) }
            }
    }
}

/**
 * When to offer the next episode: as the credits start, if Churn marked them, otherwise shortly before
 * the end. Null for a film, the last episode, or anything too short to have credits.
 */
fun offerNextAt(runtime: Duration, segments: Segments, next: NextEpisode?): Duration? {
    if (next == null || runtime <= 2.minutes) return null
    // Credits marked in the first half are a mistake; ones at the very end leave no time.
    val credits = segments.outro?.start?.takeIf { it >= runtime / 2 && it < runtime - 1.seconds }
    return credits ?: (runtime - 20.seconds)
}
