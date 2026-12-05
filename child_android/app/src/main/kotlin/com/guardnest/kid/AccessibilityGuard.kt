package com.guardnest.kid

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.provider.Settings

// Repairs an already-granted service; setup warnings cover missing permissions.
object AccessibilityGuard {

    private fun component(ctx: Context): String =
        ComponentName(ctx, GuardNestAccessibilityService::class.java).flattenToString()

    /** Whether this install can re-enable its own service without the child. */
    fun canSelfHeal(ctx: Context): Boolean =
        ctx.checkSelfPermission(android.Manifest.permission.WRITE_SECURE_SETTINGS) ==
            PackageManager.PERMISSION_GRANTED

    // Never enable accessibility unless its grant and secure-settings permission exist.
    fun recover(ctx: Context): Boolean {
        if (ChildStore.tempAccess(ctx)) return false
        if (!Permissions.hasAccessibility(ctx)) return false
        if (!canSelfHeal(ctx)) return false
        val cn = component(ctx)
        return try {
            val others = enabledServices(ctx).filterNot { it.equals(cn, ignoreCase = true) }
            // The system only (re)binds on a change, so a stalled service has to
            // be dropped before it can be added back — the same off/on the child
            // would do by hand in Settings.
            write(ctx, others)
            write(ctx, others + cn)
            Settings.Secure.putInt(
                ctx.contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, 1
            )
            true
        } catch (e: Exception) {
            Diag.warn(ctx, "accessibilityRecover", e)
            false
        }
    }

    private fun enabledServices(ctx: Context): List<String> =
        (Settings.Secure.getString(
            ctx.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
        ) ?: "").split(':').filter { it.isNotBlank() }

    private fun write(ctx: Context, services: List<String>) {
        Settings.Secure.putString(
            ctx.contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
            services.joinToString(":"),
        )
    }

    /**
     * Stops Settings and OEM "phone manager" apps from force-stopping or
     * clearing this app's data. Only this package is pinned: the blanket
     * `DISALLOW_APPS_CONTROL` restriction would also stop the child uninstalling
     * anything else, which is not what a parent asked for.
     */
    fun pinAgainstForceStop(ctx: Context, pinned: Boolean = true) {
        if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.R) return
        if (!DeviceLockdown.isDeviceOwner(ctx)) return
        try {
            DeviceLockdown.dpm(ctx).setUserControlDisabledPackages(
                DeviceLockdown.admin(ctx),
                if (pinned) listOf(ctx.packageName) else emptyList(),
            )
        } catch (e: Exception) {
            Diag.warn(ctx, "pinAgainstForceStop", e)
        }
    }
}
