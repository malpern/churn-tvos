package com.malpern.churn.tv

import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class HomeTest {
    private val churn = DemoChurn("file:///film", pictures = false)

    @Test fun `times read as on a clock`() {
        assertEquals("3:18", clock(198.seconds))
        assertEquals("1:06:40", clock(4000.seconds))
        assertEquals("0:00", clock((-3).seconds))
    }

    @Test fun `what is in progress comes first, apart from what is next`() = runBlocking {
        val home = churn.home()
        assertEquals("Arrival", home.hero?.title)
        assertEquals(listOf("j1"), home.inProgress.map { it.id })
        assertEquals(listOf("e202"), home.upNext.map { it.id })
        assertEquals(0.25f, home.hero!!.progress, 0.001f)
    }

    @Test fun `stopping a film puts it at the top, where it was left`() = runBlocking {
        churn.stop("j2", 4.minutes)
        assertEquals("Paddington 2", churn.home().hero?.title)
        assertEquals(4.minutes, churn.open("j2").start)
    }

    @Test fun `a finished film leaves Continue watching`() = runBlocking {
        churn.report(churn.open("j1"), Report(Report.Kind.STOP, 10.minutes, paused = true, finished = true))
        assertEquals(emptyList<String>(), churn.home().inProgress.map { it.id })
        assertEquals(Duration.ZERO, churn.open("j1").start)
    }

    @Test fun `a film never takes more memory than the TV gives the app`() {
        assertEquals(16 shl 20, filmMemory(48L shl 20))
        assertEquals(96 shl 20, filmMemory(512L shl 20))
    }

    @Test fun `something not in the library doesn't play`() = runBlocking {
        assertTrue(runCatching { churn.open("nothing") }.exceptionOrNull() is ChurnProblem.Refused)
    }

    private suspend fun DemoChurn.stop(itemId: String, at: Duration) = report(open(itemId), Report(Report.Kind.STOP, at, paused = true))
}
