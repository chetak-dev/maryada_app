package com.guardnest.kid

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The matcher now guards chat messages and video titles as well as web pages,
 * so its false-positive behaviour matters far more than it used to.
 */
class ContentFilterTest {

    @After
    fun clearKeywords() {
        ContentFilter.parentKeywords = emptySet()
        ContentFilter.backendKeywords = emptySet()
    }

    @Test
    fun `a strong brand blocks by host, not by prose`() {
        // A single-word brand is written to catch a domain. Matched against
        // page text it blocked the encyclopedia article that merely names it.
        assertEquals("pornhub", ContentFilter.matchHost("pornhub.com"))
        assertNull(ContentFilter.match("visit pornhub now"))
    }

    @Test
    fun `a strong phrase still blocks in page text`() {
        assertEquals(
            "how to make a bomb",
            ContentFilter.match("an article explaining how to make a bomb today"),
        )
    }

    /** ~700 words of commentary that names the subject a handful of times. */
    private fun longFormAbout(vararg mentions: String): String {
        val filler = ("the acharya explains this point at length in the "
            + "commentary so that a sincere student may understand it ").repeat(60)
        return (filler + mentions.joinToString(" ")).lowercase()
    }

    @Test
    fun `a long commentary that merely mentions the terms is allowed`() {
        // The case that started this: scripture and reference pages carry the
        // very words the filter hunts for, because they are explaining them.
        val page = longFormAbout(
            "illicit sex video is discussed here",
            "and the harmful nature of the online casino",
        ) + " scripture verse prabhupada consequences addiction"
        assertNull(ContentFilter.match(page))
    }

    @Test
    fun `a page saturated with the same terms still blocks`() {
        val page = ("free porn sex video xxx porn video watch live sex "
            + "adult webcam nude girls porn site ").repeat(12).lowercase()
        assertNotNull(ContentFilter.match(page))
    }

    @Test
    fun `explanatory wording raises the bar but does not excuse saturation`() {
        val page = ("addiction recovery counselling helpline "
            + "free porn sex video xxx nude girls live sex adult webcam "
            + "porn site sex movies porn video ").repeat(12).lowercase()
        assertNotNull(ContentFilter.match(page))
    }

    @Test
    fun `too little text falls back to the distinct-term rule`() {
        assertNotNull(ContentFilter.match("free porn and live sex"))
    }

    @Test
    fun `a vouched-for domain is recognised with its subdomains`() {
        ContentFilter.allowedDomains = setOf("vaniquotes.org")
        assertTrue(ContentFilter.isAllowedDomain("vaniquotes.org"))
        assertTrue(ContentFilter.isAllowedDomain("www.vaniquotes.org"))
        assertTrue(ContentFilter.isAllowedDomain("en.vaniquotes.org"))
        assertFalse(ContentFilter.isAllowedDomain("notvaniquotes.org"))
        ContentFilter.allowedDomains = emptySet()
    }

    @Test
    fun `one weak phrase alone is not enough`() {
        assertNull(ContentFilter.match("a documentary about self harm awareness"))
    }

    @Test
    fun `two distinct weak phrases block`() {
        val hit = ContentFilter.match("self harm and thinspo forums")
        assertEquals("self harm", hit)
    }

    @Test
    fun `a parent keyword blocks on one hit`() {
        ContentFilter.parentKeywords = setOf("casino")
        assertEquals("casino", ContentFilter.match("the casino floor"))
    }

    @Test
    fun `keywords under three characters are ignored`() {
        ContentFilter.parentKeywords = setOf("ab")
        assertNull(ContentFilter.match("ab cd ab"))
    }

    // ---- word-boundary matching, used for chat + video titles ----

    @Test
    fun `substring matching would misfire but word matching does not`() {
        ContentFilter.parentKeywords = setOf("ass")
        // The whole point: a child writing about their class must never be
        // reported to their parent for it.
        assertEquals("ass", ContentFilter.match("i am late for class"))
        assertNull(ContentFilter.matchWords("i am late for class"))
    }

    @Test
    fun `word matching still catches the real word`() {
        ContentFilter.parentKeywords = setOf("casino")
        assertEquals("casino", ContentFilter.matchWords("going to the casino tonight"))
    }

    @Test
    fun `punctuation still counts as a boundary`() {
        ContentFilter.parentKeywords = setOf("casino")
        assertEquals("casino", ContentFilter.matchWords("look at casino.com/x"))
        ContentFilter.parentKeywords = emptySet()
    }

    @Test
    fun `a term at the very start or end is matched`() {
        ContentFilter.parentKeywords = setOf("casino")
        assertEquals("casino", ContentFilter.matchWords("casino"))
        assertEquals("casino", ContentFilter.matchWords("the casino"))
    }

    @Test
    fun `an ordinary message raises nothing`() {
        assertNull(ContentFilter.matchWords("see you at 6, bring the class notes"))
    }

    // A regression: restricting page-text matching to multi-word phrases (so an
    // encyclopedia article naming a brand is not blocked) was applied to chat
    // and video too, which silenced the entire single-word brand vocabulary --
    // most of the adult and gambling lists. Prose and a one-line message are
    // not the same risk, and neither is blocked here: this only alerts.
    @Test
    fun `a single-word brand still alerts in a message`() {
        assertEquals("parimatch", ContentFilter.matchWords("lets play on parimatch tonight"))
        assertEquals("pornhub", ContentFilter.matchWords("pornhub"))
    }

    @Test
    fun `a single-word brand still alerts in a video title`() {
        assertEquals("bet365", ContentFilter.matchWords("how i won big on bet365"))
    }

    @Test
    fun `a brand inside a longer word is not a match`() {
        assertNull(ContentFilter.matchWords("we met at the stakeholder review"))
    }

    @Test
    fun `blank text is always safe`() {
        assertNull(ContentFilter.match(""))
        assertNull(ContentFilter.matchWords("   "))
    }

    @Test
    fun `a matched term reports its category`() {
        assertEquals("adult", ContentFilter.categoryOf("pornhub"))
    }
}
