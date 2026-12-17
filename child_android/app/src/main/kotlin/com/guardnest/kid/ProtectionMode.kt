package com.guardnest.kid

import android.app.admin.DevicePolicyManager
import android.content.Context
import android.os.Build
import android.provider.Settings

/**
 * Light protection: the parent's alternative to uninstalling. No app is ever
 * blocked (no app rules, limits, pause or bedtime); only adult/gambling sites and
 * the parent's block list are stopped, plus a family Private DNS. Reporting and
 * removal protection stay.
 */
internal object ProtectionMode {

    const val FAMILY_DNS_HOST = "family-filter-dns.cleanbrowsing.org"

    /** The only site categories blocked in Light protection (plus the parent's block list). */
    val LIGHT_CATEGORIES = setOf("adult", "gambling")

    private val FAMILY_DNS_HOSTS = setOf(
        FAMILY_DNS_HOST,
        "adult-filter-dns.cleanbrowsing.org",
        "family.adguard-dns.com",
        "family.cloudflare-dns.com",
    )

    /** Cached for the accessibility hot path; refreshed by [sync]. */
    @Volatile var light = false
        private set

    fun isLight(mode: String?, untilMs: Long, now: Long): Boolean =
        mode == "light" && (untilMs <= 0L || untilMs > now)

    fun load(ctx: Context) {
        light = isLight(ChildStore.protectionMode(ctx), ChildStore.protectionModeUntil(ctx), TrustedClock.now(ctx))
    }

    /** The Private DNS host in force, or null when none is set. */
    fun privateDnsHost(ctx: Context): String? = try {
        val mode = Settings.Global.getString(ctx.contentResolver, "private_dns_mode")
        if (mode == "hostname") Settings.Global.getString(ctx.contentResolver, "private_dns_specifier") else null
    } catch (_: Exception) {
        null
    }

    fun familyDnsOn(ctx: Context): Boolean = privateDnsHost(ctx)?.lowercase()?.trim() in FAMILY_DNS_HOSTS

    /** Re-evaluates the mode (timed modes expire) and, as Device Owner, sets or restores Private DNS. */
    fun sync(ctx: Context): Boolean {
        val was = light
        load(ctx)
        if (light && !familyDnsOn(ctx)) setFamilyDns(ctx)
        if (!light && ChildStore.familyDnsSetByUs(ctx)) restoreDns(ctx)
        return was != light
    }

    private fun setFamilyDns(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || !DeviceLockdown.isDeviceOwner(ctx)) return
        try {
            val result = DeviceLockdown.dpm(ctx).setGlobalPrivateDnsModeSpecifiedHost(
                DeviceLockdown.admin(ctx), FAMILY_DNS_HOST,
            )
            if (result == DevicePolicyManager.PRIVATE_DNS_SET_NO_ERROR) ChildStore.setFamilyDnsSetByUs(ctx, true)
        } catch (e: Exception) {
            Diag.warn(ctx, "setFamilyDns", e)
        }
    }

    fun restoreDns(ctx: Context) {
        if (!ChildStore.familyDnsSetByUs(ctx)) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && DeviceLockdown.isDeviceOwner(ctx)) {
            try {
                DeviceLockdown.dpm(ctx).setGlobalPrivateDnsModeOpportunistic(DeviceLockdown.admin(ctx))
            } catch (e: Exception) {
                Diag.warn(ctx, "restoreDns", e)
                return
            }
        }
        ChildStore.setFamilyDnsSetByUs(ctx, false)
    }
}
