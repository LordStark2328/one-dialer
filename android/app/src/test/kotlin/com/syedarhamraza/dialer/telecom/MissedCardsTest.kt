package com.syedarhamraza.dialer.telecom

import org.junit.Assert.assertEquals
import org.junit.Test

class MissedCardsTest {
    @Test
    fun eachCallGetsItsOwnCardOldestFirst() {
        assertEquals(listOf(7L, 8L, 9L) to emptyList<String?>(), missedCards(listOf(9, 8, 7), emptyList()))
    }

    /** Telecom asks again after every call: cards already up stay as they are, without a second sound. */
    @Test
    fun onlyTheNewCallIsPosted() {
        assertEquals(listOf(9L) to emptyList<String?>(), missedCards(listOf(9, 8, 7), listOf("8", "7")))
    }

    /** Seen, deleted, or moved to the vault; and the one card without a tag that older versions left. */
    @Test
    fun cardsForCallsNoLongerUnseenGo() {
        assertEquals(emptyList<Long>() to listOf("7", null), missedCards(listOf(8), listOf("8", "7", null)))
        assertEquals(emptyList<Long>() to listOf("8"), missedCards(emptyList(), listOf("8")))
    }

    @Test
    fun theNewestTwentyAreKept() {
        val unseen = (30L downTo 1L).toList()
        val (new, gone) = missedCards(unseen, listOf("10", "11"))
        assertEquals((12L..30L).toList(), new)
        assertEquals(listOf("10"), gone)
    }
}
