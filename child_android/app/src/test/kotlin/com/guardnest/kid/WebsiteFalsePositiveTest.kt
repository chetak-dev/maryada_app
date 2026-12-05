package com.guardnest.kid

import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class WebsiteFalsePositiveTest {
    @After
    fun reset() {
        ContentFilter.parentKeywords = emptySet()
        ContentFilter.backendKeywords = emptySet()
        ContentFilter.allowedDomains = emptySet()
    }

    @Test
    fun `a keyword inside an ordinary word does not block a page`() {
        ContentFilter.backendKeywords = setOf("ass")
        assertNull(ContentFilter.match("our class has a new assignment"))
    }

    @Test
    fun `devotional language and healthcare are not drug content`() {
        assertNull(ContentFilter.match("devotees discuss spiritual ecstasy and healthcare services"))
    }

    @Test
    fun `a short recovery notice is not an advertisement`() {
        assertNull(ContentFilter.match("addiction recovery counselling for alcohol and tobacco"))
    }

    @Test
    fun `ordinary words containing a brand are not blocked domains`() {
        assertNull(ContentFilter.matchHost("bumblebeeconservation.org"))
        assertNull(ContentFilter.matchHost("tinderboxworkshop.org"))
        assertNull(ContentFilter.matchHost("fairplayeducation.org"))
    }

    @Test
    fun `a missing domain is not proof of a content block`() {
        val nxdomain = byteArrayOf(0x12, 0x34, 0x81.toByte(), 0x83.toByte(), 0, 0, 0, 0, 0, 0, 0, 0)
        assertFalse(FamilyDns.isFilteredReply(nxdomain))
    }

    @Test
    fun `overlapping weak phrases are not independent evidence`() {
        assertNull(ContentFilter.match(
            "this article mentions an online casino in passing and continues with " +
                "a discussion of the local economy for residents in the area"
        ))
    }

    @Test
    fun `independent words from unrelated subjects do not add into one verdict`() {
        assertNull(ContentFilter.match(
            "the city has a casino near the river and one restaurant includes " +
                "beer on its list of refreshments available to guests each evening"
        ))
    }

    @Test
    fun `real domain rules and numbered mirrors still match`() {
        assertNotNull(ContentFilter.matchHost("bet365.com"))
        assertNotNull(ContentFilter.matchHost("1xbet123.example"))
        assertNotNull(ContentFilter.matchHost("mobile.parimatch.com"))
        assertNull(ContentFilter.matchHost("iskconbhadrak.in"))
    }

    @Test
    fun `explicit whole keywords still apply regardless of fragment size`() {
        ContentFilter.backendKeywords = setOf("casino")
        assertEquals("casino", ContentFilter.match("casino"))
        assertNull(ContentFilter.match("casinology class"))
    }

    @Test
    fun `whole word matcher preserves configured order and handles boundaries`() {
        val matcher = KeywordMatcher(listOf("casino", "poker"))
        assertEquals("casino", matcher.firstMatch("poker before casino", wholeWords = true))
        assertNull(matcher.firstMatch("casinology pokering", wholeWords = true))
        assertEquals("poker", matcher.firstMatch("(poker)", wholeWords = true))
        assertEquals("casino", matcher.firstMatch("casino!", wholeWords = true))
    }
}