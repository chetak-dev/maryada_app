package com.guardnest.kid

internal data class AppMonitoringState(
    val accessibility: Boolean,
    val notifications: Boolean,
    val browsers: BrowserAccess = BrowserAccess(),
)

// Site admin's per-browser choices; browsers not listed follow [blockUnlisted], except Chrome (allowed).
internal data class BrowserAccess(
    val blockUnlisted: Boolean = true,
    val allowed: Set<String> = emptySet(),
    val blocked: Set<String> = emptySet(),
) {
    fun blocks(pkg: String): Boolean = when (pkg) {
        in blocked -> true
        in allowed -> false
        WebFilter.DEFAULT_BROWSER -> false
        else -> blockUnlisted
    }
}

internal enum class AppRestriction(val title: String, val message: String) {
    PARENT("App Blocked", "Hare Krishna, this app is blocked by your parent."),
    OTHER_BROWSER("Browser not allowed", "This browser is blocked on this phone. Please use an allowed browser."),
    TIME_LIMIT("Time's up", "You've used today's time for this app. It opens again tomorrow."),
    ACCESSIBILITY(
        "App temporarily locked",
        "Turn on Maryada App blocking (Accessibility) to use this app. Other apps remain available.",
    ),
    NOTIFICATIONS(
        "App temporarily locked",
        "Turn on Maryada Notification access to use this app. Other apps remain available.",
    ),
}

internal object AppAccessPolicy {
    fun reason(
        pkg: String,
        ownPackage: String,
        parentBlocked: Set<String>,
        state: AppMonitoringState,
        overLimit: Set<String> = emptySet(),
    ): AppRestriction? {
        if (pkg.isBlank() || pkg == ownPackage) return null
        if (Pkgs.isBrowser(pkg) && state.browsers.blocks(pkg)) return AppRestriction.OTHER_BROWSER
        if (pkg in parentBlocked) return AppRestriction.PARENT
        if (Pkgs.isEssentialSystem(pkg)) return null
        if (pkg in overLimit) return AppRestriction.TIME_LIMIT
        val mediaOrChat = Pkgs.isWhatsApp(pkg) || Pkgs.isYoutube(pkg)
        if (!state.accessibility && (Pkgs.isBrowser(pkg) || mediaOrChat)) return AppRestriction.ACCESSIBILITY
        if (!state.notifications && mediaOrChat) return AppRestriction.NOTIFICATIONS
        return null
    }

    fun automaticBlocks(packages: Set<String>, ownPackage: String, state: AppMonitoringState): Set<String> =
        packages.filterTo(LinkedHashSet()) { reason(it, ownPackage, emptySet(), state) != null }

    fun releasable(
        previouslySuspended: Set<String>,
        automaticBlocked: Set<String>,
        parentRules: ExplicitAppRulesSnapshot,
    ): Set<String> = if (parentRules.complete) {
        previouslySuspended - automaticBlocked - parentRules.blocked
    } else emptySet()
}