package com.guardnest.kid

internal object UpdateReminderPolicy {
    const val AUTO_CHECK_INTERVAL_MS = 3L * 60 * 60 * 1000
    const val REMINDER_INTERVAL_MS = 6L * 60 * 60 * 1000
    const val AUTO_ATTEMPT_BASE_INTERVAL_MS = 6L * 60 * 60 * 1000
    const val AUTO_ATTEMPT_MAX_INTERVAL_MS = 24L * 60 * 60 * 1000
    const val INSTALL_TIMEOUT_MS = 60L * 60 * 1000

    enum class State(val value: String) {
        AVAILABLE("available"),
        DOWNLOADING("downloading"),
        INSTALLING("installing"),
        ACTION_REQUIRED("actionRequired"),
        FAILED("failed"),
    }

    fun isUpdateAvailable(installedVersion: Long, publishedVersion: Long): Boolean =
        publishedVersion > 0 && publishedVersion > installedVersion

    fun shouldClearPending(installedVersion: Long?, targetVersion: Long, enabled: Boolean = true): Boolean =
        !enabled || (installedVersion != null && targetVersion > 0 && installedVersion >= targetVersion)

    fun autoCheckDue(now: Long, lastCheckAt: Long?): Boolean =
        elapsed(now, lastCheckAt, AUTO_CHECK_INTERVAL_MS)

    fun reminderDue(now: Long, lastAlertAt: Long?): Boolean =
        elapsed(now, lastAlertAt, REMINDER_INTERVAL_MS)

    fun automaticAttemptInterval(attemptCount: Int): Long = when {
        attemptCount <= 1 -> AUTO_ATTEMPT_BASE_INTERVAL_MS
        attemptCount == 2 -> AUTO_ATTEMPT_BASE_INTERVAL_MS * 2
        else -> AUTO_ATTEMPT_MAX_INTERVAL_MS
    }

    fun automaticInstallDue(
        now: Long,
        lastAttemptAt: Long?,
        attemptCount: Int,
        deviceOwner: Boolean,
        state: State,
    ): Boolean = deviceOwner && (state == State.AVAILABLE || state == State.FAILED) &&
        elapsed(now, lastAttemptAt, automaticAttemptInterval(attemptCount))

    fun recoverState(state: State, now: Long, lastAttemptAt: Long?, workerActive: Boolean): State {
        if (workerActive) return state
        if (state == State.DOWNLOADING) return State.FAILED
        if (state == State.INSTALLING && elapsed(now, lastAttemptAt, INSTALL_TIMEOUT_MS)) {
            return State.FAILED
        }
        return state
    }

    private fun elapsed(now: Long, previous: Long?, interval: Long): Boolean {
        if (previous == null) return true
        // A backward wall-clock change must not bypass a persisted rate limit.
        return now >= previous && now - previous >= interval
    }
}