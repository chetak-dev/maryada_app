package com.guardnest.kid

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities

/**
 * Alerts the parent when a VPN comes up on the device.
 *
 * Web filtering reads the browser address bar and resolves names through the
 * phone's own DNS. A third-party VPN moves both out of reach while the parent's
 * screen keeps showing a protected, online, fully permitted device — the failure
 * is total and, until now, completely silent.
 *
 * Detection only: a VPN cannot be stopped without Device Owner, and blocking the
 * app that owns it is a rule the parent makes, not one the agent should assume.
 */
object VpnWatch {

    /** True while a VPN holds the device's default route. */
    fun isActive(ctx: Context): Boolean = try {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        val caps = cm?.getNetworkCapabilities(cm.activeNetwork)
        caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
    } catch (e: Exception) {
        Diag.warn(ctx, "vpnActive", e)
        false
    }

    /**
     * Alerts on the transition into a VPN, not on the state: a child who leaves
     * one running would otherwise raise an alert on every tick forever.
     */
    fun check(ctx: Context) {
        // Our own filter is a VPN too, and it must not report itself.
        val active = isActive(ctx) && !WebFilterVpnService.active
        if (active == ChildStore.vpnActive(ctx)) return
        ChildStore.setVpnActive(ctx, active)
        if (!active) return
        AlertLog.log(
            ctx,
            "vpnActive",
            "A VPN was turned on - web filtering can be bypassed",
            throttleKey = "vpn-on",
        )
    }
}
