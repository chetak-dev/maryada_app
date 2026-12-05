package com.guardnest.kid

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class FamilyDnsCheckTest {
    private val host = "iskconbhadrak.in"

    private fun verdict(
        primary: FamilyDns.Answer,
        plain: FamilyDns.Answer,
        secondary: FamilyDns.Answer,
    ) = FamilyDnsCheck.resolve(host) { _, servers ->
        when (servers) {
            FamilyDns.CLOUDFLARE_FAMILY -> primary
            FamilyDns.UNFILTERED -> plain
            FamilyDns.CLEANBROWSING_FAMILY -> secondary
            else -> error("Unexpected resolver")
        }
    }

    @Test
    fun `missing domains stay unknown even if both family resolvers return nxdomain`() {
        assertEquals(FamilyDnsCheck.Verdict.UNKNOWN, verdict(
            FamilyDns.Answer.NAME_NOT_FOUND, FamilyDns.Answer.NAME_NOT_FOUND, FamilyDns.Answer.NAME_NOT_FOUND,
        ))
    }

    @Test
    fun `blocking requires a working ordinary lookup and independent agreement`() {
        for (negative in listOf(FamilyDns.Answer.NAME_NOT_FOUND, FamilyDns.Answer.SINKHOLE)) {
            assertEquals(FamilyDnsCheck.Verdict.REFUSED, verdict(
                negative, FamilyDns.Answer.RESOLVED, negative,
            ))
        }
    }

    @Test
    fun `one provider disagreeing cannot label a usable site as harmful`() {
        assertEquals(FamilyDnsCheck.Verdict.UNKNOWN, verdict(
            FamilyDns.Answer.SINKHOLE, FamilyDns.Answer.RESOLVED, FamilyDns.Answer.RESOLVED,
        ))
        assertEquals(FamilyDnsCheck.Verdict.ALLOWED, verdict(
            FamilyDns.Answer.RESOLVED, FamilyDns.Answer.RESOLVED, FamilyDns.Answer.NAME_NOT_FOUND,
        ))
    }

    @Test
    fun `timeouts captive networks and server errors are not content evidence`() {
        for (answer in listOf(FamilyDns.Answer.UNKNOWN, FamilyDns.Answer.SINKHOLE, FamilyDns.Answer.NAME_NOT_FOUND)) {
            assertEquals(FamilyDnsCheck.Verdict.UNKNOWN, verdict(
                FamilyDns.Answer.SINKHOLE, answer, FamilyDns.Answer.SINKHOLE,
            ))
        }
        assertEquals(FamilyDnsCheck.Verdict.UNKNOWN, verdict(
            FamilyDns.Answer.UNKNOWN, FamilyDns.Answer.RESOLVED, FamilyDns.Answer.SINKHOLE,
        ))
    }

    private fun packet(query: ByteArray, rcode: Int = 0, ip: List<Int>? = null): ByteArray {
        val response = query.copyOf().apply {
            this[2] = 0x81.toByte()
            this[3] = (0x80 or rcode).toByte()
            this[7] = if (ip == null) 0 else 1
        }
        return if (ip == null) response else response + byteArrayOf(
            0xC0.toByte(), 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4,
        ) + ip.map { it.toByte() }.toByteArray()
    }

    @Test
    fun `valid answers distinguish address sinkhole nonexistent and no-data`() {
        val q = FamilyDnsCheck.buildQuery(host)!!
        assertEquals(FamilyDns.Answer.RESOLVED, FamilyDns.classifyReply(q, packet(q, ip = listOf(93, 184, 216, 34))))
        assertEquals(FamilyDns.Answer.SINKHOLE, FamilyDns.classifyReply(q, packet(q, ip = listOf(0, 0, 0, 0))))
        assertEquals(FamilyDns.Answer.NAME_NOT_FOUND, FamilyDns.classifyReply(q, packet(q, rcode = 3)))
        assertEquals(FamilyDns.Answer.UNKNOWN, FamilyDns.classifyReply(q, packet(q)))
        assertEquals(FamilyDns.Answer.UNKNOWN, FamilyDns.classifyReply(q, packet(q, rcode = 2)))
    }

    @Test
    fun `mismatched questions flags classes ids and truncation cannot block`() {
        val q = FamilyDnsCheck.buildQuery(host)!!
        val valid = packet(q, ip = listOf(0, 0, 0, 0))
        val bad = listOf(
            valid.copyOf().apply { this[0] = (this[0].toInt() xor 1).toByte() },
            valid.copyOf().apply { this[13] = 'x'.code.toByte() },
            valid.copyOf().apply { this[2] = 0x83.toByte() },
            valid.copyOf().apply { this[2] = 0x01 },
            valid.copyOf().apply { this[q.size - 1] = 2 },
            valid.copyOf(valid.size - 1),
            valid.copyOf(q.size + 1),
        )
        for (reply in bad) assertEquals(FamilyDns.Answer.UNKNOWN, FamilyDns.classifyReply(q, reply))
    }

    @Test
    fun `compressed names cannot loop or reference an unrelated answer`() {
        val q = FamilyDnsCheck.buildQuery(host)!!
        val loop = packet(q, ip = listOf(0, 0, 0, 0)).apply { this[q.size + 1] = q.size.toByte() }
        assertEquals(FamilyDns.Answer.UNKNOWN, FamilyDns.classifyReply(q, loop))
        val other = packet(q, ip = listOf(0, 0, 0, 0)).apply {
            this[q.size + 1] = (12 + 1 + "iskconbhadrak".length).toByte()
        }
        assertEquals(FamilyDns.Answer.UNKNOWN, FamilyDns.classifyReply(q, other))
    }

    @Test
    fun `private addresses cannot be the successful control lookup`() {
        val q = FamilyDnsCheck.buildQuery(host)!!
        for (ip in listOf(listOf(127, 0, 0, 1), listOf(10, 0, 0, 1), listOf(192, 168, 1, 1), listOf(172, 16, 1, 2))) {
            assertEquals(FamilyDns.Answer.UNKNOWN, FamilyDns.classifyReply(q, packet(q, ip = ip)))
        }
    }

    @Test
    fun `query builder validates labels and converts unicode hostnames`() {
        assertNotNull(FamilyDnsCheck.buildQuery("bücher.example"))
        for (bad in listOf("bad..example", "a".repeat(64) + ".example", "https://example.com/", "a.example@b.example", "bad host.example")) {
            assertNull(bad, FamilyDnsCheck.buildQuery(bad))
        }
    }

    @Test
    fun `same-host checks share work and negative verdicts expire after five minutes`() {
        var now = 0L
        var blocked = 0
        val tasks = ArrayList<Runnable>()
        val checks = FamilyDnsCheck.Checks({ now }, { tasks.add(it) }, { FamilyDnsCheck.Verdict.REFUSED })
        repeat(10) { checks.check(host, "wifi", { it.run() }) { blocked++ } }
        assertEquals(1, tasks.size)
        tasks.removeAt(0).run()
        assertEquals(1, blocked)
        checks.check(host, "wifi", { it.run() }) { blocked++ }
        assertEquals(2, blocked)
        assertEquals(0, tasks.size)
        now = 5 * 60_000L
        checks.check(host, "wifi", { it.run() }) { blocked++ }
        assertEquals(1, tasks.size)
        assertEquals(2, blocked)
    }

    @Test
    fun `network changes discard pending results and old cached verdicts`() {
        var blocked = 0
        val tasks = ArrayList<Runnable>()
        val callbacks = ArrayList<Runnable>()
        val checks = FamilyDnsCheck.Checks({ 0L }, { tasks.add(it) }, { FamilyDnsCheck.Verdict.REFUSED })
        checks.check(host, "wifi", { callbacks.add(it) }) { blocked++ }
        tasks.removeAt(0).run()
        checks.check(host, "mobile", { callbacks.add(it) }) { blocked++ }
        assertEquals(1, tasks.size)
        callbacks.removeAt(0).run()
        assertEquals(0, blocked)
        checks.check(host, "new-wifi", { callbacks.add(it) }) { blocked++ }
        tasks.removeAt(0).run()
        assertEquals(0, callbacks.size)
    }

    @Test
    fun `a slow connection cannot build an unlimited queue`() {
        val tasks = ArrayList<Runnable>()
        val checks = FamilyDnsCheck.Checks({ 0L }, { tasks.add(it) }, { FamilyDnsCheck.Verdict.UNKNOWN })
        repeat(100) { checks.check("site$it.example", "wifi", { it.run() }) { error("Unknown cannot block") } }
        assertEquals(8, tasks.size)
    }

    @Test
    fun `uncertain lookups retry soon without a block callback`() {
        var now = 0L
        val tasks = ArrayList<Runnable>()
        val checks = FamilyDnsCheck.Checks({ now }, { tasks.add(it) }, { FamilyDnsCheck.Verdict.UNKNOWN })
        checks.check(host, "wifi", { it.run() }) { error("Unknown cannot block") }
        tasks.removeAt(0).run()
        checks.check(host, "wifi", { it.run() }) { error("Unknown cannot block") }
        assertEquals(0, tasks.size)
        now = 30_000L
        checks.check(host, "wifi", { it.run() }) { error("Unknown cannot block") }
        assertEquals(1, tasks.size)
    }
}