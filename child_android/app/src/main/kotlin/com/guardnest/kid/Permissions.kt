package com.guardnest.kid

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings

// Only apps dependent on missing monitoring permissions receive temporary restrictions.
object Permissions {

    internal fun appMonitoringState(ctx: Context) = if (ProtectionMode.light) {
        AppMonitoringState(accessibility = true, notifications = true, browsers = BrowserAccess(blockUnlisted = false))
    } else AppMonitoringState(
        accessibility = !ChildStore.tempAccess(ctx) && accessibilityOk(ctx),
        notifications = hasNotificationAccess(ctx),
        browsers = ChildStore.browserAccess(ctx),
    )

    fun hasUsageAccess(ctx: Context): Boolean = UsageReporter.hasAccess(ctx)

    fun hasCallLog(ctx: Context): Boolean =
        ctx.checkSelfPermission(android.Manifest.permission.READ_CALL_LOG) ==
            PackageManager.PERMISSION_GRANTED

    fun hasSms(ctx: Context): Boolean =
        ctx.checkSelfPermission(android.Manifest.permission.READ_SMS) ==
            PackageManager.PERMISSION_GRANTED

    fun hasVpnConsent(ctx: Context): Boolean = VpnService.prepare(ctx) == null

    fun hasBatteryExemption(ctx: Context): Boolean {
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
        return pm.isIgnoringBatteryOptimizations(ctx.packageName)
    }

    fun hasDeviceAdmin(ctx: Context): Boolean = DeviceLockdown.isAdminActive(ctx)

    fun hasOverlay(ctx: Context): Boolean = Settings.canDrawOverlays(ctx)

    // The accessibility grant is separate from service liveness.
    fun hasAccessibility(ctx: Context): Boolean {
        val cn = ComponentName(ctx, GuardNestAccessibilityService::class.java)
            .flattenToString()
        val enabled = Settings.Secure.getString(
            ctx.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
        ) ?: return false
        return enabled.split(':').any { it.equals(cn, ignoreCase = true) }
    }

    /**
     * Whether the granted service is actually connected. Granted but unbound
     * means no events are delivered, so blocking and capture are silently dead
     * and the child has to toggle it off and on again.
     *
     * The in-process reference alone is NOT proof of life. An OEM ROM can drop
     * the binding without ever calling onUnbind/onDestroy, and our own
     * foreground service keeps the process alive, so that reference then
     * reports a dead service as healthy for as long as the phone stays on —
     * telling the parent "Protected" while nothing at all is monitored. The
     * system's own bound-service list is the authority; it is the same list
     * `dumpsys accessibility` prints under "Bound services".
     */
    fun accessibilityBound(ctx: Context): Boolean {
        if (AccessibilityController.service == null) return false
        // An unavailable platform answer is not evidence of a stalled service.
        val system = systemSaysBound(ctx) ?: return true
        if (!system) {
            android.util.Log.w(
                "Maryada",
                "accessibility: in-process reference is stale, system reports unbound",
            )
        }
        return system
    }

    /** Null when the platform declines to answer. */
    private fun systemSaysBound(ctx: Context): Boolean? = try {
        val am = ctx.getSystemService(Context.ACCESSIBILITY_SERVICE)
            as android.view.accessibility.AccessibilityManager
        val mine = ComponentName(ctx, GuardNestAccessibilityService::class.java)
        am.getEnabledAccessibilityServiceList(
            android.accessibilityservice.AccessibilityServiceInfo.FEEDBACK_ALL_MASK
        )?.any { info ->
            val s = info.resolveInfo?.serviceInfo
            s != null && ComponentName(s.packageName, s.name) == mine
        }
    } catch (_: Exception) {
        null
    }

    /** Granted, but not delivering events — needs re-enabling in Settings. */
    fun accessibilityStalled(ctx: Context): Boolean =
        hasAccessibility(ctx) && !accessibilityBound(ctx)

    // Allow transient service restarts before showing a monitoring warning.
    const val STALL_GRACE_MS = 10 * 60 * 1000L

    // Report a missing or persistently stalled service without blocking other apps.
    fun accessibilityOk(ctx: Context): Boolean {
        if (!hasAccessibility(ctx)) return false
        val stalledSince = ChildStore.accessibilityStallSince(ctx)
        if (accessibilityBound(ctx)) {
            if (stalledSince != 0L) ChildStore.setAccessibilityStallSince(ctx, 0L)
            return true
        }
        val now = System.currentTimeMillis()
        if (stalledSince == 0L) {
            ChildStore.setAccessibilityStallSince(ctx, now)
            return true
        }
        return now - stalledSince < STALL_GRACE_MS
    }

    // Notification access remains a setup requirement, not an app-lock condition.
    fun hasNotificationAccess(ctx: Context): Boolean {
        val cn = ComponentName(ctx, GuardNestNotificationListener::class.java)
        val flat = Settings.Secure.getString(
            ctx.contentResolver, "enabled_notification_listeners"
        ) ?: return false
        return flat.split(':').any { ComponentName.unflattenFromString(it) == cn }
    }

    /** True only when every required protection is currently granted (App blocking is optional in Light protection). */
    fun allGranted(ctx: Context): Boolean {
        val value = hasUsageAccess(ctx) && hasCallLog(ctx) && hasSms(ctx) &&
            hasBatteryExemption(ctx) && hasDeviceAdmin(ctx) &&
            hasOverlay(ctx) && (ProtectionMode.light || accessibilityOk(ctx)) && hasNotificationAccess(ctx)
        cached = value
        cachedAt = SystemClock.elapsedRealtime()
        return value
    }

    /** How many required protections are still missing (for the setup notice). */
    fun missingCount(ctx: Context): Int = listOf(
        hasUsageAccess(ctx),
        hasCallLog(ctx) && hasSms(ctx),
        hasBatteryExemption(ctx),
        hasDeviceAdmin(ctx),
        hasOverlay(ctx),
        ProtectionMode.light || accessibilityOk(ctx),
        hasNotificationAccess(ctx),
    ).count { !it }

    @Volatile private var cached = false
    @Volatile private var cachedAt = 0L
    private const val CACHE_MS = 3_000L

    // Cache repeated health checks to avoid unnecessary binder calls.
    fun allGrantedCached(ctx: Context): Boolean {
        val now = SystemClock.elapsedRealtime()
        if (cachedAt != 0L && now - cachedAt < CACHE_MS) return cached
        return allGranted(ctx)
    }

    /** Forces the next [allGrantedCached] to re-check (after a grant/revoke). */
    fun invalidateCache() {
        cachedAt = 0L
    }
}
