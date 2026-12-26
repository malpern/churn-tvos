package com.malpern.churn.tv

import android.content.Context
import androidx.annotation.StringRes
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.edit
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl

/** Remembers who is signed in between launches. */
interface AccountStore {
    var account: Account?
}

/** In the app's own storage, which no other app can read and no backup copies. */
class SavedAccount(context: Context) : AccountStore {
    private val file = context.getSharedPreferences("account", Context.MODE_PRIVATE)
    override var account: Account?
        get() = file.getString("account", null)?.let { runCatching { ChurnHttp.json.decodeFromString<Account>(it) }.getOrNull() }
        set(value) = file.edit(commit = true) { if (value == null) clear() else putString("account", ChurnHttp.json.encodeToString(value)) }
}

/** Where the app is on its way to a library. */
sealed interface Stage {
    data object Looking : Stage
    data class Address(@StringRes val problem: Int? = null, val checking: Boolean = false) : Stage
    data class Pairing(val code: String, val approve: String, val server: String) : Stage

    /** Signed out, or signing in came to nothing: it starts again when asked. */
    data class Stopped(val server: HttpUrl, @StringRes val what: Int, val said: String? = null, @StringRes val detail: Int? = null) : Stage
    data class Ready(val model: AppModel) : Stage
}

/** Finds Churn, and signs this TV in by having someone approve a code on their phone. */
class Connecting(
    private val http: ChurnHttp, private val store: AccountStore, private val discovery: Discovery, private val deviceName: String,
    private val kept: Kept = KeptInMemory(),
    private val codeLasts: Duration = CODE_LASTS,
) : ViewModel() {
    var stage by mutableStateOf<Stage>(Stage.Looking)
        private set
    private var work: Job? = null

    init {
        store.account?.let(::enter) ?: look()
    }

    fun look() = begin {
        stage = Stage.Looking
        settle(discovery.look(), problem = null)
    }

    fun askForAddress() = begin { stage = Stage.Address() }

    fun use(address: String) = begin {
        stage = Stage.Address(checking = true)
        settle(discovery.check(address), problem = R.string.address_none)
    }

    fun signIn(server: HttpUrl) = begin { pair(server) }

    private fun signedOut(account: Account, @StringRes why: Int) {
        store.account = null
        http.account = null
        kept.forget()
        stage = Stage.Stopped(account.server.toHttpUrl(), why)
    }

    private fun begin(work: suspend () -> Unit) {
        this.work?.cancel()
        this.work = viewModelScope.launch { work() }
    }

    private suspend fun settle(found: Found, @StringRes problem: Int?) = when (found) {
        is Found.Server -> pair(found.url)
        Found.TooOld -> stage = Stage.Address(R.string.address_old)
        Found.Nothing -> stage = Stage.Address(problem)
    }

    /**
     * Shows a code until someone approves it. Each code sends an alert to the household's phones, so
     * after one is turned down or runs out, the next waits for a person at the TV to ask.
     */
    private suspend fun pair(server: HttpUrl) {
        val start = try {
            http.read<Start>(http.post(server.api("tv/pair/start"), Asking(deviceName, "tv")))
        } catch (problem: ChurnProblem) {
            stage = Stage.Stopped(server, R.string.pair_failed, (problem as? ChurnProblem.Refused)?.said, R.string.cannot_reach_detail)
            return
        }
        val approve = server.resolve(start.approvePath)
        if (approve == null) {
            stage = Stage.Stopped(server, R.string.pair_failed)
            return
        }
        stage = Stage.Pairing(start.code, approve.toString(), server.host)
        val answer = wait(server, start)
        stage = when {
            answer.status == "approved" && answer.token != null -> {
                val account = Account(server.toString(), answer.token, answer.user?.name.orEmpty())
                store.account = account
                return enter(account)
            }
            answer.status == "expired" -> Stage.Stopped(server, R.string.pair_expired)
            else -> Stage.Stopped(server, R.string.pair_denied)
        }
    }

    /** Churn says when a code runs out. If it stops answering, the TV goes by its own time. */
    private suspend fun wait(server: HttpUrl, start: Start): Status =
        withTimeoutOrNull(codeLasts) { poll(server, start) } ?: Status("expired")

    private suspend fun poll(server: HttpUrl, start: Start): Status {
        while (true) {
            delay(start.pollIntervalSeconds.coerceAtLeast(MIN_POLL).seconds)
            val status = try {
                http.get<Status>(server.api("tv/pair/${start.code}"), mapOf("x-churn-pair-token" to start.pollToken))
            } catch (problem: ChurnProblem.Refused) {
                if (problem.status in setOf(401, 403, 404, 410)) return Status("expired")
                continue
            } catch (_: ChurnProblem) {
                // The network may come back before the code runs out.
                continue
            }
            if (status.status != "pending") return status
        }
    }

    private fun enter(account: Account) {
        http.account = account
        stage = Stage.Ready(AppModel(ServerChurn(http, account), viewModelScope, kept) { why -> signedOut(account, why) })
    }

    @Serializable private data class Asking(val deviceName: String, val deviceKind: String)
    @Serializable private data class Start(val code: String, val pollToken: String, val approvePath: String, val pollIntervalSeconds: Double = 3.0)
    @Serializable private data class Status(val status: String, val token: String? = null, val user: Person? = null)
    @Serializable private data class Person(val name: String = "")

    private companion object {
        const val MIN_POLL = 0.2

        /** A little over the server's ten minutes, so it has the first say. */
        val CODE_LASTS = 11.minutes
    }
}
