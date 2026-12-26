package com.malpern.churn.tv

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlin.time.Duration
import kotlinx.coroutines.launch

class AppModel(private val churn: Churn) : ViewModel() {
    var home by mutableStateOf<Home?>(null)
        private set
    var playing by mutableStateOf<PlayRequest?>(null)
        private set

    /** The card a film was started from, to come back to. Plain, as nothing is drawn from it. */
    var lastFocus: String? = null

    init {
        viewModelScope.launch { home = churn.home() }
    }

    fun play(itemId: String) {
        viewModelScope.launch { playing = churn.open(itemId) }
    }

    /** Continue watching is right only once Churn knows where this stopped. */
    fun stopped(at: Duration) {
        val request = playing ?: return
        playing = null
        viewModelScope.launch {
            churn.stopped(request.itemId, at)
            home = churn.home()
        }
    }
}
