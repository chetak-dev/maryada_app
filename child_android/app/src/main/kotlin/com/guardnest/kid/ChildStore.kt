package com.guardnest.kid

import android.content.Context

/**
 * Remembers which family/child this device is paired to, so it stays paired
 * across relaunches without re-entering a code.
 */
object ChildStore {
    private const val PREFS = "guardnest_kid"
    private const val KEY_FAMILY = "familyId"
    private const val KEY_CHILD = "childId"
    private const val KEY_FAMILY_NAME = "familyName"

    // Legacy keys are read-only until their OS changes have been undone.
    private const val KEY_LOCKBOX = "lockboxActive"
    private const val KEY_LOCKBOX_SINCE = "lockboxSince"
    private const val KEY_LOCKBOX_SUSPENDED = "lockboxSuspended"
    private const val KEY_TEMP_ACCESS = "tempAccess"
    private const val KEY_TEMP_NOTICE = "tempAccessNotice"
    private const val KEY_TEMP_RESTORED = "legacyTempAccessRestoredV1"
    private const val KEY_TEMP_RESTORE_PENDING = "legacyTempAccessRestorePendingV1"
    private const val KEY_LOCKBOX_MIGRATED = "legacyLockboxMigratedV1"
    private const val KEY_SELECTIVE_SUSPENDED = "selectiveSuspendedV1"
    private const val KEY_TEMP_SINCE = "tempAccessSince"
    private const val KEY_TEMP_PAUSED = "tempAccessWasPaused"

    // Versioned, pairing-scoped snapshots distinguish unknown rules from empty rules.
    private const val KEY_RULES_FAMILY = "explicitRulesV1FamilyId"
    private const val KEY_RULES_CHILD = "explicitRulesV1ChildId"
    private const val KEY_FAMILY_BLOCKED = "explicitRulesV1FamilyBlocked"
    private const val KEY_CHILD_BLOCKED = "explicitRulesV1ChildBlocked"
    private const val KEY_CHILD_ALLOWED = "explicitRulesV1ChildAllowed"
    private const val KEY_FAMILY_CONFIRMED = "explicitRulesV1FamilyConfirmed"
    private const val KEY_CHILD_CONFIRMED = "explicitRulesV1ChildConfirmed"
    private const val KEY_RULE_SUSPENSIONS = "explicitRulesV1SuspensionCandidates"

    private val LEGACY_CLEANUP_KEYS = setOf(
        KEY_LOCKBOX, KEY_LOCKBOX_SINCE, KEY_LOCKBOX_SUSPENDED,
        KEY_TEMP_ACCESS, KEY_TEMP_NOTICE, KEY_TEMP_RESTORED, KEY_LOCKBOX_MIGRATED,
        KEY_SELECTIVE_SUSPENDED, KEY_TEMP_SINCE, KEY_TEMP_PAUSED, KEY_TEMP_RESTORE_PENDING,
    )

    // UI theme: "system" (default), "light" or "dark".
    private const val KEY_THEME = "themeMode"

    // Set once this device's `devices/{uid}` registration has been accepted.
    private const val KEY_DEVICE_REGISTERED = "deviceRegistered"

    // The last server-side history wipe this device has honoured locally.
    private const val KEY_HISTORY_CLEARED = "historyClearedAt"
    private const val KEY_USAGE_REPORTED_THROUGH = "usageReportedThrough"
    private const val KEY_SUPPORT_NAME = "supportName"
    private const val KEY_SUPPORT_PHONE = "supportPhone"
    private const val KEY_PROTECTION_MODE = "protectionMode"
    private const val KEY_PROTECTION_UNTIL = "protectionModeUntil"
    private const val KEY_FAMILY_DNS_SET = "familyDnsSetByUs"

    // The name the parent gave this device when generating the pairing code.
    private const val KEY_DEVICE_NAME = "deviceName"

    // Set once the legacy shared `current` activity feeds have been moved onto
    // this device's own per-device documents.
    private const val KEY_REPORTS_MIGRATED = "reportsMigrated"

    // The last point appended to the location trail. Held on disk because the
    // OS restarts the service constantly, and an in-memory copy meant every
    // restart recorded the child's current place again as if it were new.
    private const val KEY_TRAIL_LAT = "trailLat"
    private const val KEY_TRAIL_LNG = "trailLng"
    private const val KEY_TRAIL_AT = "trailAt"

    // When the accessibility service was first seen granted but not running.
    // On disk because an OEM kill usually takes our own service with it.
    private const val KEY_AX_STALL_SINCE = "accessibilityStallSince"

    // The last parent-triggered sync this device has already acted on.
    private const val KEY_SYNC_REQUESTED = "syncRequestedAt"

    // Heartbeat interval the family last published, so a restart keeps the
    // agreed cadence instead of falling back to the default for a cycle.
    private const val KEY_HEARTBEAT_MS = "heartbeatMs"

    /** Call and message history depth, published by the parent. */
    private const val KEY_CALL_HISTORY_MAX = "callHistoryMax"
    private const val KEY_SMS_HISTORY_MAX = "smsHistoryMax"

    // A place the child has arrived at but not yet stayed long enough for it to
    // count as a visit.
    private const val KEY_PENDING_LAT = "pendingLat"
    private const val KEY_PENDING_LNG = "pendingLng"
    private const val KEY_PENDING_AT = "pendingAt"

    // Set once the shared pre-per-device usage document has been cleaned up.
    private const val KEY_LEGACY_USAGE_DROPPED = "legacyUsageDropped"

    /** Packages seen on the last inventory, so a new one can be spotted. */
    private const val KEY_KNOWN_PACKAGES = "knownPackages"

    /** Whether a VPN was up last time we looked, so only changes are alerted. */
    private const val KEY_VPN_ACTIVE = "vpnActive"
    private const val KEY_SAFE_BROWSING = "safeBrowsingEnabled"
    private const val KEY_OTHER_BROWSERS_BLOCKED = "otherBrowsersBlocked"
    private const val KEY_ALLOWED_BROWSERS = "allowedBrowsers"
    private const val KEY_BLOCKED_BROWSERS = "blockedBrowsers"
    private const val KEY_YOUTUBE_IN_BROWSER = "youtubeInBrowserAllowed"
    private const val KEY_ALLOW_INCOGNITO = "allowIncognito"
    private const val KEY_POLICY_EXPIRES = "webPolicyExpiresAt"

    private fun prefs(ctx: Context) =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun themeMode(ctx: Context): String =
        prefs(ctx).getString(KEY_THEME, "system") ?: "system"

    fun setThemeMode(ctx: Context, mode: String) {
        prefs(ctx).edit().putString(KEY_THEME, mode).apply()
    }

    fun save(ctx: Context, familyId: String, childId: String) {
        prefs(ctx).edit()
            .putString(KEY_FAMILY, familyId)
            .putString(KEY_CHILD, childId)
            .apply()
    }

    fun familyId(ctx: Context): String? = prefs(ctx).getString(KEY_FAMILY, null)
    fun childId(ctx: Context): String? = prefs(ctx).getString(KEY_CHILD, null)

    fun deviceRegistered(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_DEVICE_REGISTERED, false)

    fun setDeviceRegistered(ctx: Context, value: Boolean) {
        prefs(ctx).edit().putBoolean(KEY_DEVICE_REGISTERED, value).apply()
    }

    fun historyClearedAt(ctx: Context): Long =
        prefs(ctx).getLong(KEY_HISTORY_CLEARED, 0L)

    fun setHistoryClearedAt(ctx: Context, at: Long) {
        prefs(ctx).edit().putLong(KEY_HISTORY_CLEARED, at).apply()
    }

    /** Last finished day (yyyy-MM-dd) whose usage reached the server. */
    fun usageReportedThrough(ctx: Context): String? =
        prefs(ctx).getString(KEY_USAGE_REPORTED_THROUGH, null)

    fun setUsageReportedThrough(ctx: Context, date: String) {
        prefs(ctx).edit().putString(KEY_USAGE_REPORTED_THROUGH, date).apply()
    }

    /** The site admin's support contact (appConfig/support) as name to phone, kept for offline use. */
    fun supportContact(ctx: Context): Pair<String, String>? {
        val phone = prefs(ctx).getString(KEY_SUPPORT_PHONE, null)?.takeIf { it.isNotBlank() } ?: return null
        val name = prefs(ctx).getString(KEY_SUPPORT_NAME, null)?.takeIf { it.isNotBlank() } ?: "Admin"
        return name to phone
    }

    fun setSupportContact(ctx: Context, name: String?, phone: String?) {
        prefs(ctx).edit()
            .putString(KEY_SUPPORT_NAME, name?.trim())
            .putString(KEY_SUPPORT_PHONE, phone?.trim())
            .apply()
    }

    /** "full" or "light", as set by the parent on the child doc. */
    fun protectionMode(ctx: Context): String = prefs(ctx).getString(KEY_PROTECTION_MODE, null) ?: "full"

    /** When a timed Light protection ends (epoch ms); 0 = until turned off. */
    fun protectionModeUntil(ctx: Context): Long = prefs(ctx).getLong(KEY_PROTECTION_UNTIL, 0L)

    fun setProtectionMode(ctx: Context, mode: String, untilMs: Long) {
        prefs(ctx).edit().putString(KEY_PROTECTION_MODE, mode).putLong(KEY_PROTECTION_UNTIL, untilMs).apply()
    }

    fun familyDnsSetByUs(ctx: Context): Boolean = prefs(ctx).getBoolean(KEY_FAMILY_DNS_SET, false)

    fun setFamilyDnsSetByUs(ctx: Context, set: Boolean) {
        prefs(ctx).edit().putBoolean(KEY_FAMILY_DNS_SET, set).apply()
    }

    fun deviceName(ctx: Context): String =
        prefs(ctx).getString(KEY_DEVICE_NAME, "") ?: ""

    fun setDeviceName(ctx: Context, name: String) {
        prefs(ctx).edit().putString(KEY_DEVICE_NAME, name).apply()
    }

    fun reportsMigrated(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_REPORTS_MIGRATED, false)

    fun setReportsMigrated(ctx: Context, value: Boolean) {
        prefs(ctx).edit().putBoolean(KEY_REPORTS_MIGRATED, value).apply()
    }

    /** The last point written to the location trail: lat, lng and when. */
    fun lastTrailPoint(ctx: Context): Triple<Double, Double, Long>? {
        val p = prefs(ctx)
        if (!p.contains(KEY_TRAIL_LAT)) return null
        return Triple(
            java.lang.Double.longBitsToDouble(p.getLong(KEY_TRAIL_LAT, 0L)),
            java.lang.Double.longBitsToDouble(p.getLong(KEY_TRAIL_LNG, 0L)),
            p.getLong(KEY_TRAIL_AT, 0L),
        )
    }

    fun setLastTrailPoint(ctx: Context, lat: Double, lng: Double, at: Long) {
        prefs(ctx).edit()
            .putLong(KEY_TRAIL_LAT, java.lang.Double.doubleToRawLongBits(lat))
            .putLong(KEY_TRAIL_LNG, java.lang.Double.doubleToRawLongBits(lng))
            .putLong(KEY_TRAIL_AT, at)
            .apply()
    }

    /** 0 when the accessibility service is running normally. */
    fun accessibilityStallSince(ctx: Context): Long =
        prefs(ctx).getLong(KEY_AX_STALL_SINCE, 0L)

    fun setAccessibilityStallSince(ctx: Context, at: Long) {
        prefs(ctx).edit().putLong(KEY_AX_STALL_SINCE, at).apply()
    }

    fun syncRequestedAt(ctx: Context): Long =
        prefs(ctx).getLong(KEY_SYNC_REQUESTED, 0L)

    fun setSyncRequestedAt(ctx: Context, at: Long) {
        prefs(ctx).edit().putLong(KEY_SYNC_REQUESTED, at).apply()
    }

    /** Published heartbeat interval, or [fallback] before one has arrived. */
    fun heartbeatMs(ctx: Context, fallback: Long): Long =
        prefs(ctx).getLong(KEY_HEARTBEAT_MS, fallback)

    fun setHeartbeatMs(ctx: Context, ms: Long) {
        prefs(ctx).edit().putLong(KEY_HEARTBEAT_MS, ms).apply()
    }

    /** History depth published by the parent, kept across restarts. */
    fun callHistoryMax(ctx: Context, fallback: Int): Int =
        prefs(ctx).getInt(KEY_CALL_HISTORY_MAX, fallback)

    fun setCallHistoryMax(ctx: Context, value: Int) {
        prefs(ctx).edit().putInt(KEY_CALL_HISTORY_MAX, value).apply()
    }

    fun smsHistoryMax(ctx: Context, fallback: Int): Int =
        prefs(ctx).getInt(KEY_SMS_HISTORY_MAX, fallback)

    fun setSmsHistoryMax(ctx: Context, value: Int) {
        prefs(ctx).edit().putInt(KEY_SMS_HISTORY_MAX, value).apply()
    }

    /** Candidate place awaiting a dwell, or null when the child is settled. */
    fun pendingPlace(ctx: Context): Triple<Double, Double, Long>? {
        val p = prefs(ctx)
        if (!p.contains(KEY_PENDING_AT)) return null
        return Triple(
            java.lang.Double.longBitsToDouble(p.getLong(KEY_PENDING_LAT, 0L)),
            java.lang.Double.longBitsToDouble(p.getLong(KEY_PENDING_LNG, 0L)),
            p.getLong(KEY_PENDING_AT, 0L),
        )
    }

    fun setPendingPlace(ctx: Context, lat: Double, lng: Double, at: Long) {
        prefs(ctx).edit()
            .putLong(KEY_PENDING_LAT, java.lang.Double.doubleToRawLongBits(lat))
            .putLong(KEY_PENDING_LNG, java.lang.Double.doubleToRawLongBits(lng))
            .putLong(KEY_PENDING_AT, at)
            .apply()
    }

    fun clearPendingPlace(ctx: Context) {
        prefs(ctx).edit()
            .remove(KEY_PENDING_LAT)
            .remove(KEY_PENDING_LNG)
            .remove(KEY_PENDING_AT)
            .apply()
    }

    fun legacyUsageDropped(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_LEGACY_USAGE_DROPPED, false)

    fun setLegacyUsageDropped(ctx: Context, value: Boolean) {
        prefs(ctx).edit().putBoolean(KEY_LEGACY_USAGE_DROPPED, value).apply()
    }

    /** Packages present at the last inventory. Empty before the first one. */
    fun knownPackages(ctx: Context): Set<String> =
        prefs(ctx).getStringSet(KEY_KNOWN_PACKAGES, emptySet()) ?: emptySet()

    fun setKnownPackages(ctx: Context, packages: Set<String>) {
        // SharedPreferences keeps the instance it is handed, so store a copy.
        prefs(ctx).edit().putStringSet(KEY_KNOWN_PACKAGES, HashSet(packages)).apply()
    }

    fun vpnActive(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_VPN_ACTIVE, false)

    internal fun webPolicy(ctx: Context): RawWebPolicy = prefs(ctx).let {
        RawWebPolicy(
            safeBrowsingEnabled = it.getBoolean(KEY_SAFE_BROWSING, true),
            otherBrowsersBlocked = it.getBoolean(KEY_OTHER_BROWSERS_BLOCKED, true),
            allowedBrowsers = it.getStringSet(KEY_ALLOWED_BROWSERS, null)?.toSet().orEmpty(),
            blockedBrowsers = it.getStringSet(KEY_BLOCKED_BROWSERS, null)?.toSet().orEmpty(),
            youtubeInBrowserAllowed = it.getBoolean(KEY_YOUTUBE_IN_BROWSER, false),
            allowIncognito = it.getBoolean(KEY_ALLOW_INCOGNITO, false),
            expiresAt = it.getStringSet(KEY_POLICY_EXPIRES, null).orEmpty().mapNotNull { entry ->
                val split = entry.lastIndexOf('=')
                entry.substring(split + 1).toLongOrNull()?.let { at -> entry.substring(0, split) to at }
            }.toMap(),
        )
    }

    internal fun setWebPolicy(ctx: Context, policy: RawWebPolicy) {
        prefs(ctx).edit()
            .putBoolean(KEY_SAFE_BROWSING, policy.safeBrowsingEnabled)
            .putBoolean(KEY_OTHER_BROWSERS_BLOCKED, policy.otherBrowsersBlocked)
            .putStringSet(KEY_ALLOWED_BROWSERS, HashSet(policy.allowedBrowsers))
            .putStringSet(KEY_BLOCKED_BROWSERS, HashSet(policy.blockedBrowsers))
            .putBoolean(KEY_YOUTUBE_IN_BROWSER, policy.youtubeInBrowserAllowed)
            .putBoolean(KEY_ALLOW_INCOGNITO, policy.allowIncognito)
            .putStringSet(KEY_POLICY_EXPIRES, policy.expiresAt.mapTo(HashSet()) { (k, v) -> "$k=$v" })
            .apply()
    }

    internal fun effectiveWebPolicy(ctx: Context): EffectiveWebPolicy =
        webPolicy(ctx).effective(TrustedClock.now(ctx))

    internal fun browserAccess(ctx: Context): BrowserAccess = effectiveWebPolicy(ctx).browsers

    fun setVpnActive(ctx: Context, value: Boolean) {
        prefs(ctx).edit().putBoolean(KEY_VPN_ACTIVE, value).apply()
    }

    /** The family's display name (shown on the status screen), if known. */
    fun familyName(ctx: Context): String? =
        prefs(ctx).getString(KEY_FAMILY_NAME, null)?.takeIf { it.isNotBlank() }

    fun setFamilyName(ctx: Context, name: String) {
        prefs(ctx).edit().putString(KEY_FAMILY_NAME, name.trim()).apply()
    }

    fun isPaired(ctx: Context): Boolean =
        familyId(ctx) != null && childId(ctx) != null

    /** Drops the pairing and every history captured for that family, so a
     *  re-pair never hands the old family's browsing/chat data to the new one. */
    fun clear(ctx: Context) {
        val p = prefs(ctx)
        val edit = p.edit()
        // Unpairing must not discard unfinished OS cleanup.
        p.all.keys.filterNot { it in LEGACY_CLEANUP_KEYS }.forEach { edit.remove(it) }
        edit.apply()
        WebHistoryStore.init(ctx)
        WebHistoryStore.clearAll()
        YoutubeStore.init(ctx)
        YoutubeStore.clearAll()
        AppCallStore.init(ctx)
        AppCallStore.clearAll()
        MessageStore.init(ctx)
        MessageStore.resetForClear()
    }

    // Only recorded legacy suspensions are eligible for migration.
    fun lockboxSuspended(ctx: Context): Set<String> =
        prefs(ctx).getStringSet(KEY_LOCKBOX_SUSPENDED, emptySet())?.toSet() ?: emptySet()

    fun tempAccess(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_TEMP_ACCESS, false)

    fun tempAccessNotice(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_TEMP_NOTICE, false)

    fun temporaryAccessSince(ctx: Context): Long = prefs(ctx).getLong(KEY_TEMP_SINCE, 0L)

    fun beginTemporaryAccess(ctx: Context): Boolean = prefs(ctx).edit()
        .putBoolean(KEY_TEMP_ACCESS, true)
        .putBoolean(KEY_TEMP_NOTICE, true)
        .putLong(KEY_TEMP_SINCE, System.currentTimeMillis())
        .putBoolean(KEY_TEMP_PAUSED, false)
        .commit()

    fun finishTemporaryAccess(ctx: Context): Boolean = prefs(ctx).edit()
        .remove(KEY_TEMP_ACCESS)
        .remove(KEY_TEMP_NOTICE)
        .remove(KEY_TEMP_SINCE)
        .remove(KEY_TEMP_PAUSED)
        .commit()

    fun markTemporaryAccessPaused(ctx: Context) {
        prefs(ctx).edit().putBoolean(KEY_TEMP_PAUSED, true).apply()
    }

    fun temporaryAccessWasPaused(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_TEMP_PAUSED, temporaryAccessSince(ctx) == 0L)

    fun selectiveSuspensions(ctx: Context): Set<String> =
        prefs(ctx).getStringSet(KEY_SELECTIVE_SUSPENDED, emptySet())?.toSet() ?: emptySet()

    fun saveSelectiveSuspensions(ctx: Context, packages: Set<String>): Boolean =
        prefs(ctx).edit().putStringSet(KEY_SELECTIVE_SUSPENDED, HashSet(packages)).commit()

    fun legacyTempAccessRestored(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_TEMP_RESTORED, false)

    fun markLegacyTempAccessRestored(ctx: Context): Boolean =
        prefs(ctx).edit().putBoolean(KEY_TEMP_RESTORED, true).remove(KEY_TEMP_RESTORE_PENDING).commit()

    fun legacyTemporaryRestorePending(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_TEMP_RESTORE_PENDING, false)

    fun rememberLegacyTemporaryRestore(ctx: Context): Boolean =
        prefs(ctx).edit().putBoolean(KEY_TEMP_RESTORE_PENDING, true).commit()

    fun legacyLockboxMigrated(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_LOCKBOX_MIGRATED, false)

    // Call only after successful suspension cleanup and temporary-state restoration.
    fun finishLegacyLockboxMigration(ctx: Context): Boolean =
        prefs(ctx).edit()
            .remove(KEY_LOCKBOX)
            .remove(KEY_LOCKBOX_SINCE)
            .remove(KEY_LOCKBOX_SUSPENDED)
            .putBoolean(KEY_LOCKBOX_MIGRATED, true)
            .commit()

    internal fun explicitAppRules(ctx: Context): ExplicitAppRulesSnapshot {
        val familyId = familyId(ctx).orEmpty()
        val childId = childId(ctx).orEmpty()
        return try {
            val p = prefs(ctx)
            ExplicitAppRulesSnapshot.restore(
                familyId, childId,
                p.getString(KEY_RULES_FAMILY, null),
                p.getString(KEY_RULES_CHILD, null),
                p.getStringSet(KEY_FAMILY_BLOCKED, null),
                p.getStringSet(KEY_CHILD_BLOCKED, null),
                p.getBoolean(KEY_FAMILY_CONFIRMED, false),
                p.getBoolean(KEY_CHILD_CONFIRMED, false),
                p.getStringSet(KEY_RULE_SUSPENSIONS, emptySet()).orEmpty(),
                p.getStringSet(KEY_CHILD_ALLOWED, null),
            )
        } catch (e: Exception) {
            Diag.warn(ctx, "readExplicitAppRules", e)
            ExplicitAppRulesSnapshot(familyId, childId)
        }
    }

    internal fun saveExplicitAppRules(ctx: Context, rules: ExplicitAppRulesSnapshot): Boolean {
        if (!rules.matches(familyId(ctx), childId(ctx))) return false
        return try {
            val saved = prefs(ctx).edit()
                .putString(KEY_RULES_FAMILY, rules.familyId)
                .putString(KEY_RULES_CHILD, rules.childId)
                .putStringSet(KEY_FAMILY_BLOCKED, rules.familyBlocked?.let { HashSet(it) })
                .putStringSet(KEY_CHILD_BLOCKED, rules.childBlocked?.let { HashSet(it) })
                .putStringSet(KEY_CHILD_ALLOWED, rules.childAllowed?.let { HashSet(it) })
                .putBoolean(KEY_FAMILY_CONFIRMED, rules.familyConfirmed)
                .putBoolean(KEY_CHILD_CONFIRMED, rules.childConfirmed)
                .putStringSet(KEY_RULE_SUSPENSIONS, HashSet(rules.suspensionCandidates))
                .commit()
            if (!saved) Diag.warn(ctx, "saveExplicitAppRules", IllegalStateException("Rules not persisted"))
            saved
        } catch (e: Exception) {
            Diag.warn(ctx, "saveExplicitAppRules", e)
            false
        }
    }
}

// Cached blocks may add protection; only confirmed scopes authorize releases.
internal data class ExplicitAppRulesSnapshot(
    val familyId: String,
    val childId: String,
    val familyBlocked: Set<String>? = null,
    val childBlocked: Set<String>? = null,
    val familyConfirmed: Boolean = false,
    val childConfirmed: Boolean = false,
    val suspensionCandidates: Set<String> = emptySet(),
    // Parent-granted exceptions to family-wide blocks for this child only.
    val childAllowed: Set<String>? = null,
) {
    val blocked: Set<String> get() =
        (familyBlocked.orEmpty() - childAllowed.orEmpty()) + childBlocked.orEmpty()
    val complete: Boolean get() = matches(familyId, childId) &&
        familyConfirmed && childConfirmed && familyBlocked != null && childBlocked != null

    fun matches(familyId: String?, childId: String?): Boolean =
        this.familyId.isNotBlank() && this.childId.isNotBlank() &&
            this.familyId == familyId && this.childId == childId

    fun withFamilySnapshot(blocked: Set<String>, confirmed: Boolean) = copy(
        familyBlocked = if (confirmed) blocked.toSet() else familyBlocked.orEmpty() + blocked,
        familyConfirmed = familyConfirmed || confirmed,
    )

    // A cached snapshot may withdraw exceptions but never grant new ones.
    fun withChildSnapshot(
        blocked: Set<String>,
        confirmed: Boolean,
        allowed: Set<String> = emptySet(),
    ) = copy(
        childBlocked = if (confirmed) blocked.toSet() else childBlocked.orEmpty() + blocked,
        childAllowed = if (confirmed) allowed.toSet() else childAllowed.orEmpty() intersect allowed,
        childConfirmed = childConfirmed || confirmed,
    )

    // A timed exception that has ended stops lifting the family block without waiting for a snapshot.
    fun withoutAllowed(expired: Set<String>) =
        if (childAllowed.isNullOrEmpty() || expired.isEmpty()) this else copy(childAllowed = childAllowed - expired)

    fun legacyReleaseCandidates(
        suspended: Set<String>,
        additionalBlocked: Set<String> = emptySet(),
    ): Set<String>? = if (complete) suspended - blocked - additionalBlocked else null

    companion object {
        fun restore(
            familyId: String,
            childId: String,
            storedFamilyId: String?,
            storedChildId: String?,
            familyBlocked: Set<String>?,
            childBlocked: Set<String>?,
            familyConfirmed: Boolean,
            childConfirmed: Boolean,
            suspensionCandidates: Set<String> = emptySet(),
            childAllowed: Set<String>? = null,
        ): ExplicitAppRulesSnapshot {
            val empty = ExplicitAppRulesSnapshot(familyId, childId)
            if (!empty.matches(storedFamilyId, storedChildId)) return empty
            return empty.copy(
                familyBlocked = familyBlocked?.toSet(),
                childBlocked = childBlocked?.toSet(),
                familyConfirmed = familyConfirmed && familyBlocked != null,
                childConfirmed = childConfirmed && childBlocked != null,
                suspensionCandidates = suspensionCandidates.toSet(),
                childAllowed = childAllowed?.toSet(),
            )
        }
    }
}
