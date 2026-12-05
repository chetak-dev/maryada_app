package com.guardnest.kid

import java.util.Locale

object FamilyDns {
    val CLOUDFLARE_FAMILY = listOf("1.1.1.3", "1.0.0.3")
    val CLEANBROWSING_FAMILY = listOf("185.228.168.168", "185.228.169.168")
    val UNFILTERED = listOf("1.1.1.1", "1.0.0.1")
    val UPSTREAMS: List<String> = CLOUDFLARE_FAMILY + CLEANBROWSING_FAMILY

    enum class Answer { RESOLVED, NAME_NOT_FOUND, SINKHOLE, UNKNOWN }

    private data class Question(val host: String, val type: Int, val end: Int)
    private data class Record(val host: String, val type: Int, val data: Int, val length: Int)

    fun classifyReply(query: ByteArray, reply: ByteArray): Answer {
        if (query.size < 12 || reply.size < 12 ||
            query[0] != reply[0] || query[1] != reply[1]
        ) return Answer.UNKNOWN
        val expected = question(query) ?: return Answer.UNKNOWN
        val actual = question(reply) ?: return Answer.UNKNOWN
        if (expected.host != actual.host || expected.type != actual.type) return Answer.UNKNOWN
        return classify(reply, actual)
    }

    // A negative lookup is not evidence that a site contains harmful content.
    fun isFilteredReply(reply: ByteArray): Boolean {
        val q = question(reply) ?: return false
        return classify(reply, q) == Answer.SINKHOLE
    }

    private fun question(packet: ByteArray): Question? {
        if (packet.size < 12 || u16(packet, 4) != 1) return null
        val (host, end) = name(packet, 12) ?: return null
        if (end + 4 > packet.size || u16(packet, end + 2) != 1) return null
        val type = u16(packet, end)
        if (host.isEmpty() || (type != 1 && type != 28)) return null
        return Question(host, type, end + 4)
    }

    private fun classify(packet: ByteArray, q: Question): Answer {
        val flags = u16(packet, 2)
        if (flags and 0x8000 == 0 || flags and 0x7800 != 0 || flags and 0x0200 != 0) {
            return Answer.UNKNOWN
        }
        val rcode = flags and 0x0F
        if (rcode != 0 && rcode != 3) return Answer.UNKNOWN
        val answers = u16(packet, 6)
        val recordCount = answers + u16(packet, 8) + u16(packet, 10)
        if (recordCount > 128 || (rcode == 3 && answers != 0)) return Answer.UNKNOWN
        var at = q.end
        val records = ArrayList<Record>()
        val aliases = HashMap<String, String>()
        repeat(recordCount) { index ->
            val (owner, end) = name(packet, at) ?: return Answer.UNKNOWN
            if (end + 10 > packet.size) return Answer.UNKNOWN
            val type = u16(packet, end)
            val cls = u16(packet, end + 2)
            val length = u16(packet, end + 8)
            val data = end + 10
            if (data + length > packet.size) return Answer.UNKNOWN
            if (index < answers && cls == 1) {
                when (type) {
                    1, 28 -> {
                        if (length != if (type == 1) 4 else 16) return Answer.UNKNOWN
                        records.add(Record(owner, type, data, length))
                    }
                    5 -> {
                        val (target, targetEnd) = name(packet, data) ?: return Answer.UNKNOWN
                        if (targetEnd != data + length || target.isEmpty()) return Answer.UNKNOWN
                        val previous = aliases.put(owner, target)
                        if (previous != null && previous != target) return Answer.UNKNOWN
                    }
                }
            }
            at = data + length
        }
        if (at != packet.size) return Answer.UNKNOWN
        if (rcode == 3) return Answer.NAME_NOT_FOUND
        val reachable = HashSet<String>()
        var owner = q.host
        while (true) {
            if (!reachable.add(owner)) return Answer.UNKNOWN
            owner = aliases[owner] ?: break
        }
        val addresses = records.filter { it.host in reachable && it.type == q.type }
        if (addresses.isEmpty()) return Answer.UNKNOWN
        val zeros = addresses.count { r -> (r.data until r.data + r.length).all { packet[it] == 0.toByte() } }
        if (zeros == addresses.size) return Answer.SINKHOLE
        if (zeros != 0 || addresses.any { !isPublicAddress(packet, it) }) return Answer.UNKNOWN
        return Answer.RESOLVED
    }

    private fun isPublicAddress(packet: ByteArray, record: Record): Boolean {
        val first = packet[record.data].toInt() and 0xFF
        val second = packet[record.data + 1].toInt() and 0xFF
        return if (record.type == 1) {
            first !in setOf(0, 10, 127) && first < 224 &&
                !(first == 169 && second == 254) && !(first == 192 && second == 168) &&
                !(first == 172 && second in 16..31) && !(first == 100 && second in 64..127)
        } else {
            first and 0xE0 == 0x20
        }
    }

    private fun name(packet: ByteArray, start: Int): Pair<String, Int>? {
        var at = start
        var end = -1
        var expanded = 0
        val labels = ArrayList<String>()
        repeat(128) {
            if (at !in packet.indices) return null
            val length = packet[at].toInt() and 0xFF
            when {
                length == 0 -> return labels.joinToString(".").lowercase(Locale.ROOT) to
                    (if (end >= 0) end else at + 1)
                length and 0xC0 == 0xC0 -> {
                    if (at + 1 >= packet.size) return null
                    val pointer = ((length and 0x3F) shl 8) or (packet[at + 1].toInt() and 0xFF)
                    if (pointer < 12 || pointer >= at) return null
                    if (end < 0) end = at + 2
                    at = pointer
                }
                length > 63 || at + length + 1 > packet.size -> return null
                else -> {
                    expanded += length + 1
                    if (expanded > 254) return null
                    val label = packet.copyOfRange(at + 1, at + length + 1)
                    if (label.any { (it.toInt() and 0xFF) !in 33..126 || it == '.'.code.toByte() }) return null
                    labels.add(String(label, Charsets.US_ASCII))
                    at += length + 1
                }
            }
        }
        return null
    }

    private fun u16(bytes: ByteArray, at: Int): Int =
        ((bytes[at].toInt() and 0xFF) shl 8) or (bytes[at + 1].toInt() and 0xFF)
}
