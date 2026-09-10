package com.guardnest.kid

import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.util.concurrent.Executors
import java.util.concurrent.ThreadLocalRandom

/**
 * Asks a family-safe resolver ([FamilyDns]) whether it would serve a host.
 *
 * The on-device lists can only name sites somebody has already catalogued.
 * These resolvers classify adult content across the whole web, so a host that
 * passed every local list is checked against them too — one small UDP query,
 * off the main thread, remembered per host. A refusal is reported back so the
 * caller can block the page exactly as it would for a local hit.
 *
 * Fail-open by design: no answer (offline, UDP blocked) is "not refused", and
 * is remembered only briefly so a captive network doesn't cost a query per
 * page for the rest of the day.
 */
object FamilyDnsCheck {

    enum class Verdict { REFUSED, ALLOWED, UNKNOWN }

    private class Entry(val verdict: Verdict, val at: Long)

    private const val MAX_ENTRIES = 3000
    private const val REFUSED_TTL_MS = 24L * 60 * 60 * 1000
    private const val ALLOWED_TTL_MS = 6L * 60 * 60 * 1000
    private const val UNKNOWN_TTL_MS = 10L * 60 * 1000
    private const val TIMEOUT_MS = 1500

    private val lock = Any()
    private val cache = object : LinkedHashMap<String, Entry>(256, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Entry>?) =
            size > MAX_ENTRIES
    }
    private val inFlight = HashSet<String>()
    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "maryada-dns").apply { isDaemon = true }
    }

    /** The remembered verdict for [host], or null if it must be looked up. */
    fun cached(host: String): Verdict? {
        val now = System.currentTimeMillis()
        synchronized(lock) {
            val e = cache[host] ?: return null
            val ttl = when (e.verdict) {
                Verdict.REFUSED -> REFUSED_TTL_MS
                Verdict.ALLOWED -> ALLOWED_TTL_MS
                Verdict.UNKNOWN -> UNKNOWN_TTL_MS
            }
            if (now - e.at > ttl) {
                cache.remove(host)
                return null
            }
            return e.verdict
        }
    }

    /**
     * Resolves [host] in the background and calls [onRefused] (on the calling
     * thread's behalf, via [post]) only when a family resolver refuses it.
     * Repeated calls for a host already being checked are dropped.
     */
    fun check(host: String, post: (Runnable) -> Unit, onRefused: () -> Unit) {
        if (host.isEmpty() || isIpLiteral(host)) return
        when (cached(host)) {
            Verdict.REFUSED -> { post(Runnable { onRefused() }); return }
            Verdict.ALLOWED, Verdict.UNKNOWN -> return
            null -> {}
        }
        synchronized(lock) { if (!inFlight.add(host)) return }
        executor.execute {
            val verdict = try {
                resolve(host)
            } catch (_: Throwable) {
                Verdict.UNKNOWN
            }
            synchronized(lock) {
                cache[host] = Entry(verdict, System.currentTimeMillis())
                inFlight.remove(host)
            }
            if (verdict == Verdict.REFUSED) post(Runnable { onRefused() })
        }
    }

    /** One query per upstream until one answers; refusal per [FamilyDns]. */
    internal fun resolve(host: String): Verdict {
        val query = buildQuery(host) ?: return Verdict.UNKNOWN
        for (ip in FamilyDns.UPSTREAMS) {
            val socket = try { DatagramSocket() } catch (_: Exception) { continue }
            try {
                socket.soTimeout = TIMEOUT_MS
                socket.send(DatagramPacket(query, query.size, InetAddress.getByName(ip), 53))
                val buf = ByteArray(1500)
                val resp = DatagramPacket(buf, buf.size)
                socket.receive(resp)
                val reply = buf.copyOfRange(0, resp.length)
                // Mismatched id or a server error: try the next resolver.
                if (reply.size < 12 || reply[0] != query[0] || reply[1] != query[1]) continue
                val rcode = reply[3].toInt() and 0x0F
                if (rcode != 0 && rcode != 3) continue
                return if (FamilyDns.isFilteredReply(reply)) Verdict.REFUSED else Verdict.ALLOWED
            } catch (_: Exception) {
                // Timeout or network error: next resolver.
            } finally {
                try { socket.close() } catch (_: Exception) {}
            }
        }
        return Verdict.UNKNOWN
    }

    /** A standard recursive A query for [host]; null if the name is malformed. */
    internal fun buildQuery(host: String): ByteArray? {
        val labels = host.trim().trimEnd('.').split('.')
        if (labels.any { it.isEmpty() || it.length > 63 }) return null
        val id = ThreadLocalRandom.current().nextInt(0x10000)
        val out = ArrayList<Byte>(12 + host.length + 6)
        out.add((id shr 8).toByte()); out.add(id.toByte())
        out.add(0x01); out.add(0x00)            // RD
        out.add(0); out.add(1)                  // QDCOUNT
        out.add(0); out.add(0); out.add(0); out.add(0); out.add(0); out.add(0)
        for (label in labels) {
            out.add(label.length.toByte())
            for (ch in label) out.add(ch.code.toByte())
        }
        out.add(0)
        out.add(0); out.add(1)                  // A
        out.add(0); out.add(1)                  // IN
        return out.toByteArray()
    }

    private fun isIpLiteral(host: String): Boolean =
        host.all { it.isDigit() || it == '.' } || host.contains(':')

    internal fun resetForTest() = synchronized(lock) {
        cache.clear()
        inFlight.clear()
    }
}
