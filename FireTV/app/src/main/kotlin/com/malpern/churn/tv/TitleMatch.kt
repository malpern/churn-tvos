package com.malpern.churn.tv

import java.text.Normalizer
import java.util.Locale

/**
 * How a typed title is compared with a real one. Churn's server (`title-match.ts`) and the Apple apps
 * (`TitleMatch.swift`) do the same: change all three, and the shared examples in their tests.
 */
object TitleMatch {
    private val numbers = mapOf(
        "one" to "1", "two" to "2", "three" to "3", "four" to "4", "five" to "5", "six" to "6", "seven" to "7", "eight" to "8",
        "nine" to "9", "ten" to "10", "eleven" to "11", "twelve" to "12",
        "se7en" to "7",
        "ii" to "2", "iii" to "3", "iv" to "4", "vi" to "6", "vii" to "7", "viii" to "8", "ix" to "9",
    )

    /** Numerals only after another word: "Rocky V", but "V for Vendetta". */
    private val laterNumbers = mapOf("v" to "5", "x" to "10")

    /** "Teh" is how people type "the". */
    private val smallWords = setOf("the", "teh", "a", "an", "and")
    private const val APOSTROPHES = "'’‘`´"

    /**
     * A title as words to compare: no accents, capitals, apostrophes or punctuation, and without
     * "the" and "and" (unless that is all there is).
     *
     * @property text as written, so half a word still begins it: "thr" and "Three".
     * @property same with "II" and "two" as 2, to tell when two words are the same.
     */
    data class Words(val text: List<String>, val same: List<String>) {
        /** One for every way to write a title. */
        val key get() = same.joinToString("")
        val isEmpty get() = text.isEmpty()
    }

    fun words(title: String): Words {
        val words = mutableListOf<String>()
        val word = StringBuilder()
        fun finish() {
            if (word.isNotEmpty()) words += word.toString()
            word.clear()
        }
        Normalizer.normalize(title, Normalizer.Form.NFKD).lowercase(Locale.ROOT).codePoints().forEach { letter ->
            when {
                Character.isLetter(letter) || isNumber(letter) -> word.appendCodePoint(letter)
                letter in 0x300..0x36F || letter < 0x10000 && letter.toChar() in APOSTROPHES -> Unit
                else -> finish()
            }
        }
        finish()
        val text = words.filterNot { it in smallWords }.ifEmpty { words }
        return Words(text, text.mapIndexed { index, it -> numbers[it] ?: laterNumbers[it].takeIf { index > 0 } ?: it })
    }

    private fun isNumber(letter: Int) = when (Character.getType(letter).toByte()) {
        Character.DECIMAL_DIGIT_NUMBER, Character.LETTER_NUMBER, Character.OTHER_NUMBER -> true
        else -> false
    }

    /** How well a query finds a title: 0 is the title itself, 1 its beginning, 2 anywhere in it. */
    fun rank(query: Words, title: Words): Int? {
        if (query.isEmpty || title.isEmpty) return null
        if (query.key == title.key) return 0
        // With or without the spaces: "spiderman" and "Spider-Man", "wall e" and "WALL·E".
        fun beginsAt(start: Int) = joined(query.text, title.text.drop(start)) || joined(query.same, title.same.drop(start))
        fun word(typed: Int, at: Int) = title.text[at].startsWith(query.text[typed]) || title.same[at] == query.same[typed]
        if (beginsAt(0) || (query.text.size == 1 && word(0, 0))) return 1
        if (title.text.indices.drop(1).any(::beginsAt)) return 2
        // Every word begins one of the title's, in any order.
        val left = title.text.indices.toMutableList()
        for (typed in query.text.indices.sortedByDescending { query.text[it].length }) {
            val found = left.indexOfFirst { word(typed, it) }
            if (found < 0) return null
            left.removeAt(found)
        }
        return 2
    }

    /** Short ones have to keep to one word: "the god" isn't "Go, Dog. Go!". */
    private fun joined(query: List<String>, title: List<String>): Boolean {
        val typed = query.joinToString("")
        return typed.length >= 4 && title.joinToString("").startsWith(typed)
    }

    /**
     * How many slips away a title is from what was typed, or null when it is something else. A missing,
     * extra, wrong or swapped letter is one slip. The last word may be unfinished. The first letter has
     * to be right.
     */
    fun slips(query: Words, title: Words): Int? {
        val typed = query.text.joinToString("")
        if (typed.length < 4 || title.isEmpty) return null
        // The spaces may be wrong as well: "brave hart".
        val joined = distance(typed, title.text.joinToString(""), allowed(typed.length), unfinished = false)
        return listOfNotNull(byWord(query, title), joined).minOrNull()
    }

    private fun byWord(query: Words, title: Words): Int? {
        var total = 0
        val left = title.text.indices.toMutableList()
        query.text.forEachIndexed { index, word ->
            var best = allowed(word.length) + 1
            var at: Int? = null
            left.forEachIndexed { position, candidate ->
                val slips = if (query.same[index] == title.same[candidate]) 0
                    else distance(word, title.text[candidate], best - 1, unfinished = index == query.text.lastIndex)
                if (slips != null && slips < best) {
                    best = slips
                    at = position
                }
            }
            left.removeAt(at ?: return null)
            total += best
        }
        return total
    }

    /** The slips a word of this length may have. Short words are too alike for any. */
    private fun allowed(length: Int) = if (length < 4) 0 else if (length < 8) 1 else 2

    private fun distance(typed: String, word: String, limit: Int, unfinished: Boolean): Int? {
        if (typed == word) return 0
        if (limit < 1 || typed.firstOrNull() != word.firstOrNull()) return null
        if (typed.length > word.length + limit || !unfinished && word.length > typed.length + limit) return null
        // Letters by letters, keeping the last two rows; two for swapped neighbours.
        val target = word.take(typed.length + limit)
        var before = IntArray(0)
        var previous = IntArray(target.length + 1) { it }
        for (row in 1..typed.length) {
            val current = IntArray(target.length + 1)
            current[0] = row
            for (column in 1..target.length) {
                val same = if (typed[row - 1] == target[column - 1]) 0 else 1
                var value = minOf(previous[column] + 1, current[column - 1] + 1, previous[column - 1] + same)
                if (row > 1 && column > 1 && typed[row - 1] == target[column - 2] && typed[row - 2] == target[column - 1]) {
                    value = minOf(value, before[column - 2] + 1)
                }
                current[column] = value
            }
            if (current.min() > limit) return null
            before = previous
            previous = current
        }
        val distance = if (unfinished) previous.min() else if (target.length == word.length) previous[target.length] else limit + 1
        return distance.takeIf { it <= limit }
    }
}
