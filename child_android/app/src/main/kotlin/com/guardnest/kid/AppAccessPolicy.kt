package com.guardnest.kid

internal data class AppMonitoringState(
    val accessibility: Boolean,
    val notifications: Boolean,
)

internal enum class AppRestriction(val title: String, val message: String) {
    PARENT("App Blocked", "Hare Krishna, this app is blocked by your parent."),
    OTHER_BROWSER("Only Chrome is allowed", "Other browsers are blocked. Please use Google Chrome."),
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
    ): AppRestriction? {
        if (pkg.isBlank() || pkg == ownPackage) return null
        if (Pkgs.isBrowser(pkg) && pkg != WebFilter.DEFAULT_BROWSER) return AppRestriction.OTHER_BROWSER
        if (pkg in parentBlocked) return AppRestriction.PARENT
        if (Pkgs.isEssentialSystem(pkg)) return null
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