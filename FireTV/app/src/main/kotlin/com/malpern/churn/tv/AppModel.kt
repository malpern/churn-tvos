package com.malpern.churn.tv

import androidx.annotation.StringRes
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.time.Duration
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Someone's library, and what they are watching. [onSignedOut] is told why. */
class AppModel(private val churn: Churn, private val scope: CoroutineScope, private val onSignedOut: (Int) -> Unit = {}) {
    var home by mutableStateOf<Home?>(null)
        private set
    var playing by mutableStateOf<PlayRequest?>(null)
        private set

    /** Home couldn't be loaded, and there is no earlier one to show. */
    var problem by mutableStateOf<ChurnProblem?>(null)
        private set

    /** What couldn't be opened, and why, until it's dismissed. */
    var refused by mutableStateOf<Refused?>(null)
        private set
    val signedIn get() = churn.signedIn
    val films get() = churn.films

    /** The card a film was started from, to come back to. Plain, as nothing is drawn from it. */
    var lastFocus: String? = null

    private var opening: Job? = null
    private val reports = Mutex()

    init {
        refresh()
    }

    fun refresh() {
        scope.launch { load() }
    }

    private suspend fun load() = attempt({ if (home == null) problem = it }) {
        home = churn.home()
        problem = null
    }

    fun play(itemId: String, title: String) = open(itemId, title, Quality.MAX, startAt = null)

    /** This TV can't show the film as it is, so Churn converts it, from where it had got to. */
    fun simplify(request: PlayRequest, at: Duration) {
        report(request, Report(Report.Kind.STOP, at, paused = true))
        open(request.itemId, request.title, Quality.HIGH, at)
    }

    private fun open(itemId: String, title: String, quality: Quality, startAt: Duration?) {
        // A second press while the first is on its way changes nothing.
        if (opening?.isActive == true) return
        opening = scope.launch {
            attempt({ playing = null; refused = Refused(title, (it as? ChurnProblem.Refused)?.said) }) {
                playing = churn.open(itemId, quality).let { if (startAt == null) it else it.copy(start = startAt) }
            }
        }
    }

    fun dismissRefusal() {
        refused = null
    }

    /** Tells Churn in the order things happened. A lost report isn't worth stopping a film for. */
    fun report(request: PlayRequest, report: Report): Job = scope.launch {
        reports.withLock { attempt({}) { churn.report(request, report) } }
    }

    /** Continue watching is right only once Churn knows where this stopped. */
    fun stopped(at: Duration, finished: Boolean) {
        val request = playing ?: return
        // A converted one still on its way must not start after the person has left.
        opening?.cancel()
        playing = null
        val told = report(request, Report(Report.Kind.STOP, at, paused = true, finished))
        scope.launch {
            told.join()
            load()
        }
    }

    fun signOut() {
        scope.launch { attempt({}) { churn.signOut() } }.invokeOnCompletion { onSignedOut(R.string.signed_out) }
    }

    private suspend fun attempt(failed: (ChurnProblem) -> Unit, work: suspend () -> Unit) {
        try {
            work()
        } catch (_: ChurnProblem.SignedOut) {
            onSignedOut(R.string.unpaired)
        } catch (problem: ChurnProblem) {
            failed(problem)
        }
    }
}

data class Refused(val title: String, val said: String?)
