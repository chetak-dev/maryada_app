package com.guardnest.kid

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.app.admin.DevicePolicyManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Geocoder
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import com.google.firebase.Timestamp
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.FieldValue
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.FirebaseFirestoreException
import com.google.firebase.firestore.ListenerRegistration
import com.google.firebase.firestore.MetadataChanges
import com.google.firebase.firestore.QuerySnapshot
import com.google.firebase.firestore.SetOptions
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

/**
 * Always-on enforcement. Keeps the family's screen-time rule applied locally so
 * bedtime/pause work even offline. The rule is kept fresh by a Firestore
 * snapshot listener (which also serves cached data when offline); a timer
 * re-evaluates by local clock and locks the device when it should be locked.
 *
 * Runs as a foreground service so the OS won't kill it. Transparent by design —
 * the persistent notification tells the child GuardNest is active.
 */
class EnforcementService : Service() {

    private val handler = Handler(Looper.getMainLooper())

    /** Content-provider reads (call log, SMS) that must not stall the guards. */
    private val ioExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "maryada-io").apply { isDaemon = true }
    }

    /**
     * Every Firestore snapshot listener we hold. Registering here (instead of a
     * field per listener) means [detachListeners] can never miss one — a missed
     * listener used to keep firing against a cleared [ChildStore] after the
     * parent unpaired the device.
     */
    private val listeners = mutableListOf<ListenerRegistration>()
    private var currentBlocked: Set<String> = emptySet()

    // Either rule scope can block an app; legacy banking flags never override it.
    private var explicitAppRules = ExplicitAppRulesSnapshot("", "")
    private var explicitRulesPersisted = false
    private var installedAccessPackages: Set<String> = emptySet()
    @Volatile private var installedBrowsers: List<Map<String, String>>? = null
    private var monitoringState = AppMonitoringState(accessibility = true, notifications = true)
    private var automaticBlocked: Set<String> = emptySet()
    private var lastAccessCheck = 0L
    private var lastAppliedAutomatic: Set<String>? = null
    private var lastReportedTemporaryAccess: Boolean? = null
    private var appliedWebPolicy: EffectiveWebPolicy? = null
    // Per-child app exceptions with an end time (package -> epoch ms).
    private var childAllowedUntil: Map<String, Long> = emptyMap()
    // Trusted site -> end time, or null when it stays until removed.
    private var trustedDomains: Map<String, Long?> = emptyMap()

    @Volatile
    private var rule = ScreenTimeRule()

    private var foregroundShown = true

    private val tick = object : Runnable {
        override fun run() {
            applyForegroundState()
            // Heartbeat first, and wrap everything so one failing task can never
            // kill the loop (which would make the parent show the child offline).
            try {
                Pairing.ensureDeviceRegistered(this@EnforcementService)
                syncProtectionMode()
                guardAccessibility()
                heartbeat()
                checkUsageLimits()
                enforce()
                VpnWatch.check(this@EnforcementService)
                reportLocation()
                reportWebHistory()
                reportCallHistory()
                reportSmsHistory()
                reportMessages()
                reportYoutubeHistory()
                reportAppCalls()
                reportUsage()
                restoreTemporaryAccessIfRecovered(this@EnforcementService)
                applyWebPolicy()
                applyTrustedDomains()
                expireChildExceptions()
                applyMergedAppRules()
                TempAccessNotice.sync(this@EnforcementService)
                UpdateReminder.sync(this@EnforcementService)
                SetupNotice.sync(this@EnforcementService)
                checkForUpdate()
                syncUpdateLock()
            } catch (t: Throwable) {
                // Never let one failing task kill the loop, but do record it — a
                // silent failure here used to be invisible on a remote device.
                Diag.warn(this@EnforcementService, "tick", t)
            } finally {
                handler.postDelayed(this, EVAL_INTERVAL_MS)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        startAsForeground()
        ProtectionMode.load(this)
        applyWebPolicy()
        explicitAppRules = ChildStore.explicitAppRules(this)
        currentBlocked = explicitAppRules.blocked + explicitAppRules.suspensionCandidates
        BlockedApps.packages = explicitAppRules.blocked
        applyMergedAppRules()
        YoutubeStore.init(this)
        WebHistoryStore.init(this)
        MessageStore.init(this)
        AppCallStore.init(this)
        // Devices paired by an older build have no `devices/{uid}` record, which
        // the security rules now require before this device may read the
        // family's rules. Register before attaching the listeners.
        Pairing.ensureDeviceRegistered(this)
        attachRuleListener()
        attachAppRulesListener()
        attachChildAppRulesListener()
        attachWebFilterListener()
        attachContentFilterListener()
        attachWebPolicyListener()
        attachAlertPolicyListener()
        attachChildDocListener()
        attachReportingListener()
        registerPackageChanges()
        DeviceLockdown.applyTamperProtection(this)
        reportInstalledApps()
        migrateLegacyReports()
        handler.post(tick)
        handler.post(lockGuard)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        applyForegroundState()
        handler.post {
            syncAppAccess(force = true)
            guardForeground()
        }
        return START_STICKY // restart if the OS kills us
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        handler.removeCallbacks(tick)
        handler.removeCallbacks(lockGuard)
        cancelFreshFix()
        ioExecutor.shutdownNow()
        detachListeners()
        unregisterPackageChanges()
        LockOverlay.hide(this, force = true)
        super.onDestroy()
    }

    /** Removes every registered snapshot listener. Safe to call more than once. */
    @Synchronized
    private fun detachListeners() {
        for (registration in listeners) {
            try {
                registration.remove()
            } catch (e: Exception) {
                Diag.warn(this, "detachListener", e)
            }
        }
        listeners.clear()
    }

    /** Tracks a listener so [detachListeners] will tear it down. */
    @Synchronized
    private fun track(registration: ListenerRegistration) {
        listeners.add(registration)
    }

    /**
     * Re-reports the installed app list when an app is installed or uninstalled,
     * so the parent's app list stays in sync (e.g. removed apps disappear).
     */
    private var packageReceiver: BroadcastReceiver? = null

    private fun registerPackageChanges() {
        if (packageReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                reportInstalledApps()
            }
        }
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_PACKAGE_ADDED)
            addAction(Intent.ACTION_PACKAGE_REMOVED)
            addAction(Intent.ACTION_PACKAGE_FULLY_REMOVED)
            addDataScheme("package")
        }
        try {
            registerReceiver(receiver, filter)
            packageReceiver = receiver
        } catch (e: Exception) {
            Diag.warn(this, "registerPackageChanges", e)
        }
    }

    private fun unregisterPackageChanges() {
        packageReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (e: Exception) {
                Diag.warn(this, "unregisterPackageChanges", e)
            }
        }
        packageReceiver = null
    }

    /**
     * Watches this device's own child doc. If the parent removes the device (the
     * doc is deleted), the child unpairs itself. The heartbeat's permission-denied
     * failure is the reliable backstop when rules hide the delete event.
     */
    private fun attachChildDocListener() {
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        track(
            FirebaseFirestore.getInstance()
                .collection("families").document(familyId)
                .collection("children").document(childId)
                .addSnapshotListener { snap, e ->
                    if (e != null) {
                        Diag.warn(this, "childDocListener", e)
                        return@addSnapshotListener
                    }
                    if (snap != null && !snap.exists() && !snap.metadata.isFromCache) {
                        unpair()
                        return@addSnapshotListener
                    }
                    // The parent removed this installation. Their revoke marks
                    // our entry in the profile's devices map.
                    val uid = FirebaseAuth.getInstance().currentUser?.uid
                    if (uid != null &&
                        snap?.get("devices.$uid.revoked") == true
                    ) {
                        unpair()
                        return@addSnapshotListener
                    }
                    // A site-admin wipe stamps the child doc. Honour it locally:
                    // drop buffered history and the chat dedup set, so on-screen
                    // chats are re-captured and deleted history isn't resurrected
                    // from this device's local copies on the next flush.
                    val clearedAt =
                        snap?.getTimestamp("historyClearedAt")?.toDate()?.time ?: 0L
                    if (clearedAt > 0L &&
                        clearedAt != ChildStore.historyClearedAt(this)
                    ) {
                        ChildStore.setHistoryClearedAt(this, clearedAt)
                        MessageStore.resetForClear()
                        WebHistoryStore.clearAll()
                        YoutubeStore.clearAll()
                        AppCallStore.clearAll()
                        // Calls and SMS are read fresh from the phone, not from
                        // a local buffer, so there is nothing to drop - but the
                        // unchanged-content guard still held the last digest.
                        // With the cloud copy deleted and the phone's own log
                        // unchanged, the two matched and the device never wrote
                        // again, leaving the feed permanently empty.
                        lastCallDigest = 0
                        lastSmsDigest = 0
                        // Today's usage is re-sent from the wipe onward.
                        usageDigests.clear()
                        lastUsageReport = 0L
                        android.util.Log.i(
                            "Maryada", "history wipe honoured ($clearedAt)")
                    }
                    if (snap != null && snap.exists()) {
                        val mode = snap.getString("protectionMode") ?: "full"
                        val until = snap.getTimestamp("protectionModeUntil")?.toDate()?.time ?: 0L
                        if (mode != ChildStore.protectionMode(this) || until != ChildStore.protectionModeUntil(this)) {
                            ChildStore.setProtectionMode(this, mode, until)
                            syncProtectionMode()
                        }
                    }
                    // The parent tapped Sync. Nothing can wake a device that is
                    // asleep, but one that is reachable should report now
                    // instead of at the end of its next throttle window.
                    val syncAt =
                        snap?.getTimestamp("syncRequestedAt")?.toDate()?.time ?: 0L
                    if (syncAt > 0L && syncAt != ChildStore.syncRequestedAt(this)) {
                        ChildStore.setSyncRequestedAt(this, syncAt)
                        reportEverythingNow()
                    }
                }
        )
    }

    // Light protection changes which apps are locked and what the parent sees.
    private fun syncProtectionMode() {
        if (!ProtectionMode.sync(this)) return
        Permissions.invalidateCache()
        lastLimitCheck = 0L
        checkUsageLimits()
        applyMergedAppRules()
        enforce()
        lastHeartbeat = 0L
        heartbeat()
    }

    /** Drops every reporting throttle so the next tick sends a full update. */
    private fun reportEverythingNow() {
        lastHeartbeat = 0L
        lastWebHistoryReport = 0L
        lastCallReport = 0L
        lastSmsReport = 0L
        lastMessagesReport = 0L
        lastYoutubeReport = 0L
        lastAppCallReport = 0L
        lastLocationReport = 0L
        lastUsageReport = 0L
        usageDigests.clear()
        // A sync is the parent asking to see everything now, so the
        // unchanged-content guards must not hold the last state back.
        lastCallDigest = 0
        lastSmsDigest = 0
        handler.post {
            try {
                heartbeat()
                reportInstalledApps()
                reportWebHistory()
                reportCallHistory()
                reportSmsHistory()
                reportMessages()
                reportYoutubeHistory()
                reportAppCalls()
                reportUsage()
            } catch (t: Throwable) {
                Diag.warn(this, "syncNow", t)
            }
        }
    }

    /** Clears local pairing, stops the filter, and shuts the service down. */
    private fun unpair() {
        handler.removeCallbacks(tick)
        handler.removeCallbacks(lockGuard)
        detachListeners()
        unregisterPackageChanges()
        LockOverlay.hide(this, force = true)
        // The parent removed this device -> allow it to be uninstalled again.
        DeviceLockdown.releaseForRemoval(this)
        ProtectionMode.restoreDns(this)
        Pairing.unregisterDevice(this)
        WebFilterVpnService.stop(this)
        ChildStore.clear(this)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun attachRuleListener() {
        val familyId = ChildStore.familyId(this) ?: return
        track(
            FirebaseFirestore.getInstance()
                .collection("families").document(familyId)
                .collection("rules").document("screenTime")
                .addSnapshotListener { snap, e ->
                    if (e != null) {
                        Diag.warn(this, "ruleListener", e)
                        return@addSnapshotListener
                    }
                    if (snap != null && snap.exists()) {
                        fun i(k: String, d: Int) = (snap.get(k) as? Number)?.toInt() ?: d
                        rule = ScreenTimeRule(
                            dailyLimitMinutes = Pairing.explicitDailyLimit(
                                snap.getBoolean("dailyLimitEnabled"), i("dailyLimitMinutes", 0),
                            ),
                            bedtimeEnabled = snap.getBoolean("bedtimeEnabled") ?: false,
                            bedtimeStart = i("bedtimeStart", 21 * 60),
                            bedtimeEnd = i("bedtimeEnd", 7 * 60),
                            paused = snap.getBoolean("paused") ?: false,
                        )
                        // React immediately when the parent pauses/unpauses.
                        lastLimitCheck = 0
                        enforce()
                    }
                }
        )
    }

    /** Follows the reporting budget the parent derives from the family size. */
    private fun attachReportingListener() {
        heartbeatMs = ChildStore.heartbeatMs(this, DEFAULT_HEARTBEAT_MS)
            .coerceIn(MIN_HEARTBEAT_MS, MAX_HEARTBEAT_MS)
        callHistoryMax = ChildStore.callHistoryMax(this, CallLogReporter.DEFAULT_MAX)
            .coerceIn(MIN_CALL_HISTORY, MAX_CALL_HISTORY)
        smsHistoryMax = ChildStore.smsHistoryMax(this, SmsReader.DEFAULT_MAX)
            .coerceIn(MIN_SMS_HISTORY, MAX_SMS_HISTORY)
        val familyId = ChildStore.familyId(this) ?: return
        track(
            FirebaseFirestore.getInstance()
                .collection("families").document(familyId)
                .collection("rules").document("reporting")
                .addSnapshotListener { snap, e ->
                    if (e != null) {
                        Diag.warn(this, "reportingListener", e)
                        return@addSnapshotListener
                    }
                    if (snap == null) return@addSnapshotListener
                    (snap.get("heartbeatMs") as? Number)?.toLong()?.let { published ->
                        val next = published.coerceIn(MIN_HEARTBEAT_MS, MAX_HEARTBEAT_MS)
                        if (next != heartbeatMs) {
                            heartbeatMs = next
                            ChildStore.setHeartbeatMs(this, next)
                        }
                    }
                    // A longer history is not more writes - it is more bytes on
                    // every write, re-read by every guardian watching. Never
                    // trust the published number raw.
                    (snap.get("callHistoryCap") as? Number)?.toInt()?.let { published ->
                        val next = published.coerceIn(MIN_CALL_HISTORY, MAX_CALL_HISTORY)
                        if (next != callHistoryMax) {
                            callHistoryMax = next
                            ChildStore.setCallHistoryMax(this, next)
                            lastCallDigest = 0
                        }
                    }
                    (snap.get("smsHistoryCap") as? Number)?.toInt()?.let { published ->
                        val next = published.coerceIn(MIN_SMS_HISTORY, MAX_SMS_HISTORY)
                        if (next != smsHistoryMax) {
                            smsHistoryMax = next
                            ChildStore.setSmsHistoryMax(this, next)
                            lastSmsDigest = 0
                        }
                    }
                }
        )
    }

    private fun enforce() {
        val scheduled = !ProtectionMode.light && ScreenGuard.shouldLock(
            rule.paused, rule.bedtimeEnabled, rule.bedtimeStart, rule.bedtimeEnd
        )
        val lock = scheduled || ScreenGuard.limitReached
        // Pause / bedtime block ALL apps (enforced live by the accessibility
        // service) but leave the phone usable for emergency calls — we no longer
        // freeze the whole device behind a full-screen overlay.
        ScreenGuard.locked = lock
        ScreenGuard.label = when {
            rule.paused -> "paused"
            scheduled -> "resting (bedtime)"
            else -> "out of screen time"
        }
        ScreenGuard.lockTitle = when {
            rule.paused -> "Paused"
            scheduled -> "Bedtime"
            else -> "Time's up"
        }
        ScreenGuard.lockSubtitle = when {
            rule.paused -> "Your device is paused by your parent."
            scheduled -> "It's rest time \uD83C\uDF19\n" +
                "Bedtime: ${fmtTime(rule.bedtimeStart)} \u2013 ${fmtTime(rule.bedtimeEnd)}\n" +
                "Ask your parent if you need the phone."
            else -> "You've used today's ${UsageLimits.describe(rule.dailyLimitMinutes)} of screen time.\n" +
                "Apps open again tomorrow. Calls still work."
        }
        if (!lock) guardForeground()
    }

    private var lastLimitCheck = 0L
    private var limitCheckInFlight = false
    private var familyAppLimits: Map<String, Int> = emptyMap()
    private var childAppLimits: Map<String, Int> = emptyMap()

    // Only limits a parent set explicitly; today's use is re-read each minute.
    private fun checkUsageLimits() {
        val now = System.currentTimeMillis()
        if (limitCheckInFlight || now - lastLimitCheck < LIMIT_CHECK_MS) return
        lastLimitCheck = now
        val total = rule.dailyLimitMinutes
        val apps = UsageLimits.merge(familyAppLimits, childAppLimits)
        if (ProtectionMode.light || (total <= 0 && apps.isEmpty())) {
            applyLimitVerdict(UsageLimits.NONE)
            return
        }
        limitCheckInFlight = true
        ioExecutor.execute {
            val verdict = try {
                UsageReporter.todayForLimits(this)?.let { UsageLimits.evaluate(total, apps, it) }
            } catch (t: Throwable) {
                Diag.warn(this, "usageLimits", t)
                null
            }
            handler.post {
                limitCheckInFlight = false
                if (verdict != null) applyLimitVerdict(verdict)
            }
        }
    }

    private fun applyLimitVerdict(verdict: UsageLimits.Verdict) {
        if (verdict.totalReached == ScreenGuard.limitReached && verdict.overApps == ScreenGuard.overLimitApps) return
        ScreenGuard.limitReached = verdict.totalReached
        ScreenGuard.overLimitApps = verdict.overApps
        enforce()
        if (ScreenGuard.locked) guardForeground()
    }

    // Every published update is mandatory; the lock lifts once it is installed.
    private fun syncUpdateLock() {
        val required = ChildStore.isPaired(this) && UpdateReminder.mandatoryPending(this)
        if (required == ScreenGuard.updateRequired) return
        ScreenGuard.updateRequired = required
        if (required) guardForeground() else LockOverlay.hide(this, force = true)
    }

    private var lastHeartbeat = 0L

    /**
     * How often to report being alive. The parent derives this from how many
     * profiles share the family's daily write allowance, so a small household
     * gets a fresh screen and a large one still fits inside the free tier.
     */
    @Volatile
    private var heartbeatMs = DEFAULT_HEARTBEAT_MS

    /** How many calls and messages this device keeps in the cloud. */
    @Volatile
    private var callHistoryMax = CallLogReporter.DEFAULT_MAX

    @Volatile
    private var smsHistoryMax = SmsReader.DEFAULT_MAX

    /** Periodically tells the parent this device is online (throttled). */
    private fun heartbeat() {
        val now = System.currentTimeMillis()
        // Report often once removable, so the parent can tell an uninstall from a quiet phone.
        val interval = if (DeviceLockdown.isAdminActive(this)) heartbeatMs
            else minOf(heartbeatMs, MIN_HEARTBEAT_MS)
        if (now - lastHeartbeat < interval) return
        lastHeartbeat = now
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        val payload = mutableMapOf<String, Any?>(
            "online" to true,
            "lastSeenAt" to FieldValue.serverTimestamp(),
            // Live protection status, so the parent always knows whether
            // monitoring is intact — even between the once-in-a-few-days
            // check-ins. permissionsOk was previously only set at pairing.
            "protections" to protectionsMap(),
            "permissionsOk" to Permissions.allGranted(this),
            "safeBrowsingEnabled" to WebFilter.enabled,
            "lockboxActive" to false,
            "lockboxSince" to null,
            "temporaryAccessActive" to ChildStore.tempAccess(this),
            "temporaryAccessSince" to ChildStore.temporaryAccessSince(this).takeIf { it > 0L }?.let { Date(it) },
            "permissionLockedApps" to automaticBlocked.filter {
                AppAccessPolicy.reason(it, packageName, emptySet(), monitoringState) != AppRestriction.OTHER_BROWSER
            },
            "deviceOwner" to DeviceLockdown.isDeviceOwner(this),
            // Not "protectionMode": that field is the parent's request on the same doc.
            "activeProtectionMode" to if (ProtectionMode.light) "light" else "full",
            "privateDns" to ProtectionMode.privateDnsHost(this),
            "familyDns" to ProtectionMode.familyDnsOn(this),
            "selectiveLockEnforcementAvailable" to (DeviceLockdown.isDeviceOwner(this) ||
                (Permissions.hasUsageAccess(this) && Permissions.hasOverlay(this)) ||
                (Permissions.hasAccessibility(this) && Permissions.accessibilityBound(this))),
            // Installed app version, so the parent can spot devices that
            // haven't taken the latest OTA update.
            "appVersionCode" to appVersionCode(),
            "appVersionName" to appVersionName(),
            // Exactly what the child's own screen shows, so both agree.
            "appVersionLabel" to AppUpdater.versionLabel(this),
        )
        // Surface the most recent internal failure so a device that has quietly
        // stopped working is visible in the admin app instead of just looking OK.
        val lastError = Diag.lastError(this)
        val reportedAt = Diag.lastErrorAt(this)
        if (lastError != null) {
            payload["lastError"] = lastError
            payload["lastErrorAt"] = Date(reportedAt)
        } else {
            // A merge write does not remove old fields unless we explicitly
            // clear them, which left resolved errors visible forever.
            payload["lastError"] = null
            payload["lastErrorAt"] = null
        }
        // The current position rides along here instead of paying for its own
        // write; the map's "updated" time stays honest because this runs on a
        // timer whether the child has moved or not.
        val lat = fixLat
        val lng = fixLng
        if (lat != null && lng != null) {
            payload["lat"] = lat
            payload["lng"] = lng
            payload["locationAccuracy"] = fixAccuracy
            payload["locationUpdatedAt"] =
                if (fixAt > 0L) Timestamp(Date(fixAt)) else FieldValue.serverTimestamp()
            fixAddress?.let { payload["address"] = it }
        }
        // This device's own copy, under its uid, so a profile can hold several
        // devices without them overwriting each other's state. It rides in the
        // same write as the profile fields: a merge only touches `devices.<uid>`,
        // so one heartbeat is one write instead of two.
        deviceRecord(payload)?.let { (uid, record) ->
            payload["devices"] = mapOf(uid to record)
        }
        FirebaseFirestore.getInstance()
            .collection("families").document(familyId)
            .collection("children").document(childId)
            .set(payload, SetOptions.merge())
            .addOnSuccessListener {
                // This write reaching Firestore is proof the device is fine, so
                // the failure it just reported is history: drop it and the next
                // heartbeat clears it on the parent's side too.
                Diag.clearResolved(this, reportedAt)
            }
            .addOnFailureListener { e ->
                // The parent removed this device -> our write is rejected. Unpair.
                if (e is FirebaseFirestoreException &&
                    e.code == FirebaseFirestoreException.Code.PERMISSION_DENIED
                ) {
                    unpair()
                } else {
                    Diag.warn(this, "heartbeat", e)
                }
            }
    }

    /**
     * This device's entry for the profile's `devices` map: the heartbeat fields
     * plus what identifies the machine. Null before the device has signed in.
     */
    private fun deviceRecord(payload: Map<String, Any?>): Pair<String, Map<String, Any?>>? {
        val uid = FirebaseAuth.getInstance().currentUser?.uid ?: return null
        val record = payload.toMutableMap()
        record.putAll(UpdateReminder.status(this))
        record["platform"] = "android"
        record["deviceUid"] = uid
        record["deviceModel"] = "${Build.MANUFACTURER} ${Build.MODEL}"
        val displayName = ChildStore.deviceName(this)
        if (displayName.isNotEmpty()) record["displayName"] = displayName
        // How much of each category list this device actually holds. A list
        // that never downloaded used to look exactly like one that did.
        record["filterLists"] = CategoryFeed.sizes()
        // Lets the site admin see and choose every browser found across devices.
        installedBrowsers?.let { record["browsers"] = it }
        CategoryFeed.refreshedAt().values.maxOrNull()?.let {
            record["filterListsAt"] = Date(it)
        }
        return uid to record
    }

    /** Live grant state of each required protection (true == granted). */
    private fun protectionsMap(): Map<String, Boolean> = mapOf(
        "safeBrowsing" to WebFilter.enabled,
        "accessibility" to Permissions.hasAccessibility(this),
        // Granted but not running. Vivo/Oppo/Xiaomi kill the accessibility
        // service without clearing its switch, so monitoring is dead while the
        // parent's screen still says "Protected". Only reported once the repair
        // attempts have had their grace period — a kill that heals in seconds
        // is not something to put in front of a parent.
        "monitoring" to Permissions.accessibilityOk(this),
        "notificationAccess" to Permissions.hasNotificationAccess(this),
        "usageAccess" to Permissions.hasUsageAccess(this),
        "callLog" to Permissions.hasCallLog(this),
        "sms" to Permissions.hasSms(this),
        "battery" to Permissions.hasBatteryExemption(this),
        "deviceAdmin" to Permissions.hasDeviceAdmin(this),
        "overlay" to Permissions.hasOverlay(this),
    )

    // Repair only a service whose accessibility grant is still present.
    private fun guardAccessibility() {
        if (!ChildStore.isPaired(this)) return
        if (!Permissions.hasAccessibility(this)) return
        if (Permissions.accessibilityBound(this)) return
        if (ChildStore.tempAccess(this)) return
        if (AccessibilityGuard.recover(this)) {
            Permissions.invalidateCache()
        }
    }

    /** The installed app's versionCode (reported to the parent via heartbeat). */
    private fun appVersionCode(): Long = try {
        val info = packageManager.getPackageInfo(packageName, 0)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode
        else @Suppress("DEPRECATION") info.versionCode.toLong()
    } catch (_: Exception) {
        0L
    }

    /** The installed app's versionName, e.g. "1.0.4". */
    private fun appVersionName(): String = try {
        packageManager.getPackageInfo(packageName, 0).versionName ?: ""
    } catch (_: Exception) {
        ""
    }

    private var lastLocationReport = 0L
    private var lastUpdateCheck = 0L

    // Latest fix, written out with the next heartbeat rather than as a write of
    // its own. A stationary child would otherwise cost a write every cycle to
    // say nothing had changed.
    @Volatile private var fixLat: Double? = null
    @Volatile private var fixLng: Double? = null
    @Volatile private var fixAccuracy: Double = 0.0
    @Volatile private var fixAddress: String? = null
    @Volatile private var fixAt: Long = 0L

    /** Periodically checks for a remotely-published app update (OTA). */
    private fun checkForUpdate() {
        val now = System.currentTimeMillis()
        if (now - lastUpdateCheck < UPDATE_CHECK_MS) return
        lastUpdateCheck = now
        AppUpdater.checkAndUpdate(this)
    }

    /**
     * Reports the device's location to the parent (throttled). Uses the
     * framework LocationManager (no extra libraries). Silently skips when the
     * location permission isn't granted or device location is off.
     */
    private fun reportLocation() {
        val now = System.currentTimeMillis()
        if (now - lastLocationReport < LOCATION_MS) return
        val fine = checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        val coarse = checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        if (!fine && !coarse) return

        val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager

        // 1) Report any cached fix right away.
        val cached: Location? = try {
            lm.getProviders(true)
                .mapNotNull { p -> runCatching { lm.getLastKnownLocation(p) }.getOrNull() }
                .maxByOrNull { it.time }
        } catch (_: SecurityException) {
            null
        }
        if (cached != null) writeLocation(cached)

        // 2) Also request a fresh fix (covers the case where there's no cache yet).
        requestFreshFix(lm)
    }

    /** Asks the OS for a single fresh location and reports it when it arrives. */
    private fun requestFreshFix(lm: LocationManager) {
        // One request at a time: indoors, a fix may never come, and a new
        // listener every cycle on top of the old ones kept the GPS running.
        if (fixListener != null) return
        val providers = lm.getProviders(true).filter {
            it == LocationManager.GPS_PROVIDER || it == LocationManager.NETWORK_PROVIDER
        }
        if (providers.isEmpty()) return
        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                cancelFreshFix()
                writeLocation(location)
            }

            @Deprecated("Required on older APIs")
            override fun onStatusChanged(p: String?, status: Int, extras: Bundle?) {}
            override fun onProviderEnabled(provider: String) {}
            override fun onProviderDisabled(provider: String) {}
        }
        fixListener = listener
        try {
            for (provider in providers) {
                lm.requestLocationUpdates(provider, 0L, 0f, listener, Looper.getMainLooper())
            }
            handler.postDelayed(fixTimeout, FIX_TIMEOUT_MS)
        } catch (_: SecurityException) {
            cancelFreshFix()
        } catch (_: Exception) {
            cancelFreshFix()
        }
    }

    private var fixListener: LocationListener? = null
    private val fixTimeout = Runnable { cancelFreshFix() }

    private fun cancelFreshFix() {
        handler.removeCallbacks(fixTimeout)
        val listener = fixListener ?: return
        fixListener = null
        try {
            (getSystemService(Context.LOCATION_SERVICE) as LocationManager)
                .removeUpdates(listener)
        } catch (_: Exception) {
        }
    }

    /**
     * Takes a location fix. The current position is NOT written here — it rides
     * along with the next heartbeat, which already writes the child document,
     * so tracking costs no writes of its own. Only a genuine new place is
     * appended to the trail.
     */
    private fun writeLocation(loc: Location) {
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        lastLocationReport = System.currentTimeMillis()
        val lat = loc.latitude
        val lng = loc.longitude
        val acc = loc.accuracy.toDouble()
        // A cached fix can be hours old; stamping it with the report time told
        // the parent the child was somewhere "just now".
        val fixedAt = if (loc.time > 0L) loc.time else System.currentTimeMillis()

        Thread {
            val address = reverseGeocode(lat, lng)
            fixLat = lat
            fixLng = lng
            fixAccuracy = acc
            fixAddress = address
            fixAt = fixedAt
            val childRef = FirebaseFirestore.getInstance()
                .collection("families").document(familyId)
                .collection("children").document(childId)

            if (shouldRecordPlace(lat, lng, loc.accuracy)) {
                ChildStore.setLastTrailPoint(this, lat, lng, System.currentTimeMillis())
                ChildStore.clearPendingPlace(this)
                val point = hashMapOf<String, Any>(
                    "lat" to lat,
                    "lng" to lng,
                    "locationAccuracy" to acc,
                    "at" to Timestamp(Date(fixedAt)),
                )
                if (address != null) point["address"] = address
                childRef.collection("locationHistory").add(point)
            }
        }.start()
    }

    /**
     * Whether this fix is a place worth keeping, rather than another reading of
     * somewhere already recorded.
     *
     * A plain "every 30 minutes, if it moved" rule filled the trail with the
     * same place over and over: GPS drifts, a network fix can be a kilometre
     * wide, and a child passing a road on the bus is not somewhere they went.
     * So a new place has to be BOTH far enough away AND somewhere they actually
     * stayed — the child has to still be there on a later fix before it counts.
     * A large jump is recorded straight away, because waiting to confirm a
     * different town would just lose the journey.
     */
    private fun shouldRecordPlace(lat: Double, lng: Double, accuracy: Float): Boolean {
        val last = ChildStore.lastTrailPoint(this)
        if (last == null) {
            ChildStore.clearPendingPlace(this)
            return true
        }
        val moved = distanceTo(last.first, last.second, lat, lng)
        // Never trust a move smaller than the fix's own margin of error.
        val threshold = maxOf(HISTORY_MIN_DISTANCE_M, accuracy)
        if (moved <= threshold) {
            ChildStore.clearPendingPlace(this)
            return false
        }
        if (moved >= HISTORY_TELEPORT_M) return true

        val now = System.currentTimeMillis()
        val pending = ChildStore.pendingPlace(this)
        // Somewhere new, or somewhere different from the last candidate: start
        // the clock rather than recording a place still being passed through.
        if (pending == null ||
            distanceTo(pending.first, pending.second, lat, lng) > threshold
        ) {
            ChildStore.setPendingPlace(this, lat, lng, now)
            return false
        }
        return now - pending.third >= HISTORY_DWELL_MS
    }

    private fun distanceTo(
        fromLat: Double,
        fromLng: Double,
        toLat: Double,
        toLng: Double,
    ): Float {
        val results = FloatArray(1)
        Location.distanceBetween(fromLat, fromLng, toLat, toLng, results)
        return results[0]
    }

    /**
     * Turns coordinates into a short human-readable place name (best effort).
     *
     * The lookup is a network call behind a system service, so it fails on a
     * flaky connection. It used to give up on the first failure without a
     * word, and because the history point is written straight afterwards that
     * place stayed bare coordinates for good — so it is worth a few tries.
     */
    private fun reverseGeocode(lat: Double, lng: Double): String? {
        if (!Geocoder.isPresent()) return null
        for (attempt in 0 until GEOCODE_ATTEMPTS) {
            try {
                @Suppress("DEPRECATION")
                val results =
                    Geocoder(this, Locale.getDefault()).getFromLocation(lat, lng, 3)
                if (!results.isNullOrEmpty()) {
                    placeNameOf(results)?.let { return it }
                    return null // Answered, but with nothing worth showing.
                }
            } catch (e: Exception) {
                // Not Diag.warn: a missed place name is not a device fault and
                // must not raise the parent's "device hit an error" card.
                android.util.Log.w("Maryada", "reverseGeocode attempt $attempt", e)
            }
            if (attempt < GEOCODE_ATTEMPTS - 1) {
                try {
                    Thread.sleep(GEOCODE_RETRY_MS)
                } catch (_: InterruptedException) {
                    return null
                }
            }
        }
        return null
    }

    /** The most human of the returned addresses, or null if none reads as a place. */
    private fun placeNameOf(results: List<android.location.Address>): String? {
        // Prefer the result that yields real place words — the first one is
        // often just a Plus Code ("34WG+P26") with no street or area.
        for (addr in results) {
            val feature = addr.featureName
                ?.takeUnless { isPlusCode(it) || it == addr.thoroughfare }
            val parts = listOfNotNull(
                feature,
                addr.thoroughfare,
                addr.subLocality,
                addr.locality ?: addr.subAdminArea,
            ).map { it.trim() }.filter { it.isNotEmpty() }.distinct()
            if (parts.isNotEmpty()) return parts.take(3).joinToString(", ")
        }
        val line = results.firstOrNull()?.getAddressLine(0) ?: return null
        // Last resort: strip the leading Plus Code token from the full line
        // ("34WG+P26 Hyderabad, Telangana" -> "Hyderabad, Telangana").
        return line.split(' ')
            .dropWhile { isPlusCode(it.trim(',')) }
            .joinToString(" ")
            .ifBlank { line }
    }

    /** True for Open Location Codes like "34WG+P26" — not a place name. */
    private fun isPlusCode(s: String): Boolean =
        Regex("^[23456789CFGHJMPQRVWX]{4,8}\\+[23456789CFGHJMPQRVWX]{2,4}$", RegexOption.IGNORE_CASE)
            .matches(s.trim())

    private var lastWebHistoryReport = 0L

    /**
     * Reports the child's web history (real sites visited from the browser
     * address bar + blocked attempts from the DNS filter). Throttled, and only
     * when there's new data.
     */
    /**
     * This device's document for an activity feed. Every device used to share
     * one `current` doc per feed, so a second device silently overwrote the
     * first's history — and the parent could never tell them apart.
     */
    private fun reportDoc(
        familyId: String,
        childId: String,
        collection: String,
    ) = FirebaseFirestore.getInstance()
        .collection("families").document(familyId)
        .collection("children").document(childId)
        .collection(collection)
        .document(FirebaseAuth.getInstance().currentUser?.uid ?: "current")

    /** Moves any legacy shared `current` feed onto this device, once. */
    private fun migrateLegacyReports() {
        if (ChildStore.reportsMigrated(this)) return
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        val uid = FirebaseAuth.getInstance().currentUser?.uid ?: return
        ChildStore.setReportsMigrated(this, true)
        val db = FirebaseFirestore.getInstance()
        for (feed in REPORT_FEEDS) {
            val col = db.collection("families").document(familyId)
                .collection("children").document(childId)
                .collection(feed)
            col.document("current").get()
                .addOnSuccessListener { snap ->
                    val data = snap.data ?: return@addOnSuccessListener
                    col.document(uid).set(data, SetOptions.merge())
                        .addOnSuccessListener { col.document("current").delete() }
                }
                .addOnFailureListener { Diag.warn(this, "migrateReports:$feed", it) }
        }
    }

    private fun reportWebHistory() {
        val now = System.currentTimeMillis()
        if (now - lastWebHistoryReport < WEBHISTORY_MS) return
        if (!WebHistoryStore.hasChanges()) return
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        val (visited, blocked, searches) = WebHistoryStore.snapshot()
        if (visited.isEmpty() && blocked.isEmpty() && searches.isEmpty()) return
        lastWebHistoryReport = now
        reportDoc(familyId, childId, "webHistory")
            .set(
                mapOf(
                    "visited" to visited,
                    "blocked" to blocked,
                    "searches" to searches,
                    "updatedAt" to FieldValue.serverTimestamp(),
                ),
                SetOptions.merge()
            )
            .addOnFailureListener {
                WebHistoryStore.markUnsent()
                Diag.warn(this, "reportWebHistory", it)
            }
    }

    // Release only recorded legacy packages after both explicit scopes are trusted.
    private fun migrateLegacyLockbox() {
        val restored = restoreLegacyTemporaryAccess(this)
        if (ChildStore.legacyLockboxMigrated(this)) return
        if (!explicitRulesPersisted) return
        if (!explicitAppRules.matches(ChildStore.familyId(this), ChildStore.childId(this))) return
        val legacy = ChildStore.lockboxSuspended(this)
        val tracked = ChildStore.selectiveSuspensions(this)
        val retained = tracked + (legacy intersect automaticBlocked)
        if (retained != tracked && !ChildStore.saveSelectiveSuspensions(this, retained)) return
        val released = reconcileLegacySuspensions(
            explicitAppRules, legacy, explicitAppRules.blocked + automaticBlocked,
        ) { packages -> AppBlocker.clearBlocked(this, packages) }
        if (!released) return
        if (!restored) return
        if (!ChildStore.finishLegacyLockboxMigration(this)) {
            Diag.warn(this, "migrateLegacyLockbox", IllegalStateException("Cleanup not persisted"))
        }
    }

    private fun syncAppAccess(force: Boolean = false) {
        if (!ChildStore.isPaired(this)) return
        val now = android.os.SystemClock.elapsedRealtime()
        if (!force && now - lastAccessCheck < 1000L) return
        lastAccessCheck = now
        restoreTemporaryAccessIfRecovered(this)
        val next = Permissions.appMonitoringState(this)
        val temporary = ChildStore.tempAccess(this)
        val changed = next != monitoringState || lastReportedTemporaryAccess != temporary
        monitoringState = next
        lastReportedTemporaryAccess = temporary
        automaticBlocked = AppAccessPolicy.automaticBlocks(accessCandidates(), packageName, next)
        if (DeviceLockdown.isDeviceOwner(this)) {
            val tracked = ChildStore.selectiveSuspensions(this)
            val journal = tracked + automaticBlocked
            if (journal == tracked || ChildStore.saveSelectiveSuspensions(this, journal)) {
                val release = AppAccessPolicy.releasable(journal, automaticBlocked, explicitAppRules)
                if (explicitRulesPersisted && AppBlocker.clearBlocked(this, release.toList())) {
                    if (release.isNotEmpty()) ChildStore.saveSelectiveSuspensions(this, journal - release)
                }
                if (force || automaticBlocked != lastAppliedAutomatic) {
                    if (automaticBlocked.isNotEmpty()) AppBlocker.setBlocked(this, automaticBlocked.toList())
                    lastAppliedAutomatic = automaticBlocked
                }
            }
        }
        if (changed) {
            lastHeartbeat = 0L
            TempAccessNotice.sync(this)
            SetupNotice.sync(this)
            heartbeat()
        }
    }

    private fun accessCandidates(): Set<String> = installedAccessPackages +
        ChildStore.selectiveSuspensions(this) + ChildStore.lockboxSuspended(this)

    /** Home screen — the pause/bedtime lock screen leaves this (and the Maryada
     *  app) accessible and only covers real apps the child opens. Transient
     *  system windows aren't included so the overlay doesn't flicker. */
    private fun isHomeOrSystem(pkg: String): Boolean =
        pkg == packageName || Pkgs.isLauncher(pkg)

    /** Formats "minutes from midnight" as a 12-hour clock, e.g. 1290 -> "9:30 PM". */
    private fun fmtTime(minutes: Int): String {
        val h24 = ((minutes / 60) % 24 + 24) % 24
        val m = ((minutes % 60) + 60) % 60
        var h = h24 % 12
        if (h == 0) h = 12
        val ampm = if (h24 < 12) "AM" else "PM"
        return String.format(java.util.Locale.US, "%d:%02d %s", h, m, ampm)
    }

    // ---- Fallback enforcement (no Device Owner) ---------------------------

    private var lastForeground: String? = null
    private var lastForegroundQuery = 0L

    // Only parent rules and apps dependent on missing monitoring permissions are restricted.
    private val lockGuard = object : Runnable {
        override fun run() {
            var enforcing = false
            try {
                syncAppAccess()
                enforcing = guardForeground()
            } catch (t: Throwable) {
                Diag.warn(this@EnforcementService, "lockGuard", t)
            } finally {
                // Polling every 700ms all day was a large part of why the phone
                // felt slow. The fast rate only matters while something is
                // actually being blocked; otherwise idle along.
                handler.postDelayed(
                    this,
                    if (enforcing) LOCKGUARD_INTERVAL_MS else LOCKGUARD_IDLE_MS,
                )
            }
        }
    }

    /** Returns true while it is actively enforcing (so the loop stays fast). */
    private fun guardForeground(): Boolean {
        if (!ChildStore.isPaired(this)) return false
        if (ScreenGuard.updateRequired) {
            val axFg = ForegroundApp.packageName
            val axFresh = System.currentTimeMillis() - ForegroundApp.changedAt < 10_000L
            val fg = if (axFg.isNotEmpty() && axFresh) axFg else foregroundPackage()
            if (fg != null && Pkgs.allowedDuringUpdate(fg, packageName)) {
                LockOverlay.hide(this)
            } else {
                LockOverlay.show(this, ScreenGuard.UPDATE_TITLE, ScreenGuard.UPDATE_MESSAGE, update = true)
            }
            return true
        }
        // Pause / bedtime: show the full lock screen with the real schedule. Let
        // emergency calls through by hiding it while a phone/dialer app is up.
        if (!ProtectionMode.light && ScreenGuard.shouldLock(
                rule.paused, rule.bedtimeEnabled, rule.bedtimeStart, rule.bedtimeEnd
            ) || ScreenGuard.limitReached
        ) {
            // The device stays usable on the home screen; the lock screen only
            // appears when the child actually opens a (non-home) app.
            // Prefer the accessibility service's evented foreground over the
            // UsageStats poll — the two briefly disagree around app switches,
            // and acting on the laggy one made the overlay flicker.
            val axFg = ForegroundApp.packageName
            val axFresh =
                System.currentTimeMillis() - ForegroundApp.changedAt < 10_000L
            val fg = if (axFg.isNotEmpty() && axFresh) axFg else foregroundPackage()
            if (fg == null || isHomeOrSystem(fg)) {
                LockOverlay.hide(this)
            } else {
                LockOverlay.show(this, ScreenGuard.lockTitle, ScreenGuard.lockSubtitle)
            }
            return true
        }

        val open = foregroundPackage()
        val restriction = open?.let {
            AppAccessPolicy.reason(it, packageName, BlockedApps.packages, monitoringState, ScreenGuard.overLimitApps)
        }
        if (open != null && restriction != null) {
            LockOverlay.show(
                this,
            restriction.title,
            restriction.message,
                AlertLog.appLabel(this, open),
            )
            return true
        }
        if (LockOverlay.isShowing()) LockOverlay.hide(this, force = true)
        return false
    }

    // Use accessibility events or the last foreground usage event, when available.
    private fun foregroundPackage(): String? {
        // The accessibility service already tracks this from window events, so
        // prefer its answer and skip the UsageStats query entirely — that query
        // parses the usage DB on every call and was running twice a second.
        val fromEvents = ForegroundApp.packageName
        if (Permissions.hasAccessibility(this) && Permissions.accessibilityBound(this) && fromEvents.isNotEmpty() &&
            System.currentTimeMillis() - ForegroundApp.changedAt < FOREGROUND_FRESH_MS
        ) {
            lastForeground = fromEvents
            return fromEvents
        }
        // A connected event source still works when usage access alone is missing.
        if (!Permissions.hasUsageAccess(this)) {
            return fromEvents.takeIf {
                it.isNotEmpty() && Permissions.hasAccessibility(this) &&
                    Permissions.accessibilityBound(this)
            }?.also { lastForeground = it }
        }
        val usm = getSystemService(Context.USAGE_STATS_SERVICE) as? UsageStatsManager
            ?: return lastForeground
        val now = System.currentTimeMillis()
        if (now - lastForegroundQuery < FOREGROUND_QUERY_MS) return lastForeground
        lastForegroundQuery = now
        // After a restart, look further back so an app that was already open is still found.
        val since = if (lastForeground == null) now - 60 * 60 * 1000L else now - 3_000
        val events = usm.queryEvents(since, now)
        val e = UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(e)
            if (e.eventType == UsageEvents.Event.MOVE_TO_FOREGROUND ||
                e.eventType == UsageEvents.Event.ACTIVITY_RESUMED
            ) {
                lastForeground = e.packageName
            }
        }
        return lastForeground
    }

    private var lastCallReport = 0L
    private var lastCallDigest = 0
    private var callReadInFlight = false

    /**
     * Reports the child's recent call log to the parent (throttled). Needs the
     * READ_CALL_LOG grant; silently skips otherwise.
     *
     * The log changes a handful of times a day, so the write only happens when
     * the contents actually differ — re-sending an identical list every cycle
     * burned most of this device's daily write budget saying nothing.
     *
     * The provider query walks up to several hundred rows, so it runs off the
     * main thread; a stall there froze the lock overlay and every guard.
     */
    private fun reportCallHistory() {
        val now = System.currentTimeMillis()
        if (callReadInFlight || now - lastCallReport < CALLS_MS) return
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        val max = callHistoryMax
        callReadInFlight = true
        ioExecutor.execute {
            val calls = try {
                CallLogReporter.recent(this, max)
            } catch (_: Throwable) {
                null
            }
            handler.post {
                callReadInFlight = false
                if (calls != null) publishCallHistory(familyId, childId, calls, now)
            }
        }
    }

    private fun publishCallHistory(
        familyId: String,
        childId: String,
        calls: List<CallLogReporter.CallEntry>,
        at: Long,
    ) {
        lastCallReport = at
        val payload = calls.map {
            mapOf(
                "number" to it.number,
                "name" to (it.name ?: ""),
                "type" to it.type,
                "at" to it.date,
                "duration" to it.durationSeconds,
            )
        }
        val digest = payload.hashCode()
        if (digest == lastCallDigest) return
        publishMergedHistory(
            reportDoc(familyId, childId, "callHistory"), "calls", payload,
            HistoryMerge::callKey, phoneComplete = calls.size < callHistoryMax, cap = callHistoryMax,
            // Only a confirmed write counts as sent; a rejected one used to be
            // remembered as sent and never retried until the log changed.
            onSent = { lastCallDigest = digest }, where = "reportCallHistory",
        )
    }

    /**
     * Writes [current] merged with the copy already on the server, which stays
     * the record: entries the child deleted on the phone are kept and flagged,
     * while the guardian's own clears (which edit the server copy) still hold.
     */
    private fun publishMergedHistory(
        doc: com.google.firebase.firestore.DocumentReference,
        field: String,
        current: List<Map<String, Any?>>,
        key: (Map<String, Any?>) -> String,
        phoneComplete: Boolean,
        cap: Int,
        onSent: () -> Unit,
        where: String,
    ) {
        doc.get()
            .addOnSuccessListener { snap ->
                val merged = HistoryMerge.merge(
                    HistoryMerge.fromFirestore(snap.get(field)), current, key, phoneComplete, cap,
                )
                doc.set(
                    mapOf(
                        field to merged,
                        "count" to merged.size,
                        "updatedAt" to FieldValue.serverTimestamp(),
                    ),
                    SetOptions.merge()
                )
                    .addOnSuccessListener { onSent() }
                    .addOnFailureListener { Diag.warn(this, where, it) }
            }
            // Without the existing copy a write could drop deleted entries, so wait for the next try.
            .addOnFailureListener { Diag.warn(this, where, it) }
    }

    private var lastSmsReport = 0L
    private var lastSmsDigest = 0
    private var smsReadInFlight = false

    private var lastUsageReport = 0L
    private var usageInFlight = false
    // date -> digest of what the server last accepted, so an idle phone writes nothing.
    private val usageDigests = HashMap<String, Int>()

    /**
     * Per-day app usage for the parent's App usage screen: today every
     * [USAGE_MS], plus any finished day not yet confirmed (a week on first run).
     * One document per device per day: `usage/{uid}_{yyyy-MM-dd}`.
     */
    private fun reportUsage() {
        val now = System.currentTimeMillis()
        if (usageInFlight || now - lastUsageReport < USAGE_MS) return
        if (!Permissions.hasUsageAccess(this)) return
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        val uid = FirebaseAuth.getInstance().currentUser?.uid ?: return
        lastUsageReport = now
        usageInFlight = true
        val reportedThrough = ChildStore.usageReportedThrough(this)
        val clearedAt = ChildStore.historyClearedAt(this)
        ioExecutor.execute {
            val days = try {
                UsageReporter.recentDays(this, reportedThrough, clearedAt, now)
            } catch (t: Throwable) {
                Diag.warn(this, "usageRead", t)
                null
            }
            handler.post {
                usageInFlight = false
                if (days != null) publishUsage(familyId, childId, uid, days)
            }
        }
    }

    private fun publishUsage(familyId: String, childId: String, uid: String, days: List<UsageDay>) {
        val today = days.lastOrNull()?.date
        val col = FirebaseFirestore.getInstance()
            .collection("families").document(familyId)
            .collection("children").document(childId)
            .collection("usage")
        for (day in days) {
            val body = day.toMap()
            val digest = body.hashCode()
            if (usageDigests[day.date] == digest) continue
            col.document("${uid}_${day.date}")
                .set(body + mapOf(
                    "deviceUid" to uid,
                    "platform" to "android",
                    "dayStart" to Timestamp(Date(day.dayStart)),
                    "updatedAt" to FieldValue.serverTimestamp(),
                ))
                .addOnSuccessListener {
                    usageDigests[day.date] = digest
                    // A finished day never changes again; today keeps updating.
                    if (day.date != today && day.date > (ChildStore.usageReportedThrough(this) ?: "")) {
                        ChildStore.setUsageReportedThrough(this, day.date)
                    }
                }
                .addOnFailureListener { Diag.warn(this, "reportUsage", it) }
        }
    }

    /**
     * Reports the child's recent SMS inbox/sent to the parent (throttled). Needs
     * the READ_SMS grant; silently skips otherwise. Only written when the
     * contents changed — see [reportCallHistory].
     */
    private fun reportSmsHistory() {
        val now = System.currentTimeMillis()
        if (smsReadInFlight || now - lastSmsReport < SMS_MS) return
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        val max = smsHistoryMax
        smsReadInFlight = true
        ioExecutor.execute {
            val messages = try {
                SmsReader.recent(this, max)
            } catch (_: Throwable) {
                null
            }
            handler.post {
                smsReadInFlight = false
                if (messages != null) publishSmsHistory(familyId, childId, messages, now)
            }
        }
    }

    private fun publishSmsHistory(
        familyId: String,
        childId: String,
        messages: List<SmsReader.SmsEntry>,
        at: Long,
    ) {
        lastSmsReport = at
        val payload = messages.map {
            mapOf(
                "address" to it.address,
                "body" to it.body,
                "type" to it.type,
                "at" to it.date,
            )
        }
        val digest = payload.hashCode()
        if (digest == lastSmsDigest) return
        publishMergedHistory(
            reportDoc(familyId, childId, "smsHistory"), "messages", payload,
            HistoryMerge::smsKey, phoneComplete = messages.size < smsHistoryMax, cap = smsHistoryMax,
            onSent = { lastSmsDigest = digest }, where = "reportSmsHistory",
        )
    }

    private var lastMessagesReport = 0L

    /** Newest message time already written per chat, so the chat list's order
     *  can't be dragged backwards by a re-sent old message. */
    private val threadLatestAt = HashMap<String, Long>()

    /**
     * Flushes queued chat messages captured from messaging apps. Each message
     * is written as its own document under a per-contact thread, plus a small
     * summary doc per contact for the parent's chat list. Throttled, and only
     * when there's new data.
     */
    private fun reportMessages() {
        val now = System.currentTimeMillis()
        if (now - lastMessagesReport < MESSAGES_MS) return
        if (!MessageStore.hasChanges()) return
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        val pending = MessageStore.drain()
        if (pending.isEmpty()) return
        lastMessagesReport = now

        val db = FirebaseFirestore.getInstance()
        val deviceUid = FirebaseAuth.getInstance().currentUser?.uid ?: ""
        val threads = db.collection("families").document(familyId)
            .collection("children").document(childId)
            .collection("chatThreads")
        val batch = db.batch()
        // Track the newest message per contact for the summary row.
        val latest = HashMap<String, MessageStore.Msg>()
        val latestAt = HashMap<String, Long>()
        for (m in pending) {
            val key = hash("${m.app}\u0000${m.sender}")
            // Only ever the bubble's own clock label. Falling back to the time
            // we happened to scrape it at showed the parent a time the message
            // was never sent at; an unreadable label now shows none.
            val timeLabel = m.timeLabel
            val sortAt = chatSortAt(timeLabel, m.at, m.slot, m.dayStart)
            val messages = threads.document(key).collection("messages")
            // MessageStore owns the id: it remembers what was already uploaded
            // for a message, so a later sighting that finally reveals the day or
            // the bubble's time supersedes that document instead of adding a
            // second copy of the same message.
            if (m.replaces.isNotBlank()) {
                batch.delete(messages.document(hash(m.replaces)))
            }
            val doc = messages.document(hash(m.docKey))
            batch.set(
                doc,
                mapOf(
                    "sender" to m.sender,
                    "app" to m.app,
                    "text" to m.text,
                    "outgoing" to m.outgoing,
                    "time" to timeLabel,
                    "at" to sortAt,
                    "deviceUid" to deviceUid,
                    "createdAt" to FieldValue.serverTimestamp(),
                ),
                SetOptions.merge()
            )
            if (latestAt[key] == null || sortAt >= latestAt[key]!!) {
                latest[key] = m
                latestAt[key] = sortAt
            }
        }
        for ((key, m) in latest) {
            val at = latestAt[key] ?: m.at
            // The chat list is ordered by this. Re-uploading an older message
            // (one that only just revealed its date) used to overwrite it with
            // that older time and drop a live conversation down the list, so a
            // thread's time only ever moves forward.
            if (at < (threadLatestAt[key] ?: 0L)) continue
            threadLatestAt[key] = at
            val summary = hashMapOf<String, Any>(
                "sender" to m.sender,
                "app" to m.app,
                "senderKey" to key,
                "lastText" to m.text,
                "lastOutgoing" to m.outgoing,
                "lastTime" to m.timeLabel,
                "at" to at,
                "deviceUid" to deviceUid,
                "updatedAt" to FieldValue.serverTimestamp(),
            )
            if (m.number.isNotBlank()) summary["number"] = m.number
            batch.set(threads.document(key), summary, SetOptions.merge())
        }
        batch.commit().addOnFailureListener {
            MessageStore.requeue(pending)
            Diag.warn(this, "reportMessages", it)
        }
    }

    private val chatTimeFmt = SimpleDateFormat("h:mm a", Locale.getDefault())

    /**
     * Builds a sortable epoch-millis from a chat time label like "10:24 PM".
     *
     * [dayStart] is the day the message's date separator resolved to. Without
     * it only the time of day is known, so messages from different days
     * interleaved — yesterday's 4pm sorting after today's 3pm.
     *
     * [ordinal] separates messages that share a minute. The label has no
     * seconds, so they used to collide on the same millisecond and Firestore
     * fell back to ordering them by their (hashed, effectively random) id.
     */
    private fun chatSortAt(
        label: String,
        fallback: Long,
        ordinal: Int = 0,
        dayStart: Long = 0L,
    ): Long {
        val slot = ordinal.coerceIn(0, 999)
        val match = Regex("^(\\d{1,2}):(\\d{2})\\s*([AaPp][Mm])?").find(label)
            ?: return (if (dayStart > 0L) dayStart else fallback) + slot
        var h = match.groupValues[1].toIntOrNull()
            ?: return (if (dayStart > 0L) dayStart else fallback) + slot
        val min = match.groupValues[2].toIntOrNull()
            ?: return (if (dayStart > 0L) dayStart else fallback) + slot
        val ap = match.groupValues[3].uppercase(Locale.ROOT)
        if (ap == "PM" && h != 12) h += 12
        if (ap == "AM" && h == 12) h = 0
        // A known day is exact; anchor to it and skip the guesswork below.
        if (dayStart > 0L) {
            return dayStart + h * 3_600_000L + min * 60_000L + slot
        }
        val cal = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, h)
            set(Calendar.MINUTE, min)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, slot)
        }
        // No separator was visible, so the day is inferred: a time that would
        // land in the future can't be from today. Slack absorbs the label's
        // missing seconds and any clock skew.
        if (cal.timeInMillis > System.currentTimeMillis() + FUTURE_SLACK_MS) {
            cal.add(Calendar.DAY_OF_YEAR, -1)
        }
        return cal.timeInMillis
    }

    /** Stable hex hash used for deterministic (dedup-safe) Firestore doc ids. */
    private fun hash(s: String): String {
        return try {
            java.security.MessageDigest.getInstance("MD5")
                .digest(s.toByteArray())
                .joinToString("") { "%02x".format(it) }
        } catch (_: Exception) {
            s.hashCode().toString()
        }
    }

    private var lastYoutubeReport = 0L

    /**
     * Reports YouTube videos captured from the on-screen title. Throttled, and
     * only when there's new data.
     */
    private fun reportYoutubeHistory() {
        val now = System.currentTimeMillis()
        if (now - lastYoutubeReport < YOUTUBE_MS) return
        if (!YoutubeStore.hasChanges()) return
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        val payload = YoutubeStore.snapshot()
        if (payload.isEmpty()) return
        lastYoutubeReport = now
        reportDoc(familyId, childId, "youtubeHistory")
            .set(
                mapOf(
                    "videos" to payload,
                    "count" to payload.size,
                    "updatedAt" to FieldValue.serverTimestamp(),
                ),
                SetOptions.merge()
            )
            .addOnFailureListener {
                YoutubeStore.markUnsent()
                Diag.warn(this, "reportYoutubeHistory", it)
            }
    }

    private var lastAppCallReport = 0L

    /**
     * Reports WhatsApp voice and video calls. They never reach the system call
     * log, so the parent's call history was blind to them; these come from the
     * ongoing-call notification instead.
     */
    private fun reportAppCalls() {
        val now = System.currentTimeMillis()
        if (now - lastAppCallReport < APP_CALLS_MS) return
        if (!AppCallStore.hasChanges()) return
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        val payload = AppCallStore.snapshot()
        if (payload.isEmpty()) return
        lastAppCallReport = now
        reportDoc(familyId, childId, "appCalls")
            .set(
                mapOf(
                    "calls" to payload,
                    "count" to payload.size,
                    "updatedAt" to FieldValue.serverTimestamp(),
                ),
                SetOptions.merge()
            )
            .addOnFailureListener {
                AppCallStore.markUnsent()
                Diag.warn(this, "reportAppCalls", it)
            }
    }

    /**
     * Reports the device's launchable apps to the parent (once per service
     * start), so the family's App Rules screen lists the real installed apps.
     * Written to children/{cid}/reports/installedApps-{uid}: a phone and a PC
     * on one profile hold different apps, and a shared document meant whoever
     * reported last decided which app list the parent saw.
     */
    private fun reportInstalledApps() {
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        val uid = FirebaseAuth.getInstance().currentUser?.uid ?: return
        val installed = AppBlocker.launchableApps(this)
        Pkgs.updateBrowserInventory(AppBlocker.browserPackages(this))
        installedAccessPackages = installed.mapTo(HashSet()) { it.packageName }
        installedBrowsers = installed.filter { Pkgs.isBrowser(it.packageName) }
            .map { mapOf("packageName" to it.packageName, "appName" to it.label) }
        syncAppAccess(force = true)
        AppInstallWatch.sync(this, installed)
        val apps = installed.map {
            mapOf("packageName" to it.packageName, "appName" to it.label)
        }
        if (apps.isEmpty()) return
        val reports = FirebaseFirestore.getInstance()
            .collection("families").document(familyId)
            .collection("children").document(childId)
            .collection("reports")
        reports.document("installedApps-$uid")
            .set(
                mapOf(
                    "apps" to apps,
                    "count" to apps.size,
                    "platform" to "android",
                    "deviceUid" to uid,
                    "updatedAt" to FieldValue.serverTimestamp(),
                ),
                SetOptions.merge()
            )
            // The shared document this device used to write would otherwise
            // keep showing its apps against every other device on the profile.
            .addOnSuccessListener { reports.document("installedApps").delete() }
    }

    /**
     * Listens to the family-wide ("common") app rules and applies blocks
     * locally. These apply to every child in the family. Merged with this
     * child's own rules in [applyMergedAppRules]. Doc id == package name.
     */
    private fun attachAppRulesListener() {
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        track(
            FirebaseFirestore.getInstance()
                .collection("families").document(familyId)
                .collection("appRules")
                .addSnapshotListener(MetadataChanges.INCLUDE) { snaps, e ->
                    if (e != null) {
                        Diag.warn(this, "appRulesListener", e)
                        return@addSnapshotListener
                    }
                    if (snaps == null) return@addSnapshotListener
                    if (ChildStore.familyId(this) != familyId || ChildStore.childId(this) != childId) {
                        return@addSnapshotListener
                    }
                    val (blocked, _, _, limits) = readExplicitRules(snaps) ?: return@addSnapshotListener
                    familyAppLimits = limits
                    lastLimitCheck = 0
                    explicitAppRules = explicitAppRules.withFamilySnapshot(
                        blocked, !snaps.metadata.isFromCache && !snaps.metadata.hasPendingWrites(),
                    )
                    applyMergedAppRules()
                }
        )
    }

    /**
     * Listens to THIS child's own app rules (set from the child's screen in the
     * parent app), so a block chosen for one child doesn't affect siblings.
     * Merged with the family-wide rules in [applyMergedAppRules].
     */
    private fun attachChildAppRulesListener() {
        val familyId = ChildStore.familyId(this) ?: return
        val childId = ChildStore.childId(this) ?: return
        track(
            FirebaseFirestore.getInstance()
                .collection("families").document(familyId)
                .collection("children").document(childId)
                .collection("appRules")
                .addSnapshotListener(MetadataChanges.INCLUDE) { snaps, e ->
                    if (e != null) {
                        Diag.warn(this, "childAppRulesListener", e)
                        return@addSnapshotListener
                    }
                    if (snaps == null) return@addSnapshotListener
                    if (ChildStore.familyId(this) != familyId || ChildStore.childId(this) != childId) {
                        return@addSnapshotListener
                    }
                    val (blocked, allowed, allowedUntil, limits) = readExplicitRules(snaps) ?: return@addSnapshotListener
                    childAppLimits = limits
                    lastLimitCheck = 0
                    childAllowedUntil = allowedUntil
                    explicitAppRules = explicitAppRules.withChildSnapshot(
                        blocked, !snaps.metadata.isFromCache && !snaps.metadata.hasPendingWrites(),
                        allowed,
                    )
                    applyMergedAppRules()
                }
        )
    }

    private data class ExplicitRules(
        val blocked: Set<String>,
        val allowed: Set<String>,
        val allowedUntil: Map<String, Long>,
        val limits: Map<String, Int>,
    )

    // Reject malformed rules instead of treating them as an empty block list.
    private fun readExplicitRules(snaps: QuerySnapshot): ExplicitRules? {
        val blocked = HashSet<String>()
        val allowed = HashSet<String>()
        val allowedUntil = HashMap<String, Long>()
        val limits = HashMap<String, Int>()
        val now = TrustedClock.now(this)
        for (doc in snaps.documents) {
            (doc.get("dailyLimitMinutes") as? Number)?.toInt()?.takeIf { it > 0 }?.let { limits[doc.id] = it }
            for ((field, into) in listOf("blocked" to blocked, "allowed" to allowed)) {
                val value = doc.get(field)
                if (value != null && value !is Boolean) {
                    Diag.warn(this, "appRules", IllegalArgumentException("Invalid $field field: ${doc.id}"))
                    return null
                }
                if (value == true) into.add(doc.id)
            }
            if (doc.id !in allowed) continue
            when (val until = doc.get("allowedUntil")) {
                null -> Unit
                is Timestamp -> {
                    val at = until.toDate().time
                    if (at <= now) allowed.remove(doc.id) else allowedUntil[doc.id] = at
                }
                else -> {
                    Diag.warn(this, "appRules", IllegalArgumentException("Invalid allowedUntil: ${doc.id}"))
                    allowed.remove(doc.id)
                }
            }
        }
        return ExplicitRules(blocked, allowed, allowedUntil, limits)
    }

    private fun expireChildExceptions() {
        val now = TrustedClock.now(this)
        val expired = childAllowedUntil.filterValues { it <= now }.keys
        if (expired.isEmpty()) return
        childAllowedUntil = childAllowedUntil - expired
        explicitAppRules = explicitAppRules.withoutAllowed(expired)
    }

    // Journal exact explicit suspensions before touching Android so retries survive restarts.
    private fun applyMergedAppRules() {
        if (!explicitAppRules.matches(ChildStore.familyId(this), ChildStore.childId(this))) return
        // Light protection never blocks an app; clearing here also lifts Device Owner suspensions.
        val blocked = if (ProtectionMode.light) emptySet() else explicitAppRules.blocked
        BlockedApps.packages = blocked
        currentBlocked = currentBlocked + blocked
        explicitAppRules = explicitAppRules.copy(suspensionCandidates = currentBlocked)
        explicitRulesPersisted = ChildStore.saveExplicitAppRules(this, explicitAppRules)
        val state = Permissions.appMonitoringState(this)
        automaticBlocked = AppAccessPolicy.automaticBlocks(accessCandidates(), packageName, state)
        val toUnblock = currentBlocked - blocked - automaticBlocked
        if (explicitRulesPersisted) {
            if (explicitAppRules.complete && AppBlocker.clearBlocked(this, toUnblock.toList())) {
                currentBlocked = currentBlocked - toUnblock
                if (toUnblock.isNotEmpty()) {
                    explicitAppRules = explicitAppRules.copy(suspensionCandidates = currentBlocked)
                    explicitRulesPersisted = ChildStore.saveExplicitAppRules(this, explicitAppRules)
                }
            }
            if (blocked.isNotEmpty()) AppBlocker.setBlocked(this, blocked.toList())
        }
        syncAppAccess(force = true)
        migrateLegacyLockbox()
    }

    /**
     * Watches the family's web-filter rule and keeps [WebFilter] in memory so
     * the accessibility service can block bad sites from the browser address
     * bar — no VPN, so browsing stays fast. Enabled category lists are fetched
     * by [CategoryFeed] in the background.
     */
    private fun attachWebFilterListener() {
        val familyId = ChildStore.familyId(this) ?: return
        track(
            FirebaseFirestore.getInstance()
                .collection("families").document(familyId)
                .collection("rules").document("webFilter")
                .addSnapshotListener { snap, e ->
                    if (e != null) {
                        Diag.warn(this, "webFilterListener", e)
                        return@addSnapshotListener
                    }
                    // Only the per-family custom blocked sites live here now. The
                    // safe-browsing master, blocked categories, browser lock and
                    // content keywords are all global (site-admin) settings — see
                    // attachWebPolicyListener / attachContentFilterListener.
                    WebFilter.updateSites(
                        (snap?.get("blockedSites") as? List<*>)
                            ?.mapNotNull { (it as? String)?.lowercase()?.removePrefix("www.") }
                            ?.toSet() ?: emptySet()
                    )
                    // The old DNS-filter VPN is no longer used.
                    WebFilterVpnService.stop(this)
                }
        )
    }

    /**
     * Watches the global content-filter config (`appConfig/contentFilter`): the
     * site admin's per-category keyword lists plus any flat `keywords`. All are
     * unioned into the page-content block set and applied on every device.
     */
    /**
     * Which alert kinds and categories the site admin has silenced. Filtering
     * here rather than in the parent app means a silenced event never becomes a
     * write, so muting noise also costs nothing.
     */
    private fun attachAlertPolicyListener() {
        track(
            FirebaseFirestore.getInstance()
                .collection("appConfig").document("alertPolicy")
                .addSnapshotListener { snap, e ->
                    if (e != null) {
                        Diag.warn(this, "alertPolicyListener", e)
                        return@addSnapshotListener
                    }
                    fun read(key: String): Set<String> {
                        val out = HashSet<String>()
                        (snap?.get(key) as? List<*>)?.forEach { item ->
                            (item as? String)?.trim()?.takeIf { it.isNotEmpty() }
                                ?.let { out.add(it) }
                        }
                        return out
                    }
                    AlertLog.mutedTypes = read("mutedTypes")
                    AlertLog.mutedCategories =
                        read("mutedCategories").mapTo(HashSet()) { it.lowercase() }
                }
        )
    }

    private fun attachContentFilterListener() {
        track(
            FirebaseFirestore.getInstance()
                .collection("appConfig").document("contentFilter")
                .addSnapshotListener { snap, e ->
                    if (e != null) {
                        Diag.warn(this, "contentFilterListener", e)
                        return@addSnapshotListener
                    }
                    val words = HashSet<String>()
                    fun collect(list: Any?): Set<String> {
                        val out = HashSet<String>()
                        (list as? List<*>)?.forEach { item ->
                            (item as? String)?.trim()?.lowercase()
                                ?.takeIf { it.length >= 3 }?.let { out.add(it) }
                        }
                        words.addAll(out)
                        return out
                    }
                    collect(snap?.get("keywords"))
                    val byCategory = HashMap<String, Set<String>>()
                    (snap?.get("categories") as? Map<*, *>)?.forEach { (cat, list) ->
                        val name = (cat as? String)?.trim()?.lowercase()
                        val terms = collect(list)
                        if (!name.isNullOrEmpty() && terms.isNotEmpty()) {
                            byCategory[name] = terms
                        }
                    }
                    ContentFilter.backendKeywords = words
                    ContentFilter.backendByCategory = byCategory
                    val expires = timestampMap(snap?.get("allowedDomainsExpiresAt"))
                    val trusted = HashMap<String, Long?>()
                    (snap?.get("allowedDomains") as? List<*>)?.forEach { item ->
                        val raw = item as? String ?: return@forEach
                        val host = WebAddress.parse(raw)?.host?.removePrefix("www.") ?: return@forEach
                        trusted[host] = expires[raw] ?: expires[host]
                    }
                    trustedDomains = trusted
                    applyTrustedDomains()
                }
        )
    }

    private fun applyTrustedDomains() {
        val now = TrustedClock.now(this)
        val live = trustedDomains.filterValues { it == null || now < it }.keys
        if (live != ContentFilter.allowedDomains) ContentFilter.allowedDomains = HashSet(live)
    }

    private fun timestampMap(value: Any?): Map<String, Long> =
        (value as? Map<*, *>)?.entries?.mapNotNull { (k, v) ->
            val key = k as? String ?: return@mapNotNull null
            (v as? Timestamp)?.let { key to it.toDate().time }
        }?.toMap().orEmpty()

    // Expiries are re-checked every tick, so a timed setting ends even with no new snapshot.
    private fun applyWebPolicy() {
        val next = ChildStore.effectiveWebPolicy(this)
        val previous = appliedWebPolicy
        if (next == previous) return
        appliedWebPolicy = next
        if (previous?.allowIncognito != next.allowIncognito) {
            DeviceLockdown.setIncognitoAllowed(this, next.allowIncognito)
        }
        // One atomic swap, so a decision can never see the new categories alongside the old flag.
        WebFilter.updatePolicy(
            enabled = next.safeBrowsingEnabled,
            blockOtherBrowsers = next.browsers.blockUnlisted,
            categories = WebFilter.PROTECTIVE_CATEGORIES,
            allowIncognito = next.allowIncognito,
            allowYoutubeWeb = next.youtubeInBrowserAllowed,
        )
        if (previous == null) return
        if (previous.browsers != next.browsers) syncAppAccess(force = true)
        if (previous.safeBrowsingEnabled != next.safeBrowsingEnabled) { lastHeartbeat = 0L; heartbeat() }
    }

    /**
     * Watches the site admin's global browser / safe-browsing policy
     * (`appConfig/webPolicy`): the safe-browsing master switch, whether browsers
     * other than Chrome are blocked, and whether incognito is allowed.
     */
    private fun attachWebPolicyListener() {
        track(
            FirebaseFirestore.getInstance()
                .collection("appConfig").document("webPolicy")
                .addSnapshotListener { snap, e ->
                    if (e != null) {
                        Diag.warn(this, "webPolicyListener", e)
                        return@addSnapshotListener
                    }
                    // Separate from the older unused `blockOtherBrowsers` field, which may be stored as false.
                    ChildStore.setWebPolicy(this, RawWebPolicy(
                        safeBrowsingEnabled = snap?.getBoolean("safeBrowsingEnabled") != false,
                        otherBrowsersBlocked = snap?.getBoolean("otherBrowsersBlocked") != false,
                        allowedBrowsers = stringSet(snap?.get("allowedBrowsers")),
                        blockedBrowsers = stringSet(snap?.get("blockedBrowsers")),
                        youtubeInBrowserAllowed = snap?.getBoolean("youtubeInBrowserAllowed") == true,
                        allowIncognito = snap?.getBoolean("allowIncognito") == true,
                        expiresAt = timestampMap(snap?.get("expiresAt")),
                    ))
                    applyWebPolicy()
                    // The protective categories are as permanent as the filter
                    // itself: whatever the policy doc says, they stay blocked.
                    val cats = WebFilter.PROTECTIVE_CATEGORIES
                    if (cats.isNotEmpty()) {
                        Thread {
                            try {
                                CategoryFeed.loadCache(applicationContext)
                            } catch (t: Throwable) {
                                Diag.warn(this, "categoryFeedCache", t)
                            }
                        }.apply { isDaemon = true }.start()
                        CategoryFeed.ensure(applicationContext, cats)
                    }
                }
        )
    }

    private fun stringSet(value: Any?): Set<String> =
        (value as? List<*>)?.filterIsInstance<String>()?.filterTo(HashSet()) { it.isNotBlank() }.orEmpty()

    private fun startAsForeground() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            // MIN keeps it out of the status bar and at the bottom of the
            // shade. Android won't let a foreground service run with no
            // notification at all, so this is as quiet as it gets — the only
            // notice the child should actually notice is the setup one.
            val channel = NotificationChannel(
                CHANNEL_ID, "Protection", NotificationManager.IMPORTANCE_MIN
            ).apply {
                description = "Keeps Maryada protection active."
                setShowBadge(false)
            }
            nm.createNotificationChannel(channel)
            // The old LOW channel would keep its status-bar icon forever;
            // importance can't be lowered once a channel exists.
            try {
                nm.deleteNotificationChannel(LEGACY_CHANNEL_ID)
            } catch (_: Exception) {
            }
        }
        // Android requires a foreground notification within seconds of start;
        // applyForegroundState() removes it while setup is incomplete.
        startForegroundWith(buildActiveNotification())
        foregroundShown = true
    }

    private fun buildActiveNotification(): Notification =
        (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            Notification.Builder(this, CHANNEL_ID)
        else
            @Suppress("DEPRECATION") Notification.Builder(this))
            .setContentTitle("Maryada is Active")
            .setContentText("Your Eternal Protector, Always by Your Side")
            .setSmallIcon(android.R.drawable.ic_lock_idle_lock)
            .setOngoing(true)
            .apply {
                @Suppress("DEPRECATION")
                setPriority(Notification.PRIORITY_MIN)
            }
            .build()

    /** The Active notice is shown only once every permission is granted. */
    private fun applyForegroundState() {
        val granted = Permissions.allGranted(this)
        if (granted == foregroundShown) return
        if (granted) {
            startForegroundWith(buildActiveNotification())
        } else {
            stopForeground(STOP_FOREGROUND_REMOVE)
        }
        foregroundShown = granted
    }

    private fun startForegroundWith(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIF_ID, notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            )
        } else {
            startForeground(NOTIF_ID, notification)
        }
    }

    companion object {
        private const val CHANNEL_ID = "guardnest_protection_min"
        private const val LEGACY_CHANNEL_ID = "guardnest_protection"
        private const val NOTIF_ID = 1001
        private const val EVAL_INTERVAL_MS = 30_000L
        private const val LIMIT_CHECK_MS = 60_000L
        private const val LOCKGUARD_INTERVAL_MS = 700L
        private const val LOCKGUARD_IDLE_MS = 3_000L

        /** Activity feeds stored as one array document per device. */
        private val REPORT_FEEDS = listOf(
            "webHistory", "callHistory", "smsHistory", "youtubeHistory",
            "appCalls",
        )
        private const val FOREGROUND_FRESH_MS = 10_000L
        private const val FOREGROUND_QUERY_MS = 1_500L
        // Every one of these costs a Firestore write, and the free tier allows
        // 20,000 a day for the WHOLE family. At 50 children that is a budget of
        // 400 writes per device per day, so nothing here reports on a timer
        // unless it has something new to say.
        //
        // The heartbeat is the exception: the parent publishes an interval
        // derived from the profile count (see rules/reporting), and this is
        // only the fallback for a device that has not read one yet.
        private const val DEFAULT_HEARTBEAT_MS = 1_200_000L // 20 min
        // A published value is still clamped: too small would burn the family's
        // whole allowance, and past an hour of silence the parent would start
        // calling a healthy phone "not reporting".
        private const val MIN_HEARTBEAT_MS = 300_000L // 5 min
        private const val MAX_HEARTBEAT_MS = 1_800_000L // 30 min

        // Bounds for the published history depth. The ceiling is what a single
        // document can carry without the re-read on every change becoming the
        // project's largest cost; the floor is the least that is still worth
        // looking at.
        private const val MIN_CALL_HISTORY = 100
        private const val MAX_CALL_HISTORY = 600
        private const val MIN_SMS_HISTORY = 75
        private const val MAX_SMS_HISTORY = 400
        private const val LOCATION_MS = 300_000L
        private const val FIX_TIMEOUT_MS = 45_000L
        private const val LOCATION_HISTORY_MS = 1_800_000L
        // A new place must be at least this far from the last one recorded, and
        // further than the fix's own accuracy.
        private const val HISTORY_MIN_DISTANCE_M = 250f
        // How long the child must still be there before it counts as a visit
        // rather than somewhere they were passing through.
        private const val HISTORY_DWELL_MS = 10 * 60 * 1000L
        // Far enough that it is plainly a different place; recorded at once so
        // a journey isn't lost waiting for a dwell to confirm it.
        private const val HISTORY_TELEPORT_M = 3_000f
        // A place name is a network call that fails on a flaky connection, and
        // the history point is written immediately afterwards.
        private const val GEOCODE_ATTEMPTS = 3
        private const val GEOCODE_RETRY_MS = 1_500L
        private const val WEBHISTORY_MS = 300_000L
        private const val CALLS_MS = 300_000L
        private const val USAGE_MS = 15 * 60_000L
        private const val SMS_MS = 300_000L
        private const val MESSAGES_MS = 120_000L
        private const val YOUTUBE_MS = 300_000L
        private const val APP_CALLS_MS = 300_000L
        private const val UPDATE_CHECK_MS = 60 * 60 * 1000L // 1 hour
        /** Tolerance before a chat time is treated as belonging to yesterday. */
        private const val FUTURE_SLACK_MS = 5 * 60 * 1000L

        /** Starts the service if this device is paired. */
        fun start(ctx: Context) {
            if (!ChildStore.isPaired(ctx)) return
            val intent = Intent(ctx, EnforcementService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ctx.startForegroundService(intent)
            } else {
                ctx.startService(intent)
            }
        }

        fun restoreTemporaryAccessIfRecovered(ctx: Context) {
            if (!ChildStore.tempAccess(ctx)) return
            if (!Permissions.hasAccessibility(ctx)) {
                ChildStore.markTemporaryAccessPaused(ctx)
                return
            }
            if (!ChildStore.temporaryAccessWasPaused(ctx) || !Permissions.accessibilityBound(ctx)) return
            restoreLegacyTemporaryAccess(ctx)
            if (ChildStore.finishTemporaryAccess(ctx)) {
                TempAccessNotice.cancelLegacy(ctx)
                Permissions.invalidateCache()
            }
        }

        // Restore only legacy temporary-access changes; accessibility stays user-controlled.
        fun restoreLegacyTemporaryAccess(ctx: Context): Boolean {
            if (ChildStore.legacyTempAccessRestored(ctx)) return true
            if (!TempAccessNotice.cancelLegacy(ctx)) return false
            try {
                if (ChildStore.tempAccess(ctx) || ChildStore.tempAccessNotice(ctx) ||
                    ChildStore.legacyTemporaryRestorePending(ctx)
                ) {
                    if (!ChildStore.rememberLegacyTemporaryRestore(ctx)) return false
                    val component = ComponentName(ctx, GuardNestNotificationListener::class.java)
                    val pm = ctx.packageManager
                    val enabledStates = setOf(
                        PackageManager.COMPONENT_ENABLED_STATE_DEFAULT,
                        PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                    )
                    if (pm.getComponentEnabledSetting(component) !in enabledStates) {
                        pm.setComponentEnabledSetting(
                            component, PackageManager.COMPONENT_ENABLED_STATE_DEFAULT,
                            PackageManager.DONT_KILL_APP,
                        )
                        check(pm.getComponentEnabledSetting(component) in enabledStates) {
                            "Notification listener restoration rejected"
                        }
                    }
                    val dpm = DeviceLockdown.dpm(ctx)
                    if (dpm.isDeviceOwnerApp(ctx.packageName)) {
                        val admin = DeviceLockdown.admin(ctx)
                        for (permission in listOf(Manifest.permission.READ_CALL_LOG, Manifest.permission.READ_SMS)) {
                            if (dpm.getPermissionGrantState(admin, ctx.packageName, permission) !=
                                DevicePolicyManager.PERMISSION_GRANT_STATE_DENIED
                            ) continue
                            check(dpm.setPermissionGrantState(
                                admin, ctx.packageName, permission,
                                DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED,
                            )) { "Legacy permission restoration rejected: $permission" }
                            check(dpm.getPermissionGrantState(admin, ctx.packageName, permission) ==
                                DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED
                            ) { "Legacy permission remains denied: $permission" }
                        }
                    }
                }
                Permissions.invalidateCache()
                return ChildStore.markLegacyTempAccessRestored(ctx)
            } catch (e: Exception) {
                Diag.warn(ctx, "restoreLegacyTemporaryAccess", e)
                return false
            }
        }
    }
}
