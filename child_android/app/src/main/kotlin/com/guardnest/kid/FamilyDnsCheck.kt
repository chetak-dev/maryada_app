package com.guardnest.kid

import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.ThreadLocalRandom

object FamilyDnsCheck {

    enum class Verdict { REFUSED, ALLOWED, UNKNOWN }

    private const val TIMEOUT_MS = 1000
    private val executor = Executors.newFixedThreadPool(2) { r ->
        Thread(r, "maryada-dns").apply { isDaemon = true }
    }
    private val checks = Checks(
        clock = { System.nanoTime() / 1_000_000L },
        execute = { executor.execute(it) },
        lookup = { resolve(it) },
    )

    fun check(host: String, network: String, post: (Runnable) -> Unit, onRefused: () -> Unit) =
        checks.check(host, network, post, onRefused)

    internal fun resolve(
        host: String,
        lookup: (String, List<String>) -> FamilyDns.Answer = ::queryProvider,
    ): Verdict {
        val primary = lookup(host, FamilyDns.CLOUDFLARE_FAMILY)
        if (primary == FamilyDns.Answer.RESOLVED) return Verdict.ALLOWED
        if (primary == FamilyDns.Answer.UNKNOWN) return Verdict.UNKNOWN
        if (lookup(host, FamilyDns.UNFILTERED) != FamilyDns.Answer.RESOLVED) return Verdict.UNKNOWN
        return when (lookup(host, FamilyDns.CLEANBROWSING_FAMILY)) {
            FamilyDns.Answer.NAME_NOT_FOUND, FamilyDns.Answer.SINKHOLE -> Verdict.REFUSED
            else -> Verdict.UNKNOWN
        }
    }

    private fun queryProvider(host: String, servers: List<String>): FamilyDns.Answer {
        for (ip in servers) {
            val query = buildQuery(host) ?: return FamilyDns.Answer.UNKNOWN
            val socket = try { DatagramSocket() } catch (_: Exception) { continue }
            try {
                socket.connect(InetAddress.getByName(ip), 53)
                socket.soTimeout = TIMEOUT_MS
                socket.send(DatagramPacket(query, query.size))
                val buf = ByteArray(4096)
                val resp = DatagramPacket(buf, buf.size)
                socket.receive(resp)
                val answer = FamilyDns.classifyReply(query, buf.copyOf(resp.length))
                if (answer != FamilyDns.Answer.UNKNOWN) return answer
            } catch (_: Exception) {
                // Network failure is uncertainty, not a content classification.
            } finally {
                socket.close()
            }
        }
        return FamilyDns.Answer.UNKNOWN
    }

    internal fun buildQuery(host: String): ByteArray? {
        val normalized = WebAddress.normalizeHost(host) ?: return null
        val id = ThreadLocalRandom.current().nextInt(0x10000)
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf((id shr 8).toByte(), id.toByte(), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0))
        for (label in normalized.split('.')) {
            out.write(label.length)
            out.write(label.toByteArray(Charsets.US_ASCII))
        }
        out.write(byteArrayOf(0, 0, 1, 0, 1))
        return out.toByteArray()
    }

    internal class Checks(
        private val clock: () -> Long,
        private val execute: (Runnable) -> Unit,
        private val lookup: (String) -> Verdict,
    ) {
        private data class Entry(val verdict: Verdict, val until: Long)
        private val lock = Any()
        private val cache = object : LinkedHashMap<String, Entry>(128, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Entry>?) = size > 512
        }
        private val inFlight = HashSet<Pair<Long, String>>()
        private var network: String? = null
        private var generation = 0L

        fun check(rawHost: String, networkKey: String, post: (Runnable) -> Unit, onRefused: () -> Unit) {
            val host = WebAddress.normalizeHost(rawHost) ?: return
            if (host.all { it.isDigit() || it == '.' }) return
            val token: Long
            val remembered: Verdict?
            synchronized(lock) {
                if (networkKey != network) {
                    generation++
                    network = networkKey
                    cache.clear()
                }
                token = generation
                val entry = cache[host]
                remembered = entry?.takeIf { it.until > clock() }?.verdict
                if (remembered == null && (inFlight.size >= 8 || !inFlight.add(token to host))) return
            }
            fun deliver() = post(Runnable {
                if (synchronized(lock) { generation == token }) onRefused()
            })
            if (remembered != null) {
                if (remembered == Verdict.REFUSED) deliver()
                return
            }
            try {
                execute(Runnable {
                    val verdict = try { lookup(host) } catch (_: Exception) { Verdict.UNKNOWN }
                    val ttl = when (verdict) {
                        Verdict.REFUSED -> 5 * 60_000L
                        Verdict.ALLOWED -> 15 * 60_000L
                        Verdict.UNKNOWN -> 30_000L
                    }
                    val current = synchronized(lock) {
                        inFlight.remove(token to host)
                        if (generation == token) cache[host] = Entry(verdict, clock() + ttl)
                        generation == token
                    }
                    if (current && verdict == Verdict.REFUSED) deliver()
                })
            } catch (_: java.util.concurrent.RejectedExecutionException) {
                synchronized(lock) { inFlight.remove(token to host) }
            }
        }
    }
}
