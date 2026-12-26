package com.malpern.churn.tv

import androidx.annotation.StringRes
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.time.Duration
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Someone's library, and what they are watching. [onSignedOut] is told why. */
class AppModel(private val churn: Churn, private val scope: CoroutineScope, val kept: Kept = KeptInMemory(), private val onSignedOut: (Int) -> Unit = {}) {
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

    /** Pages opened from Home, the one showing last. */
    val pages = mutableStateListOf<Page>()

    /** The card last used on each page, to come back to. Plain, as nothing is drawn from it. */
    val lastFocus = mutableMapOf<String, String>()

    /** Presses of the remote's arrows. */
    var presses by mutableIntStateOf(0)

    /** What is being searched for, kept while a title found is looked at. */
    var searchText by mutableStateOf("")

    /** What is known of the titles opened, by id. */
    val shows = mutableStateMapOf<String, ShowDetail>()
    val commentaries = mutableStateMapOf<String, List<Track>>()

    /** The show that couldn't be read. */
    var showProblem by mutableStateOf<String?>(null)
        private set

    /** Counts readings of Home. A page reads its show again after each, as something may have been watched. */
    var readings by mutableIntStateOf(0)
        private set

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
        readings++
    }

    fun go(page: Page) {
        if (pages.lastOrNull() == page) return
        if (page == Page.Search) searchText = ""
        if (page is Page.Title && pages.lastOrNull() == Page.Search) kept.opened(page.item.name)
        pages += page
    }

    fun back() {
        pages.removeLastOrNull()?.let { lastFocus -= it.key }
    }

    /** What is in progress, or next, of a film or show. */
    fun watching(item: LibraryItem): WatchingItem? =
        home?.watching?.firstOrNull { if (item.isMovie) it.id == item.id && !it.isUpNext else it.seriesId == item.id }

    /** Reads what the page of a title shows beyond what Home knows. */
    suspend fun read(item: LibraryItem) {
        if (item.isMovie) {
            if (item.id !in commentaries) attempt({}) { commentaries[item.id] = churn.commentaries(item.id) }
        } else {
            attempt({ if (item.id !in shows) showProblem = item.id }) {
                shows[item.id] = churn.show(item.id)
                showProblem = null
            }
        }
    }

    /** Churn's answer to a search. When there is none, what the library has still shows. */
    suspend fun search(query: String): SearchAnswer {
        var answer = SearchAnswer(query)
        attempt({}) { answer = churn.search(query) }
        return answer
    }

    /** Starts where it stopped, unless told where. */
    fun play(itemId: String, title: String, startAt: Duration? = null, sound: Int? = null) = open(itemId, title, Quality.MAX, startAt, sound)

    /** This TV can't show the film as it is, so Churn converts it, from where it had got to. */
    fun simplify(request: PlayRequest, at: Duration) {
        // One already on its way replaces this film anyway.
        if (opening?.isActive != true) again(request, at, Quality.HIGH, request.sound)
    }

    /** Another language or a commentary, from the same place. */
    fun hear(request: PlayRequest, sound: Int, at: Duration) = again(request, at, request.quality, sound)

    private fun again(request: PlayRequest, at: Duration, quality: Quality, sound: Int?) {
        // What someone chooses replaces what was on its way, and Churn has already heard that this stopped.
        if (opening?.isActive == true) opening?.cancel() else report(request, Report(Report.Kind.STOP, at, paused = true))
        opening = null
        open(request.itemId, request.title, quality, at, sound)
    }

    /** Goes on to the next episode. This one counts as watched, credits and all. */
    fun goOn(request: PlayRequest) {
        val next = request.next ?: return
        if (opening?.isActive == true) return
        report(request, Report(Report.Kind.STOP, request.runtime, paused = true, finished = true))
        open(next.id, next.episode.name, Quality.MAX, startAt = null, sound = null)
    }

    private fun open(itemId: String, title: String, quality: Quality, startAt: Duration?, sound: Int?) {
        // A second press while the first is on its way changes nothing.
        if (opening?.isActive == true) return
        opening = scope.launch {
            attempt({
                if (playing != null) refresh()
                playing = null
                refused = Refused(title, (it as? ChurnProblem.Refused)?.said)
            }) {
                playing = churn.open(itemId, quality, sound).let { if (startAt == null) it else it.copy(start = startAt) }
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
        // Churn counts a film as watched by how near its end it stopped, and a player can end a little short.
        val place = if (finished) maxOf(at, request.runtime) else at
        val told = report(request, Report(Report.Kind.STOP, place, paused = true, finished))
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

/** Somewhere to go from Home. */
sealed interface Page {
    val key: String

    data class Title(val item: LibraryItem) : Page {
        override val key get() = "title/${item.id}"
    }

    data object Search : Page {
        override val key get() = "search"
    }
}

data class Refused(val title: String, val said: String?)
