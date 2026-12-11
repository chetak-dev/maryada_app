package com.guardnest.kid

import org.junit.Assert.*
import org.junit.Test

class RelaxationsTest {
    private val now = 1_000_000L
    private val firefox = "org.mozilla.firefox"

    @Test
    fun `settings without an end time stay on until turned off`() {
        val policy = RawWebPolicy(
            safeBrowsingEnabled = false, youtubeInBrowserAllowed = true, allowIncognito = true,
            otherBrowsersBlocked = false, allowedBrowsers = setOf(firefox),
        ).effective(now)
        assertFalse(policy.safeBrowsingEnabled)
        assertTrue(policy.youtubeInBrowserAllowed)
        assertTrue(policy.allowIncognito)
        assertFalse(policy.browsers.blockUnlisted)
        assertFalse(policy.browsers.blocks(firefox))
    }

    @Test
    fun `timed settings fall back to the safe value once they end`() {
        val raw = RawWebPolicy(
            safeBrowsingEnabled = false, youtubeInBrowserAllowed = true, allowIncognito = true,
            otherBrowsersBlocked = false, allowedBrowsers = setOf(firefox),
            expiresAt = mapOf(
                Relaxations.SAFE_BROWSING_OFF to now + 10, Relaxations.YOUTUBE_IN_BROWSER to now + 10,
                Relaxations.INCOGNITO to now + 10, Relaxations.NEW_BROWSERS to now + 10,
                Relaxations.browser(firefox) to now + 10,
            ),
        )
        assertEquals(raw.copy(expiresAt = emptyMap()).effective(now), raw.effective(now + 9))
        val ended = raw.effective(now + 10)
        assertTrue(ended.safeBrowsingEnabled)
        assertFalse(ended.youtubeInBrowserAllowed)
        assertFalse(ended.allowIncognito)
        assertTrue(ended.browsers.blockUnlisted)
        assertTrue(ended.browsers.blocks(firefox))
        assertFalse(ended.browsers.blocks(WebFilter.DEFAULT_BROWSER))
    }

    @Test
    fun `an end time on a safe value changes nothing`() {
        val raw = RawWebPolicy(expiresAt = mapOf(Relaxations.SAFE_BROWSING_OFF to now - 1))
        assertTrue(raw.effective(now).safeBrowsingEnabled)
        assertFalse(raw.effective(now).youtubeInBrowserAllowed)
    }

    @Test
    fun `blocking a browser never expires`() {
        val raw = RawWebPolicy(blockedBrowsers = setOf(WebFilter.DEFAULT_BROWSER),
            expiresAt = mapOf(Relaxations.browser(WebFilter.DEFAULT_BROWSER) to now - 1))
        assertTrue(raw.effective(now).browsers.blocks(WebFilter.DEFAULT_BROWSER))
    }

    @Test
    fun `winding the clock back cannot keep a timed setting alive`() {
        assertEquals(500L, TrustedClock.next(wall = 500, elapsed = 10, lastWall = -1, lastElapsed = 0))
        // Clock set back an hour while the phone stays on: time keeps moving from the last reading.
        assertEquals(1_060L, TrustedClock.next(wall = 100, elapsed = 70, lastWall = 1_000, lastElapsed = 10))
        // After a reboot the monotonic clock restarts; the last reading is still a floor.
        assertEquals(1_000L, TrustedClock.next(wall = 100, elapsed = 5, lastWall = 1_000, lastElapsed = 10))
        assertEquals(5_000L, TrustedClock.next(wall = 5_000, elapsed = 70, lastWall = 1_000, lastElapsed = 10))
    }

    @Test
    fun `an ended child exception stops lifting the family block`() {
        val rules = ExplicitAppRulesSnapshot("family", "child")
            .withFamilySnapshot(setOf("com.instagram.android", "com.whatsapp"), confirmed = true)
            .withChildSnapshot(emptySet(), confirmed = true,
                allowed = setOf("com.instagram.android", "com.whatsapp"))
        assertEquals(emptySet<String>(), rules.blocked)
        val ended = rules.withoutAllowed(setOf("com.instagram.android"))
        assertEquals(setOf("com.instagram.android"), ended.blocked)
        assertSame(rules, rules.withoutAllowed(emptySet()))
    }
}
