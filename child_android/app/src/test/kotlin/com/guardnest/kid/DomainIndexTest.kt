package com.guardnest.kid

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream

class DomainIndexTest {

    private fun index(vararg domains: String, limit: Int = 1000): DomainIndex {
        val b = DomainIndex.Builder(limit)
        for (d in domains) b.add(d)
        return b.build()
    }

    @Test
    fun `finds listed domains and their subdomains only`() {
        val idx = index("bet365.com", "casino.example")
        assertTrue(idx.contains("bet365.com"))
        assertTrue(idx.containsSuffix("mobile.bet365.com"))
        assertTrue(idx.containsSuffix("casino.example"))
        assertFalse(idx.contains("bet365.co"))
        assertFalse(idx.containsSuffix("notbet365.com"))
        assertFalse(idx.containsSuffix("example"))
    }

    @Test
    fun `duplicates collapse and the cap holds`() {
        assertEquals(1, index("a.com", "a.com", "a.com").size)
        val capped = index("a.com", "b.com", "c.com", limit = 2)
        assertEquals(2, capped.size)
        assertTrue(capped.contains("a.com"))
        assertTrue(capped.contains("b.com"))
        assertFalse(capped.contains("c.com"))
    }

    @Test
    fun `round-trips through the on-disk format`() {
        val idx = index("x.org", "y.net", "z.io")
        val bytes = ByteArrayOutputStream().also { idx.writeTo(it) }.toByteArray()
        val back = DomainIndex.readFrom(ByteArrayInputStream(bytes))
        assertNotNull(back)
        assertEquals(3, back!!.size)
        assertTrue(back.contains("y.net"))
        assertFalse(back.contains("w.com"))
    }

    @Test
    fun `garbage and unsorted files are rejected`() {
        assertNull(DomainIndex.readFrom(ByteArrayInputStream(ByteArray(3))))
        assertNull(DomainIndex.readFrom(ByteArrayInputStream("not an index".toByteArray())))
        val good = ByteArrayOutputStream().also { index("a.com", "b.com").writeTo(it) }.toByteArray()
        // Swap the two hashes so the array is out of order.
        val swapped = good.copyOf()
        for (i in 0 until 8) {
            val t = swapped[8 + i]; swapped[8 + i] = swapped[16 + i]; swapped[16 + i] = t
        }
        assertNull(DomainIndex.readFrom(ByteArrayInputStream(swapped)))
    }

    @Test
    fun `the feed parser feeds hosts, plain and wildcard lines alike`() {
        val b = DomainIndex.Builder(100)
        CategoryFeed.parseLines(
            sequenceOf(
                "# comment",
                "! adblock comment",
                "0.0.0.0 evil.example  # trailing note",
                "127.0.0.1 localhost",
                "plain.example",
                "*.wild.example",
                "www.stripped.example",
                "",
                "nodots",
            ),
            b,
        )
        val idx = b.build()
        assertEquals(4, idx.size)
        assertTrue(idx.contains("evil.example"))
        assertTrue(idx.contains("plain.example"))
        assertTrue(idx.contains("wild.example"))
        assertTrue(idx.contains("stripped.example"))
        assertFalse(idx.contains("localhost"))
    }

    @Test
    fun `a dns query names the host in wire format`() {
        val q = FamilyDnsCheck.buildQuery("bet.example")!!
        assertEquals(0x01, q[2].toInt()) // RD
        assertEquals(1, q[5].toInt())    // QDCOUNT
        val name = q.copyOfRange(12, q.size - 4)
        assertEquals(3, name[0].toInt())
        assertEquals("bet", String(name, 1, 3))
        assertEquals(7, name[4].toInt())
        assertEquals("example", String(name, 5, 7))
        assertEquals(0, name[12].toInt())
        assertNull(FamilyDnsCheck.buildQuery("bad..host"))
    }
}
