package com.guardnest.kid

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The blocklist match is what actually keeps a site out of the browser, so the
 * subdomain/alias/`www.` cases are pinned here — an over-eager match would block
 * unrelated sites ("notexample.com" vs "example.com") and a lax one would let a
 * blocked site through via a subdomain.
 */
class WebFilterTest {

    @After
    fun reset() {
        WebFilter.updatePolicy(
            enabled = false,
            blockOtherBrowsers = false,
            categories = emptySet(),
            approvedBrowser = null,
            allowIncognito = false,
        )
        WebFilter.updateSites(emptySet())
        ContentFilter.allowedDomains = emptySet()
    }

    private fun enable(vararg sites: String) {
        WebFilter.updatePolicy(
            enabled = true,
            blockOtherBrowsers = false,
            categories = emptySet(),
            approvedBrowser = null,
        )
        WebFilter.updateSites(sites.toSet())
    }

    @Test
    fun `trusted domains override explicit site blocks but not similar names`() {
        enable("example.org", "notexample.org")
        ContentFilter.allowedDomains = setOf("https://www.example.org/path")
        assertFalse(WebFilter.isBlocked("example.org"))
        assertFalse(WebFilter.isBlocked("news.example.org"))
        assertTrue(WebFilter.isBlocked("notexample.org"))
        assertFalse(ContentFilter.isAllowedDomain("example.org.attacker.net"))
        ContentFilter.allowedDomains = emptySet()
        assertTrue(WebFilter.isBlocked("example.org"))
    }

    @Test
    fun `explicit parent website blocks remain when automatic Safe Browsing is off`() {
        WebFilter.updateSites(setOf("example.com"))
        assertTrue(WebFilter.isBlocked("example.com"))
        assertFalse(WebFilter.isBlocked("unlisted.example"))
    }

    @Test
    fun `exact and subdomain matches are blocked`() {
        enable("example.com")
        assertTrue(WebFilter.isBlocked("example.com"))
        assertTrue(WebFilter.isBlocked("www.example.com"))
        assertTrue(WebFilter.isBlocked("news.example.com"))
        assertTrue(WebFilter.isBlocked("EXAMPLE.COM"))
    }

    @Test
    fun `similarly named sites are not blocked`() {
        enable("example.com")
        assertFalse(WebFilter.isBlocked("notexample.com"))
        assertFalse(WebFilter.isBlocked("example.com.evil.net"))
        assertFalse(WebFilter.isBlocked(""))
    }

    @Test
    fun `blocking youtube com also blocks the youtu be alias`() {
        enable("youtube.com")
        assertTrue(WebFilter.isBlocked("youtu.be"))
    }

    @Test
    fun `youtube website is recognised regardless of the blocklist`() {
        assertTrue(WebFilter.isYoutubeWeb("www.youtube.com"))
        assertTrue(WebFilter.isYoutubeWeb("m.youtube.com"))
        assertTrue(WebFilter.isYoutubeWeb("youtu.be"))
        assertTrue(WebFilter.isYoutubeWeb("youtubekids.com"))
        assertFalse(WebFilter.isYoutubeWeb("youtubeclone.com"))
    }

    @Test
    fun `search engines are recognised for the content-scan skip`() {
        assertTrue(WebFilter.isSearchEngine("www.google.com"))
        assertTrue(WebFilter.isSearchEngine("google.co.in"))
        assertTrue(WebFilter.isSearchEngine("duckduckgo.com"))
        assertTrue(WebFilter.isSearchEngine("yandex.ru"))
        assertTrue(WebFilter.isSearchEngine("images.google.com.au"))
        assertFalse(WebFilter.isSearchEngine("example.com"))
    }

    @Test
    fun `a look-alike hostname does not earn the search-engine exemption`() {
        assertFalse(WebFilter.isSearchEngine("google.example.net"))
        assertFalse(WebFilter.isSearchEngine("bad.google.fake.net"))
        assertFalse(WebFilter.isSearchEngine("notgoogle.com"))
        assertFalse(WebFilter.isSearchEngine("google.com.evil.io"))
        assertFalse(WebFilter.isSearchEngine("yandex.example.org"))
        assertFalse(WebFilter.isSearchEngine("mybing.com"))
    }

    @Test
    fun `Chrome-only browser access is independent of website filtering`() {
        assertTrue(WebFilter.shouldLockOtherBrowsers())

        WebFilter.updatePolicy(
            enabled = false,
            blockOtherBrowsers = true,
            categories = emptySet(),
        )
        assertTrue(WebFilter.shouldLockOtherBrowsers())

        WebFilter.updatePolicy(
            enabled = true,
            blockOtherBrowsers = false,
            categories = emptySet(),
        )
        assertTrue(WebFilter.shouldLockOtherBrowsers())
    }

    @Test
    fun `legacy approved browser settings cannot replace Chrome`() {
        assertEquals(WebFilter.DEFAULT_BROWSER, WebFilter.effectiveApprovedBrowser())

        WebFilter.updatePolicy(
            enabled = true,
            blockOtherBrowsers = true,
            categories = emptySet(),
            approvedBrowser = "   ",
        )
        assertEquals(WebFilter.DEFAULT_BROWSER, WebFilter.effectiveApprovedBrowser())

        WebFilter.updatePolicy(
            enabled = true,
            blockOtherBrowsers = true,
            categories = emptySet(),
            approvedBrowser = "org.mozilla.firefox",
        )
        assertEquals(WebFilter.DEFAULT_BROWSER, WebFilter.effectiveApprovedBrowser())
    }

    // The site admin's "allow incognito" switch reached only
    // DeviceLockdown.setIncognitoAllowed, which is a Device Owner API and does
    // nothing on a phone we do not own. The on-screen guard never saw it, so
    // private browsing stayed blocked however the switch was set.
    @Test
    fun `the incognito setting reaches the policy`() {
        assertFalse(WebFilter.allowIncognito)

        WebFilter.updatePolicy(
            enabled = true,
            blockOtherBrowsers = false,
            categories = emptySet(),
            allowIncognito = true,
        )
        assertTrue(WebFilter.allowIncognito)

        WebFilter.updateSites(setOf("example.com"))
        assertTrue(WebFilter.allowIncognito)
    }

    @Test
    fun `updating sites keeps the rest of the policy`() {
        enable("example.com")
        WebFilter.updateSites(setOf("other.com"))
        assertTrue(WebFilter.enabled)
        assertTrue(WebFilter.isBlocked("other.com"))
        assertFalse(WebFilter.isBlocked("example.com"))
    }

    @Test
    fun `package identity lists agree with themselves`() {
        assertTrue(Pkgs.isBrowser(WebFilter.DEFAULT_BROWSER))
        assertTrue(Pkgs.isYoutube("com.google.android.youtube"))
        assertFalse(Pkgs.isBrowser("com.guardnest.kid"))
        assertFalse(Pkgs.isYoutube("com.guardnest.kid"))
    }
}
