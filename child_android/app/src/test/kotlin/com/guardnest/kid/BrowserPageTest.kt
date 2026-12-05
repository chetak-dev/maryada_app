package com.guardnest.kid

import org.junit.Assert.*
import org.junit.Test
import java.util.Locale

class BrowserPageTest {
    private val chrome = "com.android.chrome"
    private fun page(address: String, pkg: String = chrome, window: Int = 1) =
        BrowserPage(pkg, window, WebAddress.parse(address)!!)

    @Test
    fun `email addresses and mail links never become website hosts`() {
        assertNull(WebAddress.parse("abcdef@gmail.com"))
        assertNull(WebAddress.parse("mailto:abcdef@gmail.com"))
        assertNull(WebAddress.parse("Contact abcdef@gmail.com"))
    }

    @Test
    fun `late OCR from another page cannot block the current page`() {
        val session = BrowserPageSession()
        val capture = session.observe(page("first.example/betting"))!!
        assertFalse(session.isCurrent(capture, page("iskconbhadrak.in/")))
    }

    @Test
    fun `same host but a different article invalidates old content`() {
        val session = BrowserPageSession()
        val capture = session.observe(page("reference.example/article-one"))!!
        assertFalse(session.isCurrent(capture, page("reference.example/article-two")))
    }

    @Test
    fun `leaving and returning cannot reuse the previous visit's screenshot`() {
        val session = BrowserPageSession()
        val original = page("example.org/")
        val capture = session.observe(original)!!
        session.observe(page("other.example/"))
        session.observe(original)
        assertFalse(session.isCurrent(capture, original))
    }

    @Test
    fun `keyboard lock screen and stopped service invalidate outstanding results`() {
        val session = BrowserPageSession()
        val current = page("example.org/")
        val capture = session.observe(current)!!
        assertFalse(session.isCurrent(capture, null))
        session.observe(current)
        assertFalse(session.isCurrent(capture, current))
        val next = session.observe(current)!!
        session.invalidate()
        assertFalse(session.isCurrent(next, current))
    }

    @Test
    fun `switching browser or window invalidates an asynchronous verdict`() {
        val session = BrowserPageSession()
        val capture = session.observe(page("example.org/"))!!
        assertFalse(session.isCurrent(capture, page("example.org/", pkg = "com.sec.android.app.sbrowser")))
        val next = session.observe(page("example.org/"))!!
        assertFalse(session.isCurrent(next, page("example.org/", window = 2)))
    }

    @Test
    fun `stable page still accepts a valid result`() {
        val session = BrowserPageSession()
        val current = page("https://example.org/page?q=value")
        val capture = session.observe(current)!!
        assertTrue(session.isCurrent(capture, current))
    }

    @Test
    fun `real toolbar fields qualify but links and page inputs do not`() {
        assertTrue(BrowserNodePolicy.isAddressField(chrome, chrome, true, false, true, false))
        assertTrue(BrowserNodePolicy.isAddressField(chrome, chrome, true, false, false, true))
        assertFalse(BrowserNodePolicy.isAddressField(chrome, chrome, true, true, false, false))
        assertFalse(BrowserNodePolicy.isAddressField(chrome, chrome, true, true, true, true))
        assertFalse(BrowserNodePolicy.isAddressField(chrome, "keyboard.example", true, false, true, true))
        assertFalse(BrowserNodePolicy.isAddressField(chrome, chrome, false, false, true, false))
    }

    @Test
    fun `the active tab wins over conflicting background addresses`() {
        val active = 1 to WebAddress.parse("iskconbhadrak.in")!!
        val other = 2 to WebAddress.parse("other.example")!!
        assertEquals(active, BrowserNodePolicy.selectAddress(1, 2, listOf(other, active)))
        assertEquals(other, BrowserNodePolicy.selectAddress(3, 2, listOf(active, other)))
        assertNull(BrowserNodePolicy.selectAddress(3, null, listOf(active, other)))
    }

    @Test
    fun `a separate toolbar window is usable when its address is unambiguous`() {
        val toolbar = 2 to WebAddress.parse("example.org")!!
        assertEquals(toolbar, BrowserNodePolicy.selectAddress(1, null, listOf(toolbar)))
    }

    @Test
    fun `addresses preserve the real hostname path and query`() {
        val parsed = WebAddress.parse("https://WWW.iskconbhadrak.in/events?day=1")!!
        assertEquals("www.iskconbhadrak.in", parsed.host)
        assertEquals("www.iskconbhadrak.in/events?day=1", parsed.key)
        assertNull(WebAddress.parse("a sentence mentioning example.com"))
        assertNull(WebAddress.parse("javascript:example.com"))
        assertNull(WebAddress.parse("file:///example.com"))
        assertEquals("real.example", WebAddress.parse("https://display.example@real.example/")?.host)
    }

    @Test
    fun `host normalization does not depend on the phone language`() {
        val saved = Locale.getDefault()
        try {
            Locale.setDefault(Locale.forLanguageTag("tr-TR"))
            assertEquals("iskconbhadrak.in", WebAddress.parse("https://ISKCONBHADRAK.IN/")?.host)
        } finally {
            Locale.setDefault(saved)
        }
    }
}