package com.malpern.churn.tv

import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ShowsTest {
    private fun episode(season: Int, number: Int, here: Boolean = true, played: Boolean = false) =
        ShowEpisode("$season-$number", "e$season$number".takeIf { here }, season, number, "", null, null, null, played, 0f)

    @Test fun `a season starts at the episode in progress`() {
        val season = listOf(episode(1, 1), episode(1, 2), episode(1, 3))
        assertEquals("1-2", season.startingAt("e12")?.key)
    }

    @Test fun `then after the last one watched, not in a gap left long ago`() {
        val season = listOf(episode(1, 1), episode(1, 2, played = true), episode(1, 3, here = false), episode(1, 4))
        assertEquals("1-4", season.startingAt(null)?.key)
    }

    @Test fun `then the first not watched, the first that plays, the first`() {
        assertEquals("1-1", listOf(episode(1, 1), episode(1, 2, played = true)).startingAt(null)?.key)
        assertEquals("1-2", listOf(episode(1, 1, here = false), episode(1, 2, played = true)).startingAt(null)?.key)
        assertEquals("1-1", listOf(episode(1, 1, here = false)).startingAt(null)?.key)
        assertNull(emptyList<ShowEpisode>().startingAt(null))
    }

    @Test fun `a show opens on the season being watched, else Churn's pick, else the last`() {
        val seasons = listOf(Season(0, "Specials", 1), Season(1, "Season 1", 2), Season(2, "Season 2", 2), Season(3, "Season 3", 0))
        val show = ShowDetail(1, seasons, emptyList())
        assertEquals(2, show.startingSeason(2))
        assertEquals(1, show.startingSeason(3)) // Nothing there to watch.
        assertEquals(1, show.startingSeason(null))
        assertEquals(2, show.copy(defaultSeason = null).startingSeason(null))
    }

    @Test fun `Play starts at the first episode, not a special`() {
        val show = ShowDetail(null, emptyList(), listOf(episode(2, 1), episode(0, 1), episode(1, 1, here = false), episode(1, 2)))
        assertEquals("1-2", show.first?.key)
    }

    private val segments = Segments(intro = Segment(10.seconds, 70.seconds), outro = Segment(28.minutes, 30.minutes))
    private val next = NextEpisode("e2", Episode(1, 2, "Two"))

    @Test fun `the skip button is there in the intro and not at its very end`() {
        assertNull(SkipAction.at(9.seconds, segments))
        assertEquals(SkipAction(SkipAction.Kind.INTRO, 70.seconds), SkipAction.at(10.seconds, segments))
        assertNull(SkipAction.at(69.6.seconds, segments))
        assertEquals(SkipAction.Kind.CREDITS, SkipAction.at(29.minutes, segments)?.kind)
    }

    @Test fun `the next episode is offered as the credits start, or 20 seconds before the end`() {
        assertEquals(28.minutes, offerNextAt(30.minutes, segments, next))
        assertEquals(29.minutes + 40.seconds, offerNextAt(30.minutes, Segments(), next))
        // Credits in the first half are a mistake.
        assertEquals(29.minutes + 40.seconds, offerNextAt(30.minutes, Segments(outro = Segment(Duration.ZERO, 9.minutes)), next))
        assertNull(offerNextAt(30.minutes, segments, null))
        assertNull(offerNextAt(90.seconds, Segments(), next))
    }
}
