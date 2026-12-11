package com.guardnest.kid

/**
 * Splits foreground sessions into per-app totals, opens and hourly buckets for
 * one day. Pure, so the session maths is unit-tested without Android.
 *
 * [hourStarts] holds the 25 boundaries of the day's local hours (a DST day
 * still has 24 buckets; their lengths differ). Only time inside [start, end)
 * counts.
 */
internal class UsageAccumulator(
    private val hourStarts: LongArray,
    private val start: Long = hourStarts.first(),
    private val end: Long = hourStarts.last(),
) {
    private val openSince = HashMap<String, Long>()
    private val lastClosedAt = HashMap<String, Long>()

    val totals = HashMap<String, Long>()
    val opens = HashMap<String, Int>()
    val lastUsed = HashMap<String, Long>()
    val hourly = HashMap<String, LongArray>()

    fun resumed(pkg: String, at: Long) {
        if (pkg in openSince) return
        // Moving between screens of one app pauses and resumes it; that is not a new open.
        val closed = lastClosedAt[pkg]
        if (at in start until end && (closed == null || at - closed > REOPEN_GAP_MS)) {
            opens[pkg] = (opens[pkg] ?: 0) + 1
        }
        openSince[pkg] = at
    }

    fun paused(pkg: String, at: Long) {
        val from = openSince.remove(pkg) ?: return
        lastClosedAt[pkg] = at
        add(pkg, from, at)
    }

    /** Screen off, lock or shutdown ends every open session. */
    fun closeAll(at: Long) {
        for (pkg in openSince.keys.toList()) paused(pkg, at)
    }

    private fun add(pkg: String, from: Long, to: Long) {
        val a = maxOf(from, start)
        val b = minOf(to, end)
        if (b <= a) return
        totals[pkg] = (totals[pkg] ?: 0L) + (b - a)
        lastUsed[pkg] = maxOf(lastUsed[pkg] ?: 0L, b)
        val buckets = hourly.getOrPut(pkg) { LongArray(24) }
        for (h in 0 until 24) {
            val hs = maxOf(a, hourStarts[h])
            val he = minOf(b, hourStarts[h + 1])
            if (he > hs) buckets[h] += he - hs
        }
    }

    companion object {
        const val REOPEN_GAP_MS = 5_000L
    }
}

/** One app's use on one day. */
internal data class AppDayUsage(
    val packageName: String,
    val label: String,
    val ms: Long,
    val opens: Int,
    val lastUsedAt: Long,
    val category: String,
)

/** A device's app usage for one local day, ready to upload. */
internal data class UsageDay(
    val date: String,
    val dayStart: Long,
    val timeZone: String,
    val totalMs: Long,
    val hourlyMs: List<Long>,
    val apps: List<AppDayUsage>,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "date" to date,
        "timeZone" to timeZone,
        "totalSeconds" to totalMs / 1000,
        "hourlySeconds" to hourlyMs.map { it / 1000 },
        "apps" to apps.map {
            mapOf(
                "packageName" to it.packageName,
                "appName" to it.label,
                "seconds" to it.ms / 1000,
                "opens" to it.opens,
                "lastUsedAt" to it.lastUsedAt,
                "category" to it.category,
            )
        },
        "appCount" to apps.size,
    )
}
