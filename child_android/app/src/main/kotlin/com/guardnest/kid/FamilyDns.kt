package com.guardnest.kid

/**
 * Family-safe public resolvers the DNS filter forwards to.
 *
 * The on-device lists are capped for memory and can only ever name the sites
 * we have heard of. These providers classify adult (and malware) domains at
 * the scale of the whole web and update daily, so a site that is plainly
 * pornographic but appears in none of our lists is still refused. Gambling is
 * not covered by any of them, so the local gambling list stays authoritative.
 */
object FamilyDns {

    /** Ordered by preference; every provider has two addresses for failover. */
    val UPSTREAMS: List<String> = listOf(
        // CleanBrowsing Family: adult, proxies/VPN sites, forced SafeSearch and
        // YouTube Restricted Mode.
        "185.228.168.168", "185.228.169.168",
        // Cloudflare for Families: adult + malware.
        "1.1.1.3", "1.0.0.3",
        // AdGuard Family: adult + ads, forced SafeSearch.
        "94.140.14.15", "94.140.15.16",
    )

    /**
     * True when a resolver's reply is its way of refusing the name: NXDOMAIN, or
     * an answer of 0.0.0.0 / :: (how the family providers sinkhole). Used to
     * record the visit as blocked so the parent sees it, exactly like a hit on
     * the local lists.
     */
    fun isFilteredReply(reply: ByteArray): Boolean {
        if (reply.size < 12) return false
        val rcode = reply[3].toInt() and 0x0F
        if (rcode == 3) return true
        val qd = u16(reply, 4)
        val an = u16(reply, 6)
        if (an == 0) return false
        var pos = 12
        for (i in 0 until qd) {
            pos = skipName(reply, pos)
            if (pos < 0) return false
            pos += 4 // QTYPE + QCLASS
        }
        for (i in 0 until an) {
            pos = skipName(reply, pos)
            if (pos < 0 || pos + 10 > reply.size) return false
            val type = u16(reply, pos)
            val rdlen = u16(reply, pos + 8)
            val rdata = pos + 10
            if (rdata + rdlen > reply.size) return false
            if (type == 1 && rdlen == 4 && allZero(reply, rdata, 4)) return true
            if (type == 28 && rdlen == 16 && allZero(reply, rdata, 16)) return true
            pos = rdata + rdlen
        }
        return false
    }

    private fun u16(b: ByteArray, at: Int): Int =
        if (at + 1 >= b.size) 0 else ((b[at].toInt() and 0xFF) shl 8) or (b[at + 1].toInt() and 0xFF)

    private fun allZero(b: ByteArray, from: Int, len: Int): Boolean {
        for (i in from until from + len) if (b[i].toInt() != 0) return false
        return true
    }

    /** Index just past a (possibly compressed) DNS name, or -1 if malformed. */
    private fun skipName(b: ByteArray, start: Int): Int {
        var pos = start
        while (pos < b.size) {
            val len = b[pos].toInt() and 0xFF
            if (len == 0) return pos + 1
            if (len and 0xC0 == 0xC0) return pos + 2 // compression pointer
            if (len > 63) return -1
            pos += len + 1
        }
        return -1
    }
}
