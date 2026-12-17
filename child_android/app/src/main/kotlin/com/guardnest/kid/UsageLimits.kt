package com.guardnest.kid

/** Today's use against the limits a parent set explicitly; no limit means no lock. */
internal object UsageLimits {

    data class Verdict(val totalReached: Boolean, val overApps: Set<String>)

    val NONE = Verdict(false, emptySet())

    fun evaluate(totalLimitMinutes: Int, appLimits: Map<String, Int>, usedMs: Map<String, Long>): Verdict {
        val total = totalLimitMinutes > 0 && usedMs.values.sum() >= totalLimitMinutes * MINUTE_MS
        val over = appLimits.filter { (pkg, minutes) ->
            minutes > 0 && (usedMs[pkg] ?: 0L) >= minutes * MINUTE_MS
        }.keys
        return Verdict(total, over)
    }

    /** Family and child limits combined; the stricter one wins. */
    fun merge(family: Map<String, Int>, child: Map<String, Int>): Map<String, Int> {
        val out = HashMap<String, Int>()
        for ((pkg, minutes) in family.entries + child.entries) {
            if (minutes <= 0) continue
            out[pkg] = out[pkg]?.let { minOf(it, minutes) } ?: minutes
        }
        return out
    }

    fun describe(minutes: Int): String = when {
        minutes % 60 == 0 -> "${minutes / 60} h"
        minutes > 60 -> "${minutes / 60} h ${minutes % 60} min"
        else -> "$minutes min"
    }

    private const val MINUTE_MS = 60_000L
}
