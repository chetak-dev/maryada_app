package com.guardnest.kid

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class KeywordMatcherTest {

    /** The behaviour the matcher replaces: list order decides, not position. */
    private fun reference(terms: List<String>, text: String): String? =
        terms.firstOrNull { text.contains(it) }

    @Test
    fun `agrees with the list-order contains loop`() {
        val terms = listOf("casino", "bet now", "free spins", "poker", "ab")
        val m = KeywordMatcher(terms)
        val samples = listOf(
            "",
            "nothing here",
            "play poker tonight",
            "poker first, then casino later",   // list order wins over position
            "xxab",
            "free spins and bet now",
            "casinocasino",
            "a b c",
        )
        for (s in samples) {
            assertEquals(s, reference(terms, s), m.firstMatch(s))
        }
    }

    @Test
    fun `empty inputs match nothing`() {
        assertNull(KeywordMatcher(emptyList()).firstMatch("casino"))
        assertNull(KeywordMatcher(listOf("casino")).firstMatch(""))
        assertNull(KeywordMatcher(listOf("")).firstMatch("anything"))
    }

    @Test
    fun `a term at the very end of the text is still found`() {
        assertEquals("poker", KeywordMatcher(listOf("poker")).firstMatch("late night poker"))
    }
}
