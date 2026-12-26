package com.malpern.churn.tv

/** Churn's answer to a search. */
data class SearchAnswer(
    val query: String,
    val foundAnything: Boolean = false,
    val didYouMean: String? = null,
    val completions: List<String> = emptyList(),
    /** Set when the search was somebody's name. */
    val person: Person? = null,
) {
    /** Someone, and what they were in or made that is in the library. */
    data class Person(val name: String, val films: List<LibraryItem>)
}

/** The library with its titles ready to compare, as that is done again for every letter typed. */
class LibraryTitles(val items: List<LibraryItem>) {
    val words = items.map { TitleMatch.words(it.name) }
}

/** What Search shows, in the same order as the Apple apps. Only the library, as nothing else can be played here. */
class SearchMatches(query: String, library: LibraryTitles, answer: SearchAnswer?) {
    private val typed = TitleMatch.words(query)

    /** Titles that fit, the closest fit first. */
    val inLibrary = inOrder(library) { TitleMatch.rank(typed, it) }
    val person = answer?.person

    /** Titles a typing slip away, when nothing fits. Until Churn answers, a real title could look like a slip. */
    val closest = if (answer != null && inLibrary.isEmpty() && person == null && (answer.didYouMean != null || !answer.foundAnything)) {
        inOrder(library) { TitleMatch.slips(typed, it) }
    } else emptyList()

    /** What to offer instead, unless [closest] already shows it. */
    val didYouMean = answer?.didYouMean?.takeUnless { meant -> closest.any { TitleMatch.words(it.name).key == TitleMatch.words(meant).key } }

    /** How the search could be finished, for a keyboard that is slow to use: the library's titles, then well-known ones. */
    val suggestions: List<String> = if (typed.isEmpty) emptyList() else {
        val seen = mutableSetOf(typed.key)
        (inLibrary.take(5).map { it.name } + answer?.completions.orEmpty()).filter { seen.add(TitleMatch.words(it).key) }.take(8)
    }

    /** Nothing here can be played. */
    val isEmpty = inLibrary.isEmpty() && closest.isEmpty() && person?.films.isNullOrEmpty()

    /** Lowest first; titles that fit equally well stay as the library has them. */
    private fun inOrder(library: LibraryTitles, order: (TitleMatch.Words) -> Int?): List<LibraryItem> =
        library.items.zip(library.words).mapNotNull { (item, words) -> order(words)?.let { item to it } }.sortedBy { it.second }.map { it.first }
}
