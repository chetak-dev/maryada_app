package com.guardnest.kid

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FamilyDnsTest {

    /** A response for `example.com` A? with the given RCODE and answer records. */
    private fun reply(rcode: Int, vararg answers: ByteArray, questionType: Int = 1): ByteArray {
        val header = byteArrayOf(
            0x12, 0x34,                       // id
            0x81.toByte(), (0x80 or rcode).toByte(), // QR, RD; RA + rcode
            0, 1,                             // QDCOUNT
            0, answers.size.toByte(),         // ANCOUNT
            0, 0, 0, 0,                       // NS, AR
        )
        val question = byteArrayOf(
            7, 'e'.code.toByte(), 'x'.code.toByte(), 'a'.code.toByte(), 'm'.code.toByte(),
            'p'.code.toByte(), 'l'.code.toByte(), 'e'.code.toByte(),
            3, 'c'.code.toByte(), 'o'.code.toByte(), 'm'.code.toByte(), 0,
            0, questionType.toByte(), 0, 1,
        )
        return header + question + answers.fold(ByteArray(0)) { acc, a -> acc + a }
    }

    private fun aRecord(vararg ip: Int) = byteArrayOf(
        0xC0.toByte(), 0x0C,                  // name: pointer to the question
        0, 1, 0, 1,                           // A, IN
        0, 0, 0, 60,                          // TTL
        0, 4,
    ) + ip.map { it.toByte() }.toByteArray()

    private fun aaaaRecord(zero: Boolean) = byteArrayOf(
        0xC0.toByte(), 0x0C,
        0, 28, 0, 1,
        0, 0, 0, 60,
        0, 16,
    ) + ByteArray(16) { if (zero) 0 else 0x20 }

    @Test
    fun `nxdomain alone is not a content verdict`() {
        assertFalse(FamilyDns.isFilteredReply(reply(3)))
    }

    @Test
    fun `a sinkhole answer of zeros is a refusal`() {
        assertTrue(FamilyDns.isFilteredReply(reply(0, aRecord(0, 0, 0, 0))))
        assertTrue(FamilyDns.isFilteredReply(reply(0, aaaaRecord(zero = true), questionType = 28)))
    }

    @Test
    fun `a real answer is not`() {
        assertFalse(FamilyDns.isFilteredReply(reply(0, aRecord(93, 184, 216, 34))))
        assertFalse(FamilyDns.isFilteredReply(reply(0, aaaaRecord(zero = false))))
        assertFalse(FamilyDns.isFilteredReply(reply(0)))
    }

    @Test
    fun `a mixture of real and sinkhole records is inconclusive`() {
        assertFalse(
            FamilyDns.isFilteredReply(reply(0, aRecord(93, 184, 216, 34), aRecord(0, 0, 0, 0))),
        )
    }

    @Test
    fun `truncated or garbage replies are not refusals`() {
        assertFalse(FamilyDns.isFilteredReply(ByteArray(5)))
        assertFalse(FamilyDns.isFilteredReply(reply(0, aRecord(0, 0, 0, 0)).copyOf(30)))
    }

    @Test
    fun `every provider has a failover partner`() {
        assertEquals(0, FamilyDns.UPSTREAMS.size % 2)
        assertEquals(FamilyDns.UPSTREAMS.size, FamilyDns.UPSTREAMS.toSet().size)
    }
}
