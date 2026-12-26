package com.malpern.churn.tv

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** TitleMatchTests.swift and the server's search-help.test.ts have the same examples; keep them the same. */
class TitleMatchTest {
    private fun rank(query: String, title: String) = TitleMatch.rank(TitleMatch.words(query), TitleMatch.words(title))
    private fun slips(query: String, title: String) = TitleMatch.slips(TitleMatch.words(query), TitleMatch.words(title))

    @Test fun finds() = listOf(
        "spiderman" to "Spider-Man: Homecoming", "spider man" to "Spider-Man", "walle" to "WALL·E", "wall-e" to "WALL·E",
        "schindlers list" to "Schindler’s List", "rocky 2" to "Rocky II", "rocky two" to "Rocky II", "rocky ii" to "Rocky II",
        "rocky 5" to "Rocky V", "oceans 11" to "Ocean's Eleven", "godfather" to "The Godfather",
        "the lord of rings" to "The Lord of the Rings", "fast & furious" to "Fast and Furious",
        "lord of teh rings" to "The Lord of the Rings", "samurai seven" to "Seven Samurai", "amelie" to "Amélie",
        "seven" to "Se7en", "the" to "The The", "M" to "M", "ali" to "Alien", "七人" to "七人の侍",
        "thr" to "Three Billboards Outside Ebbing, Missouri", "te" to "Ten Things I Hate About You", "ten" to "Tenet",
        "sev" to "Seven", "on" to "One Flew Over the Cuckoo's Nest", "ocean's ele" to "Ocean's Eleven", "rocky i" to "Rocky II",
        "twelve monk" to "12 Monkeys", "3 bill" to "Three Billboards",
    ).forEach { (query, title) -> assertNotNull("$query: $title", rank(query, title)) }

    @Test fun `doesn't find`() = listOf(
        "heat" to "The Atom", "paddington 3" to "Paddington 2", "" to "Heat", "the god" to "Go, Dog. Go!", "one" to "1917", "rocky 2" to "Rocky III",
    ).forEach { (query, title) -> assertNull("$query: $title", rank(query, title)) }

    @Test fun `the title itself is first`() =
        assertEquals(listOf(0, 1, 2), listOf(rank("it", "It"), rank("it", "It Follows"), rank("follows", "It Follows")))

    @Test fun `is close`() = listOf(
        Triple("padington", "Paddington 2", 1), Triple("incepton", "Inception", 1), Triple("shawshenk", "The Shawshank Redemption", 1),
        Triple("brakeing bad", "Breaking Bad", 2), Triple("dunkrik", "Dunkirk", 1), Triple("brave hart", "Braveheart", 1),
    ).forEach { (query, title, expected) -> assertEquals("$query: $title", expected, slips(query, title)) }

    @Test fun `isn't close`() = listOf("dun" to "Dan", "heat" to "Meat", "incepton" to "Interception Point", "my home movies" to "Home Alone")
        .forEach { (query, title) -> assertNull("$query: $title", slips(query, title)) }

    private fun library(vararg names: String) = LibraryTitles(names.map { LibraryItem(it, it, true, null, null) })

    @Test fun `a typo shows the library's own title instead of asking`() {
        val found = SearchMatches("padington", library("Paddington 2", "Paddington", "Heat"), SearchAnswer("padington", didYouMean = "Paddington"))
        assertTrue(found.inLibrary.isEmpty())
        assertEquals(listOf("Paddington 2", "Paddington"), found.closest.map { it.name })
        assertNull(found.didYouMean)
    }

    @Test fun `a typo for something else asks`() {
        val found = SearchMatches("incepton", library("Heat"), SearchAnswer("incepton", didYouMean = "Inception"))
        assertEquals("Inception", found.didYouMean)
        assertTrue(found.closest.isEmpty() && found.isEmpty && found.suggestions.isEmpty())
    }

    @Test fun `nothing is called close before Churn answers`() =
        assertTrue(SearchMatches("padington", library("Paddington"), null).isEmpty)

    @Test fun `suggestions are the library's, then well-known ones, once each`() {
        val answer = SearchAnswer("padd", completions = listOf("Paddington", "Paddington 2", "Padd"))
        assertEquals(listOf("Paddington 2", "Paddington"), SearchMatches("padd", library("Paddington 2"), answer).suggestions)
    }

    @Test fun `the best fit in the library is first`() = assertEquals(
        listOf("It", "It Follows", "Of Its Time"), SearchMatches("it", library("Of Its Time", "It Follows", "It"), null).inLibrary.map { it.name })
}
