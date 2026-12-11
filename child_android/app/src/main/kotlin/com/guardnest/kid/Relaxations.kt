package com.guardnest.kid

import android.content.Context
import android.os.SystemClock

// Risky settings a site admin may turn on for a limited time. A key without an end time stays on
// until the admin turns it off; an expired one falls back to the safe value on its own.
internal object Relaxations {
    const val SAFE_BROWSING_OFF = "safeBrowsingOff"
    const val YOUTUBE_IN_BROWSER = "youtubeInBrowser"
    const val INCOGNITO = "incognito"
    const val NEW_BROWSERS = "newBrowsers"
    fun browser(pkg: String) = "browser:$pkg"

    fun live(expiresAt: Map<String, Long>, key: String, now: Long): Boolean =
        expiresAt[key]?.let { now < it } ?: true
}

/** `appConfig/webPolicy` as stored; [effective] applies the end times. */
internal data class RawWebPolicy(
    val safeBrowsingEnabled: Boolean = true,
    val otherBrowsersBlocked: Boolean = true,
    val allowedBrowsers: Set<String> = emptySet(),
    val blockedBrowsers: Set<String> = emptySet(),
    val youtubeInBrowserAllowed: Boolean = false,
    val allowIncognito: Boolean = false,
    val expiresAt: Map<String, Long> = emptyMap(),
) {
    fun effective(now: Long): EffectiveWebPolicy {
        fun live(key: String) = Relaxations.live(expiresAt, key, now)
        return EffectiveWebPolicy(
            safeBrowsingEnabled = safeBrowsingEnabled || !live(Relaxations.SAFE_BROWSING_OFF),
            youtubeInBrowserAllowed = youtubeInBrowserAllowed && live(Relaxations.YOUTUBE_IN_BROWSER),
            allowIncognito = allowIncognito && live(Relaxations.INCOGNITO),
            browsers = BrowserAccess(
                blockUnlisted = otherBrowsersBlocked || !live(Relaxations.NEW_BROWSERS),
                allowed = allowedBrowsers.filterTo(HashSet()) { live(Relaxations.browser(it)) },
                blocked = blockedBrowsers,
            ),
        )
    }
}

internal data class EffectiveWebPolicy(
    val safeBrowsingEnabled: Boolean,
    val youtubeInBrowserAllowed: Boolean,
    val allowIncognito: Boolean,
    val browsers: BrowserAccess,
)

/**
 * Wall-clock time that cannot be wound back to keep a timed setting alive: it never runs behind
 * the latest time already seen, advanced by the monotonic clock while the phone stays on.
 */
internal object TrustedClock {
    private const val PREFS = "guardnest_trusted_clock"
    private const val KEY_WALL = "wall"
    private const val KEY_ELAPSED = "elapsed"

    @Volatile private var lastWall = -1L
    @Volatile private var lastElapsed = 0L
    private var persistedWall = 0L

    fun next(wall: Long, elapsed: Long, lastWall: Long, lastElapsed: Long): Long {
        if (lastWall < 0) return wall
        // Across a reboot this under-counts, so it can only hold time back, never run ahead.
        val floor = if (elapsed >= lastElapsed) lastWall + (elapsed - lastElapsed) else lastWall
        return maxOf(wall, floor)
    }

    @Synchronized
    fun now(ctx: Context): Long {
        val prefs = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (lastWall < 0) {
            lastWall = prefs.getLong(KEY_WALL, -1L)
            lastElapsed = prefs.getLong(KEY_ELAPSED, 0L)
            persistedWall = lastWall
        }
        val elapsed = SystemClock.elapsedRealtime()
        val now = next(System.currentTimeMillis(), elapsed, lastWall, lastElapsed)
        lastWall = now
        lastElapsed = elapsed
        if (now - persistedWall >= 60_000L) {
            persistedWall = now
            prefs.edit().putLong(KEY_WALL, now).putLong(KEY_ELAPSED, elapsed).apply()
        }
        return now
    }
}
