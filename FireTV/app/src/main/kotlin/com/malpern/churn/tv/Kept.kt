package com.malpern.churn.tv

import android.content.Context
import androidx.core.content.edit

/** What this TV remembers for whoever is signed in. */
interface Kept {
    /** Titles opened from Search, newest first: choosing one is much quicker than typing it. */
    var searches: List<String>

    /** The language (or name) of the subtitles last chosen, [OFF], or null when nobody has chosen. */
    var subtitles: String?

    fun opened(title: String) {
        searches = (listOf(title) + (searches - title)).take(MOST)
    }

    fun forget() {
        searches = emptyList()
        subtitles = null
    }

    companion object {
        const val OFF = "off"
        private const val MOST = 8
    }
}

class KeptInMemory : Kept {
    override var searches = emptyList<String>()
    override var subtitles: String? = null
}

class KeptOnTv(context: Context) : Kept {
    private val file = context.getSharedPreferences("kept", Context.MODE_PRIVATE)
    override var searches: List<String>
        get() = file.getString("searches", null)?.let { runCatching { ChurnHttp.json.decodeFromString<List<String>>(it) }.getOrNull() }.orEmpty()
        set(value) = file.edit { putString("searches", ChurnHttp.json.encodeToString(value)) }
    override var subtitles: String?
        get() = file.getString("subtitles", null)
        set(value) = file.edit { putString("subtitles", value) }
}
