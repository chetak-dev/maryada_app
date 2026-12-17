package com.guardnest.kid

import android.app.AppOpsManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Process
import android.provider.Settings
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale

/**
 * Reads on-device usage (screen time) via the framework [UsageStatsManager] and
 * shapes it for the guardian's Activity screen. Requires the "Usage access"
 * special permission, which the user grants in Settings (there's no runtime
 * dialog for it). No third-party libraries.
 */
object UsageReporter {

    /** How far before a day starts to scan, so a session already running when
     *  the day began is counted from midnight instead of being lost. */
    private const val SESSION_LOOKBACK_MS = 8L * 60 * 60 * 1000

    // Screen/keyguard event ids. Named constants only exist from API 28/29 and
    // the values are part of the public UsageEvents contract.
    private const val SCREEN_NON_INTERACTIVE = 16
    private const val KEYGUARD_SHOWN = 17
    private const val DEVICE_SHUTDOWN = 26

    /** One day's total foreground time. */
    data class DayUsage(val label: String, val minutes: Int)

    /** A single app's foreground time today. */
    data class AppUsage(val packageName: String, val label: String, val minutes: Int)

    /** A shaped summary ready to write to Firestore. */
    data class Summary(val week: List<DayUsage>, val topApps: List<AppUsage>)

    /** Whether the user has granted Usage Access to this app. */
    fun hasAccess(ctx: Context): Boolean {
        val appOps = ctx.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        // unsafeCheckOpNoThrow only exists from API 29; on Android 7-9 the call
        // itself is a NoSuchMethodError that crashes the activity and service.
        val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            appOps.unsafeCheckOpNoThrow(
                AppOpsManager.OPSTR_GET_USAGE_STATS,
                Process.myUid(),
                ctx.packageName,
            )
        } else {
            @Suppress("DEPRECATION")
            appOps.checkOpNoThrow(
                AppOpsManager.OPSTR_GET_USAGE_STATS,
                Process.myUid(),
                ctx.packageName,
            )
        }
        return mode == AppOpsManager.MODE_ALLOWED
    }

    /** Opens the system "Usage access" settings screen for this app. */
    fun openSettings(ctx: Context) {
        val intent = Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            ctx.startActivity(intent)
        } catch (_: Exception) {
            ctx.startActivity(
                Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }
    }

    /**
     * Today's total foreground minutes and top apps, from real foreground
     * sessions (see [foregroundMsByPackage]) so it only reflects apps the child
     * actually opened. Cheap enough to call on the main thread for the child's
     * own status screen. Returns null if access isn't granted.
     */
    fun today(ctx: Context): Pair<Int, List<AppUsage>>? {
        if (!hasAccess(ctx)) return null
        val usm = ctx.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val pm = ctx.packageManager
        val byPkg = usableApps(
            pm, ctx.packageName,
            foregroundMsByPackage(usm, startOfTodayMs(), System.currentTimeMillis())
        )
        val totalMin = (byPkg.values.sum() / 60000L).toInt()
        return totalMin to toAppUsage(pm, byPkg)
    }

    /** Today's on-screen ms per app that counts against limits (not home, Maryada or calls). */
    fun todayForLimits(ctx: Context): Map<String, Long>? {
        if (!hasAccess(ctx)) return null
        val usm = ctx.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val launchers = launcherPackages(ctx.packageManager)
        return foregroundMsByPackage(usm, startOfTodayMs(), System.currentTimeMillis())
            .filterKeys { it != ctx.packageName && it !in launchers && !Pkgs.isEssentialSystem(it) }
    }

    // ----- Real foreground-time calculation (from UsageEvents) -----

    private fun startOfTodayMs(): Long = Calendar.getInstance().apply {
        set(Calendar.HOUR_OF_DAY, 0)
        set(Calendar.MINUTE, 0)
        set(Calendar.SECOND, 0)
        set(Calendar.MILLISECOND, 0)
    }.timeInMillis

    /**
     * Real per-app foreground time in [startMs, endMs), computed by pairing
     * ACTIVITY_RESUMED / ACTIVITY_PAUSED (MOVE_TO_FOREGROUND/BACKGROUND) events.
     * This counts only time an app was actually on screen — unlike
     * queryAndAggregateUsageStats, whose totalTimeInForeground over-reports
     * (background/service foreground time, stale sessions), which made apps the
     * child never opened show minutes.
     *
     * The screen turning off closes every open session. An app that is still in
     * the foreground when the phone is locked never emits a background event, so
     * a chat app left open overnight used to be reported as eight hours of use.
     */
    @Suppress("DEPRECATION")
    private fun foregroundMsByPackage(
        usm: UsageStatsManager, startMs: Long, endMs: Long
    ): Map<String, Long> {
        if (endMs <= startMs) return emptyMap()
        val totals = HashMap<String, Long>()
        val resumedAt = HashMap<String, Long>()
        // A session that began before midnight still counts towards this day, so
        // the scan starts early and every session is clamped to the window.
        val events = try {
            usm.queryEvents(startMs - SESSION_LOOKBACK_MS, endMs)
        } catch (_: Exception) {
            return emptyMap()
        }

        fun close(pkg: String, at: Long) {
            val from = resumedAt.remove(pkg) ?: return
            val a = maxOf(from, startMs)
            val b = minOf(at, endMs)
            if (b > a) totals[pkg] = (totals[pkg] ?: 0L) + (b - a)
        }

        val ev = UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(ev)
            when (ev.eventType) {
                UsageEvents.Event.MOVE_TO_FOREGROUND -> {
                    val pkg = ev.packageName ?: continue
                    resumedAt[pkg] = ev.timeStamp
                }
                UsageEvents.Event.MOVE_TO_BACKGROUND -> {
                    val pkg = ev.packageName ?: continue
                    close(pkg, ev.timeStamp)
                }
                SCREEN_NON_INTERACTIVE, KEYGUARD_SHOWN, DEVICE_SHUTDOWN -> {
                    for (pkg in resumedAt.keys.toList()) close(pkg, ev.timeStamp)
                }
            }
        }
        for (pkg in resumedAt.keys.toList()) close(pkg, endMs)
        return totals
    }

    /**
     * Keeps only apps the child can actually open (launchable), dropping our own
     * app, home launchers, and anything under a minute so the list stays real.
     */
    private fun usableApps(
        pm: PackageManager, ownPkg: String, raw: Map<String, Long>
    ): Map<String, Long> {
        val launchers = launcherPackages(pm)
        return raw.filter { (pkg, ms) ->
            ms >= 60_000L &&
                pkg != ownPkg &&
                pkg !in launchers &&
                pm.getLaunchIntentForPackage(pkg) != null
        }
    }

    /** Home-screen launcher packages, excluded so "home" isn't shown as an app. */
    private fun launcherPackages(pm: PackageManager): Set<String> {
        val home = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        return try {
            pm.queryIntentActivities(home, 0)
                .mapNotNull { it.activityInfo?.packageName }
                .toSet()
        } catch (_: Exception) {
            emptySet()
        }
    }

    /** Sorts by time, takes the top 6, and resolves display labels. */
    private fun toAppUsage(pm: PackageManager, byPkg: Map<String, Long>): List<AppUsage> =
        byPkg.entries
            .sortedByDescending { it.value }
            .take(6)
            .map { (pkg, ms) ->
                val label = try {
                    pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
                } catch (_: Exception) {
                    pkg
                }
                AppUsage(pkg, label, (ms / 60000L).toInt())
            }

    // ----- Per-day reports for the parent's App usage screen -----

    /** Android keeps roughly a week of usage events. */
    private const val BACKFILL_DAYS = 7
    private const val MAX_APPS_PER_DAY = 60

    /**
     * Today, plus each finished day after [reportedThrough] (at most a week
     * back). Time before [clearedAt] is left out, so a parent's wipe is not
     * undone by re-uploading what the phone still remembers.
     */
    internal fun recentDays(
        ctx: Context,
        reportedThrough: String?,
        clearedAt: Long,
        now: Long = System.currentTimeMillis(),
    ): List<UsageDay> {
        if (!hasAccess(ctx)) return emptyList()
        val usm = ctx.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val pm = ctx.packageManager
        val launchers = launcherPackages(pm)
        val dateFormat = SimpleDateFormat("yyyy-MM-dd", Locale.US)
        val zone = java.util.TimeZone.getDefault().id
        val out = ArrayList<UsageDay>()
        for (back in BACKFILL_DAYS downTo 0) {
            val midnight = Calendar.getInstance().apply {
                timeInMillis = now
                add(Calendar.DAY_OF_YEAR, -back)
                set(Calendar.HOUR_OF_DAY, 0)
                set(Calendar.MINUTE, 0)
                set(Calendar.SECOND, 0)
                set(Calendar.MILLISECOND, 0)
            }
            val date = dateFormat.format(midnight.time)
            if (back > 0 && reportedThrough != null && date <= reportedThrough) continue
            val hours = LongArray(25) { h ->
                (midnight.clone() as Calendar).apply {
                    if (h == 24) add(Calendar.DAY_OF_YEAR, 1) else set(Calendar.HOUR_OF_DAY, h)
                }.timeInMillis
            }
            val from = maxOf(hours[0], clearedAt)
            val to = minOf(hours[24], now)
            if (to <= from) continue
            out += day(usm, pm, ctx.packageName, launchers, date, zone, hours, from, to)
        }
        return out
    }

    @Suppress("DEPRECATION")
    private fun day(
        usm: UsageStatsManager,
        pm: PackageManager,
        ownPkg: String,
        launchers: Set<String>,
        date: String,
        zone: String,
        hours: LongArray,
        from: Long,
        to: Long,
    ): UsageDay {
        val acc = UsageAccumulator(hours, from, to)
        try {
            val events = usm.queryEvents(from - SESSION_LOOKBACK_MS, to)
            val ev = UsageEvents.Event()
            while (events.hasNextEvent()) {
                events.getNextEvent(ev)
                when (ev.eventType) {
                    UsageEvents.Event.MOVE_TO_FOREGROUND -> ev.packageName?.let { acc.resumed(it, ev.timeStamp) }
                    UsageEvents.Event.MOVE_TO_BACKGROUND -> ev.packageName?.let { acc.paused(it, ev.timeStamp) }
                    SCREEN_NON_INTERACTIVE, KEYGUARD_SHOWN, DEVICE_SHUTDOWN -> acc.closeAll(ev.timeStamp)
                }
            }
        } catch (_: Exception) {
        }
        acc.closeAll(to)
        val kept = acc.totals.filter { (pkg, ms) ->
            ms >= 60_000L && pkg != ownPkg && pkg !in launchers && pm.getLaunchIntentForPackage(pkg) != null
        }
        val hourly = LongArray(24)
        for (pkg in kept.keys) acc.hourly[pkg]?.forEachIndexed { h, ms -> hourly[h] += ms }
        val apps = kept.entries.sortedByDescending { it.value }.take(MAX_APPS_PER_DAY).map { (pkg, ms) ->
            val (label, category) = describe(pm, pkg)
            AppDayUsage(pkg, label, ms, acc.opens[pkg] ?: 0, acc.lastUsed[pkg] ?: 0L, category)
        }
        return UsageDay(date, hours[0], zone, kept.values.sum(), hourly.toList(), apps)
    }

    private fun describe(pm: PackageManager, pkg: String): Pair<String, String> = try {
        val info = pm.getApplicationInfo(pkg, 0)
        val category = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            when (info.category) {
                ApplicationInfo.CATEGORY_GAME -> "games"
                ApplicationInfo.CATEGORY_AUDIO -> "audio"
                ApplicationInfo.CATEGORY_VIDEO -> "video"
                ApplicationInfo.CATEGORY_IMAGE -> "photos"
                ApplicationInfo.CATEGORY_SOCIAL -> "social"
                ApplicationInfo.CATEGORY_NEWS -> "news"
                ApplicationInfo.CATEGORY_MAPS -> "maps"
                ApplicationInfo.CATEGORY_PRODUCTIVITY -> "productivity"
                else -> "other"
            }
        } else "other"
        pm.getApplicationLabel(info).toString() to category
    } catch (_: Exception) {
        pkg to "other"
    }
}
