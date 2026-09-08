package com.guardnest.kid

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.VpnService

/**
 * Alerts the parent when a new app appears on the device.
 *
 * The strongest evasion signal there is: a VPN, a second browser or a sideloaded
 * store voids the web filter while every other reading still looks healthy. The
 * installed-app list alone does not carry it — a new entry is one row among two
 * hundred, and nobody re-reads that list.
 *
 * Works by diffing successive inventories rather than reading the broadcast's
 * package name, so an app installed while the service was dead is still caught
 * on the next start. An app being *replaced* (an update) never shows up as new,
 * which the broadcast alone cannot tell you.
 */
object AppInstallWatch {

    private const val TYPE = "appInstalled"

    /**
     * A restore, a work profile or a first sync can add dozens at once. That is
     * one device event, not a list worth reading app by app.
     */
    private const val BULK_THRESHOLD = 8

    /**
     * Compares [installed] against the last inventory and alerts on what is new.
     * Call after every inventory; the first one only seeds the baseline.
     */
    fun sync(ctx: Context, installed: List<AppBlocker.InstalledApp>) {
        if (installed.isEmpty()) return
        val current = installed.mapTo(HashSet()) { it.packageName }
        val known = ChildStore.knownPackages(ctx)
        ChildStore.setKnownPackages(ctx, current)
        // Nothing to compare against on a fresh install: seeding silently beats
        // alerting once per app already on the phone.
        if (known.isEmpty()) return
        val added = current subtract known
        if (added.isEmpty()) return
        if (added.size > BULK_THRESHOLD) {
            AlertLog.log(
                ctx,
                TYPE,
                "${added.size} new apps were installed",
                throttleKey = "apps-bulk",
            )
            return
        }
        val vpns = vpnPackages(ctx)
        val browsers = browserPackages(ctx)
        for (app in installed) {
            if (app.packageName !in added) continue
            val category = when {
                app.packageName in vpns -> "vpn"
                app.packageName in browsers -> "browser"
                else -> null
            }
            val note = when (category) {
                "vpn" -> " (VPN app - can bypass web filtering)"
                "browser" -> " (browser)"
                else -> ""
            }
            AlertLog.log(
                ctx,
                TYPE,
                "Installed ${app.label}$note",
                throttleKey = "app-${app.packageName}",
                category = category,
            )
        }
    }

    /**
     * Packages that can stand up a VPN, i.e. that host a service answering
     * [VpnService.SERVICE_INTERFACE]. Ourselves excluded.
     */
    fun vpnPackages(ctx: Context): Set<String> = try {
        ctx.packageManager
            .queryIntentServices(Intent(VpnService.SERVICE_INTERFACE), 0)
            .mapNotNullTo(HashSet()) { it.serviceInfo?.packageName }
            .apply { remove(ctx.packageName) }
    } catch (e: Exception) {
        Diag.warn(ctx, "vpnPackages", e)
        emptySet()
    }

    /** Packages that can open an http(s) link, i.e. browsers. Ourselves excluded. */
    fun browserPackages(ctx: Context): Set<String> = try {
        ctx.packageManager
            .queryIntentActivities(
                Intent(Intent.ACTION_VIEW, Uri.parse("http://example.com")),
                0,
            )
            .mapNotNullTo(HashSet()) { it.activityInfo?.packageName }
            .apply { remove(ctx.packageName) }
    } catch (e: Exception) {
        Diag.warn(ctx, "browserPackages", e)
        emptySet()
    }
}
