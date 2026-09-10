package com.guardnest.kid

import android.content.Context
import android.util.Log
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.zip.GZIPInputStream

/**
 * Runtime domain categorisation for the web filter.
 *
 * Real products decide a site's category from a maintained reputation feed —
 * you can't tell a domain's category by inspecting encrypted HTTPS traffic. So
 * this downloads community-maintained per-category domain blocklists, caches
 * them on disk, and holds them in memory as [DomainIndex] hash sets. The
 * accessibility filter asks [categoryOf] for the host in the address bar.
 *
 * Domain-based (not page-content) classification — the only approach that works
 * without breaking HTTPS.
 */
object CategoryFeed {

    private const val TAG = "GuardNestCategoryFeed"
    private const val MAX_AGE_MS = 24L * 60 * 60 * 1000 // refresh daily

    // Safety cap per category: 8 bytes a domain, so this is ~6 MB worst case.
    // The largest lists used here are a few hundred thousand names.
    private const val MAX_DOMAINS = 800_000

    /** A plain or hosts-format list (one domain per line). */
    private class Plain(val url: String)
    /** A UT1-style .tar.gz holding a `domains` file. */
    private class Archive(val url: String)

    private const val BLP =
        "https://raw.githubusercontent.com/blocklistproject/Lists/master"
    private const val HAGEZI =
        "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/domains"
    private const val UT1 = "https://dsi.ut-capitole.fr/blacklists/download"

    // Our category ids -> sources, all unioned. hagezi's lists are the large,
    // daily-maintained ones (they carry the betting/exchange sites Indian
    // children actually meet); the others add breadth and act as a fallback
    // when one host is unreachable.
    private val SOURCES: Map<String, List<Any>> = mapOf(
        "adult" to listOf(Plain("$HAGEZI/nsfw.txt"), Plain("$BLP/porn.txt")),
        "gambling" to listOf(
            Plain("$HAGEZI/gambling.txt"),
            Plain("$BLP/gambling.txt"),
            Archive("$UT1/gambling.tar.gz"),
        ),
        "drugs" to listOf(Plain("$BLP/drugs.txt"), Archive("$UT1/drogue.tar.gz")),
        "social" to listOf(
            Plain("$BLP/facebook.txt"),
            Plain("$BLP/tiktok.txt"),
            Plain("$BLP/twitter.txt"),
        ),
        "malware" to listOf(Plain("$BLP/malware.txt")),
        "phishing" to listOf(Plain("$BLP/phishing.txt")),
        "weapons" to listOf(Archive("$UT1/dangerous_material.tar.gz")),
        "violence" to listOf(Archive("$UT1/agressif.tar.gz")),
    )

    private val allCategories: Set<String> get() = SOURCES.keys

    @Volatile private var indexes: Map<String, DomainIndex> = emptyMap()
    @Volatile private var refreshedAt: Map<String, Long> = emptyMap()
    @Volatile private var refreshing = false

    /** Domains held per category, for the heartbeat's list-health report. */
    fun sizes(): Map<String, Int> = indexes.mapValues { it.value.size }

    /** When each category's list was last written, epoch millis. */
    fun refreshedAt(): Map<String, Long> = refreshedAt

    /** Loads any cached lists from disk into memory (call on filter start). */
    fun loadCache(ctx: Context) {
        val loaded = HashMap<String, DomainIndex>()
        val stamps = HashMap<String, Long>()
        for (cat in allCategories) {
            // The pre-index text cache is superseded; free the space.
            File(ctx.filesDir, "catfeed2_$cat.txt").delete()
            val f = cacheFile(ctx, cat)
            val idx = DomainIndex.readFrom(f) ?: continue
            if (idx.size > 0) {
                loaded[cat] = idx
                stamps[cat] = f.lastModified()
            }
        }
        if (loaded.isNotEmpty()) {
            indexes = loaded
            refreshedAt = stamps
        }
    }

    /**
     * Ensures the enabled categories' lists are present and fresh, downloading
     * in the background. Safe to call often; it no-ops when already refreshing.
     */
    fun ensure(ctx: Context, enabled: Set<String>) {
        val wanted = enabled.filter { allCategories.contains(it) }
        if (wanted.isEmpty() || refreshing) return
        refreshing = true
        Thread {
            try {
                val current = HashMap(indexes)
                val stamps = HashMap(refreshedAt)
                for (cat in wanted) {
                    val f = cacheFile(ctx, cat)
                    val fresh = f.exists() &&
                        System.currentTimeMillis() - f.lastModified() < MAX_AGE_MS
                    if (fresh && current.containsKey(cat)) continue
                    val builder = DomainIndex.Builder(MAX_DOMAINS)
                    for (src in SOURCES[cat] ?: emptyList()) {
                        if (builder.isFull) break
                        when (src) {
                            is Plain -> downloadInto(src.url, builder)
                            is Archive -> downloadArchiveInto(src.url, builder)
                        }
                    }
                    val idx = builder.build()
                    if (idx.size > 0) {
                        runCatching { idx.writeTo(f) }
                        current[cat] = idx
                        stamps[cat] = System.currentTimeMillis()
                        indexes = HashMap(current) // publish incrementally
                        refreshedAt = HashMap(stamps)
                        Log.i(TAG, "category '$cat' loaded: ${idx.size} domains")
                    } else if (!current.containsKey(cat)) {
                        // Nothing downloaded and nothing cached: this category is
                        // effectively NOT being enforced. Surface it rather than
                        // leaving the parent to believe it's blocked.
                        Diag.warn(
                            ctx, "categoryFeed:$cat",
                            detail = "no domains available — category not enforced",
                        )
                    }
                }
            } catch (e: Exception) {
                Diag.warn(ctx, "categoryFeed", e)
            } finally {
                refreshing = false
            }
        }.apply { isDaemon = true }.start()
    }

    /**
     * True if [host] (already lowercased, no www.) falls in any [enabled]
     * category's domain list — matching the host or any of its parent domains.
     */
    fun isBlocked(host: String, enabled: Set<String>): Boolean =
        categoryOf(host, enabled) != null

    /** The first [enabled] category [host] falls in, or null if none match. */
    fun categoryOf(host: String, enabled: Set<String>): String? {
        if (enabled.isEmpty()) return null
        val s = indexes
        for (cat in enabled) {
            val idx = s[cat] ?: continue
            if (idx.containsSuffix(host)) return cat
        }
        return null
    }

    /** Like [categoryOf] but across every downloaded list — used only to tag a
     *  block that already happened, never to decide blocking. */
    fun categoryOfAny(host: String): String? {
        for ((cat, idx) in indexes) {
            if (idx.containsSuffix(host)) return cat
        }
        return null
    }

    private fun cacheFile(ctx: Context, cat: String) =
        File(ctx.filesDir, "catfeed3_$cat.bin")

    /** Streams a hosts-format list straight into [out], stopping at the cap,
     *  so a multi-MB list never sits in memory as one string. */
    private fun downloadInto(url: String, out: DomainIndex.Builder) {
        var conn: HttpURLConnection? = null
        try {
            conn = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = 15000
                readTimeout = 30000
                requestMethod = "GET"
                instanceFollowRedirects = true
            }
            if (conn.responseCode != 200) return
            conn.inputStream.bufferedReader().use { reader ->
                parseLines(reader.lineSequence(), out)
            }
        } catch (e: Exception) {
            Log.w(TAG, "download failed: $url", e)
        } finally {
            try {
                conn?.disconnect()
            } catch (_: Exception) {
            }
        }
    }

    private fun downloadArchiveInto(url: String, out: DomainIndex.Builder) {
        var conn: HttpURLConnection? = null
        try {
            conn = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = 15000
                readTimeout = 30000
                requestMethod = "GET"
                instanceFollowRedirects = true
            }
            if (conn.responseCode != 200) return
            conn.inputStream.use { extractTarGzDomains(it, out) }
        } catch (e: Exception) {
            Log.w(TAG, "download failed: $url", e)
        } finally {
            try {
                conn?.disconnect()
            } catch (_: Exception) {
            }
        }
    }

    /**
     * Gunzips a .tar.gz stream and parses every "domains" file it contains (UT1
     * blacklists store one domain per line in a file named `.../domains`).
     */
    private fun extractTarGzDomains(gz: InputStream, out: DomainIndex.Builder) {
        try {
            GZIPInputStream(gz).use { input ->
                val header = ByteArray(512)
                while (true) {
                    if (!readFully(input, header, 512)) break
                    if (header.all { it.toInt() == 0 }) break // end of archive
                    val name = tarString(header, 0, 100)
                    val size = tarSize(header)
                    val padded = ((size + 511) / 512) * 512
                    if (name.endsWith("/domains") || name == "domains") {
                        val data = ByteArray(size)
                        if (!readFully(input, data, size)) break
                        parseLines(String(data, Charsets.UTF_8).lineSequence(), out)
                        val pad = padded - size
                        if (pad > 0) skipFully(input, pad)
                    } else if (padded > 0) {
                        skipFully(input, padded)
                    }
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun readFully(input: InputStream, buf: ByteArray, len: Int): Boolean {
        var off = 0
        while (off < len) {
            val r = input.read(buf, off, len - off)
            if (r < 0) return false
            off += r
        }
        return true
    }

    private fun skipFully(input: InputStream, count: Int) {
        var remaining = count.toLong()
        val tmp = ByteArray(4096)
        while (remaining > 0) {
            val r = input.read(tmp, 0, minOf(tmp.size.toLong(), remaining).toInt())
            if (r < 0) break
            remaining -= r
        }
    }

    private fun tarString(header: ByteArray, offset: Int, max: Int): String {
        var end = offset
        while (end < offset + max && header[end].toInt() != 0) end++
        return String(header, offset, end - offset, Charsets.UTF_8)
    }

    /** TAR header stores the size as an octal string at bytes 124..135. */
    private fun tarSize(header: ByteArray): Int {
        val s = tarString(header, 124, 12).trim()
        return if (s.isEmpty()) 0 else s.toIntOrNull(8) ?: 0
    }

    /**
     * Feeds domains from hosts-format or plain lines into [out], stopping at
     * the cap. Allocation-light (no per-line regex) so huge lists stay cheap.
     */
    internal fun parseLines(lines: Sequence<String>, out: DomainIndex.Builder) {
        for (raw in lines) {
            if (out.isFull) return
            var line = raw.trim()
            if (line.isEmpty() || line[0] == '#' || line[0] == '!') continue
            // Trailing comment first, or "0.0.0.0 host # note" yields "note".
            val hash = line.indexOf('#')
            if (hash >= 0) line = line.substring(0, hash).trim()
            // Hosts format "0.0.0.0 domain.com": take the last token (no regex).
            val ws = line.lastIndexOfAny(charArrayOf(' ', '\t'))
            if (ws >= 0) line = line.substring(ws + 1)
            line = line.trim().lowercase()
            // Wildcard-style lists write "*.example.com" for the same thing.
            if (line.startsWith("*.")) line = line.substring(2)
            if (line.startsWith("www.")) line = line.substring(4)
            if (line.isEmpty() || !line.contains('.') ||
                line == "localhost" || line == "0.0.0.0"
            ) continue
            out.add(line)
        }
    }
}
