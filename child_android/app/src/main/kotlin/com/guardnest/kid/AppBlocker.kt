package com.guardnest.kid

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager

/**
 * App-blocking enforcement. As a **Device Owner**, GuardNest can suspend apps
 * (they can't be opened and are greyed out) without any accessibility hacks.
 *
 * These are the mechanisms the child app will drive from the family's rules
 * (screen time / app rules), enforced locally so they work fully offline.
 */
object AppBlocker {

    /** A launchable app on the device. */
    data class InstalledApp(val label: String, val packageName: String)

    /** Suspends the given packages (Device Owner required). */
    fun setBlocked(ctx: Context, packages: List<String>): String {
        val dpm = DeviceLockdown.dpm(ctx)
        val admin = DeviceLockdown.admin(ctx)
        if (!dpm.isDeviceOwnerApp(ctx.packageName)) return "Need Device Owner."
        return try {
            val rejected = dpm.setPackagesSuspended(admin, packages.toTypedArray(), true)
            if (rejected.isNotEmpty()) {
                Diag.warn(ctx, "setBlocked", detail = "Android refused to suspend ${rejected.size} app(s)")
                "Some apps could not be suspended."
            } else "Blocked ${packages.size} app(s)."
        } catch (e: Exception) {
            "Failed to block: ${e.message}"
        }
    }

    // False includes partial rejection; callers must retain pending cleanup.
    fun clearBlocked(ctx: Context, packages: List<String>): Boolean {
        if (packages.isEmpty()) return true
        return try {
            val dpm = DeviceLockdown.dpm(ctx)
            if (!dpm.isDeviceOwnerApp(ctx.packageName)) return false
            val rejected = dpm.setPackagesSuspended(
                DeviceLockdown.admin(ctx), packages.toTypedArray(), false,
            )
            if (rejected.isNotEmpty()) {
                Diag.warn(ctx, "clearBlocked", IllegalStateException("Unblock rejected: ${rejected.joinToString()}"))
                false
            } else {
                true
            }
        } catch (e: Exception) {
            Diag.warn(ctx, "clearBlocked", e)
            false
        }
    }

    /** Whether a package is currently suspended (blocked). */
    fun isBlocked(ctx: Context, packageName: String): Boolean {
        return try {
            DeviceLockdown.dpm(ctx)
                .isPackageSuspended(DeviceLockdown.admin(ctx), packageName)
        } catch (e: Exception) {
            false
        }
    }

    fun browserPackages(ctx: Context): Set<String> {
        val pm = ctx.packageManager
        val category = pm.queryIntentActivities(
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_APP_BROWSER),
            PackageManager.MATCH_ALL,
        ).mapNotNull { it.activityInfo?.packageName }.toSet()
        val web = pm.queryIntentActivities(
            Intent(Intent.ACTION_VIEW, android.net.Uri.parse("https://example.invalid/"))
                .addCategory(Intent.CATEGORY_BROWSABLE),
            PackageManager.MATCH_ALL or PackageManager.GET_RESOLVED_FILTER,
        ).filter { resolved ->
            resolved.filter?.let { filter ->
                filter.countDataAuthorities() == 0 &&
                    (filter.hasDataScheme("http") || filter.hasDataScheme("https"))
            } == true
        }.mapNotNull { it.activityInfo?.packageName }
        return (category + web).filterNotTo(HashSet()) {
            it == ctx.packageName || Pkgs.isEssentialSystem(it)
        }
    }

    fun releaseTrackedForRemoval(ctx: Context): Boolean {
        val rules = ChildStore.explicitAppRules(ctx)
        val tracked = rules.blocked + rules.suspensionCandidates +
            ChildStore.selectiveSuspensions(ctx) + ChildStore.lockboxSuspended(ctx)
        if (!clearBlocked(ctx, tracked.toList())) return false
        ChildStore.saveSelectiveSuspensions(ctx, emptySet())
        ChildStore.finishLegacyLockboxMigration(ctx)
        ChildStore.finishTemporaryAccess(ctx)
        TempAccessNotice.cancelLegacy(ctx)
        return true
    }

    /** The user-launchable apps installed on the device (for the app-rules UI). */
    fun launchableApps(ctx: Context): List<InstalledApp> {
        val pm = ctx.packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val flags = PackageManager.MATCH_ALL
        val resolved = pm.queryIntentActivities(intent, flags)
        return resolved
            .mapNotNull { ri ->
                val pkg = ri.activityInfo?.packageName ?: return@mapNotNull null
                if (pkg == ctx.packageName) return@mapNotNull null // never list ourselves
                InstalledApp(ri.loadLabel(pm).toString(), pkg)
            }
            .distinctBy { it.packageName }
            .sortedBy { it.label.lowercase() }
    }
}

// Unknown scopes or a rejected release must keep migration pending.
internal fun reconcileLegacySuspensions(
    rules: ExplicitAppRulesSnapshot,
    legacySuspended: Set<String>,
    knownBlocked: Set<String> = emptySet(),
    release: (List<String>) -> Boolean,
): Boolean {
    val candidates = rules.legacyReleaseCandidates(legacySuspended, knownBlocked) ?: return false
    return candidates.isEmpty() || release(candidates.toList())
}
