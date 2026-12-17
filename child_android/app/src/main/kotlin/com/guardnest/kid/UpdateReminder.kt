package com.guardnest.kid

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import com.guardnest.kid.UpdateReminderPolicy.State
import java.io.IOException
import java.util.UUID

object UpdateReminder {
    const val ACTION_MANUAL_UPDATE = "com.guardnest.kid.action.MANUAL_UPDATE"
    const val EXTRA_MANUAL_UPDATE = "com.guardnest.kid.extra.MANUAL_UPDATE"

    private const val TAG = "UpdateReminder"
    private const val PREFS = "guardnest_update_reminder"
    private const val CHANNEL_ID = "guardnest_app_updates"
    private const val NOTIFICATION_GROUP = "guardnest_app_updates"
    private const val NOTIFICATION_ID = 0x474E5501
    private const val VERSION = "publishedVersionCode"
    private const val URL = "publishedUrl"
    private const val LABEL = "publishedLabel"
    private const val FETCHED_AT = "manifestFetchedAt"
    private const val PENDING_SINCE = "pendingSince"
    private const val STATE = "state"
    private const val LAST_CHECK_AT = "lastCheckAt"
    private const val LAST_ALERT_AT = "lastNotificationAlertAt"
    private const val LAST_ATTEMPT_AT = "lastAttemptAt"
    private const val GLOBAL_ATTEMPT_AT = "lastInstallAttemptAt"
    private const val ATTEMPT_COUNT = "installBackoffStep"
    private const val ATTEMPT_TOKEN = "attemptToken"
    private const val AUTOMATIC = "automaticAttempt"
    private const val SESSION_ID = "installSessionId"
    private const val CONFIRMATION_DISPATCHED = "confirmationDispatched"
    private const val LAST_ERROR = "lastError"
    private const val CHECK_ERROR = "Server update check failed; cached availability is retained"

    internal data class Target(
        val versionCode: Long,
        val url: String,
        val label: String,
        val pendingSince: Long,
        val state: State,
        val lastAttemptAt: Long?,
    )

    internal data class Attempt(
        val target: Target,
        val token: String,
        val automatic: Boolean,
        val previousSessionId: Int,
    )

    // This is local-only; callers schedule server checks separately through AppUpdater.
    @Synchronized
    fun sync(ctx: Context) {
        try {
            val prefs = prefs(ctx)
            val target = reconcile(ctx, prefs)
            val manager = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            if (target == null) {
                manager.cancel(NOTIFICATION_ID)
                return
            }
            if (Build.VERSION.SDK_INT >= 33 &&
                ctx.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
            ) return
            if (!manager.areNotificationsEnabled()) return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                if (manager.getNotificationChannel(CHANNEL_ID) == null) {
                    manager.createNotificationChannel(NotificationChannel(
                        CHANNEL_ID, "App updates", NotificationManager.IMPORTANCE_DEFAULT,
                    ).apply { description = "Reminders to install an available app update" })
                }
                val channel = manager.getNotificationChannel(CHANNEL_ID) ?: return
                if (channel.importance == NotificationManager.IMPORTANCE_NONE) return
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && channel.group != null &&
                    manager.getNotificationChannelGroup(channel.group)?.isBlocked == true
                ) return
            }

            val now = System.currentTimeMillis()
            val alert = target.state != State.DOWNLOADING && target.state != State.INSTALLING &&
                UpdateReminderPolicy.reminderDue(now, prefs.optionalLong(LAST_ALERT_AT))
            val intent = Intent(ctx, MainActivity::class.java).apply {
                action = ACTION_MANUAL_UPDATE
                putExtra(EXTRA_MANUAL_UPDATE, true)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            val tap = PendingIntent.getActivity(
                ctx, NOTIFICATION_ID, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            @Suppress("DEPRECATION")
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(ctx, CHANNEL_ID)
            } else {
                Notification.Builder(ctx)
            }
            val percent = AppUpdater.currentProgress()?.takeIf { it.stage == AppUpdater.Stage.DOWNLOADING }?.percent
            val message = when (target.state) {
                State.DOWNLOADING -> "Downloading ${target.label}" + (percent?.let { " — $it%" } ?: "")
                State.INSTALLING -> "Installing ${target.label}"
                State.ACTION_REQUIRED -> "${target.label} needs your confirmation. Tap to update."
                State.FAILED -> "${target.label} is still available. Tap to retry the update."
                State.AVAILABLE -> "${target.label} is available. Tap to update."
            }
            when (target.state) {
                State.DOWNLOADING -> builder.setProgress(100, percent ?: 0, percent == null)
                State.INSTALLING -> builder.setProgress(0, 0, true)
                else -> Unit
            }
            builder.setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setContentTitle(
                    if (target.state == State.DOWNLOADING || target.state == State.INSTALLING) "Updating Maryada"
                    else "App update available",
                )
                .setContentText(message)
                .setStyle(Notification.BigTextStyle().bigText(message))
                .setContentIntent(tap)
                .setCategory(Notification.CATEGORY_REMINDER)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setOngoing(true)
                .setAutoCancel(false)
                .setOnlyAlertOnce(!alert)
                .setShowWhen(false)
                .setWhen(target.pendingSince)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                // Group suppression also silences a recreated notification between reminder slots.
                builder.setGroup(NOTIFICATION_GROUP).setGroupSummary(false).setGroupAlertBehavior(
                    if (alert) Notification.GROUP_ALERT_ALL else Notification.GROUP_ALERT_SUMMARY,
                )
            } else {
                @Suppress("DEPRECATION")
                builder.setDefaults(if (alert) Notification.DEFAULT_ALL else 0)
            }
            val notification = builder.build()
            // Reserve the audible slot before posting so a process crash cannot replay it.
            if (alert) save(prefs.edit().putLong(LAST_ALERT_AT, now))
            manager.notify(NOTIFICATION_ID, notification)
        } catch (error: Exception) {
            Log.w(TAG, "Could not publish the local update reminder", error)
        }
    }

    // Times are epoch milliseconds; null pending fields explicitly clear an older heartbeat.
    @Synchronized
    fun status(ctx: Context): Map<String, Any?> {
        val prefs = prefs(ctx)
        val target = reconcile(ctx, prefs)
        return mapOf(
            "updateAvailableVersionCode" to target?.versionCode,
            "updateAvailableLabel" to target?.label,
            "updatePendingSince" to target?.pendingSince,
            "updateState" to target?.state?.value,
            "updateLastAttemptAt" to target?.lastAttemptAt,
            "updateManifestFetchedAt" to prefs.optionalLong(FETCHED_AT),
            "updateLastError" to if (target != null) prefs.getString(LAST_ERROR, null) else null,
        )
    }

    @Synchronized
    internal fun claimCheck(ctx: Context, manual: Boolean): Boolean {
        val prefs = prefs(ctx)
        val now = System.currentTimeMillis()
        if (!manual && !UpdateReminderPolicy.autoCheckDue(now, prefs.optionalLong(LAST_CHECK_AT))) return false
        save(prefs.edit().putLong(LAST_CHECK_AT, now))
        return true
    }

    @Synchronized
    internal fun publish(ctx: Context, version: Long, url: String, label: String?): Target? {
        val installed = AppUpdater.currentVersion(ctx) ?: throw IOException("Cannot read the installed app version")
        val prefs = prefs(ctx)
        val editor = prefs.edit().putLong(VERSION, version).putString(URL, url)
            .putString(LABEL, label?.trim()?.takeIf { it.isNotEmpty() }?.take(128))
            .putLong(FETCHED_AT, System.currentTimeMillis())
        if (!UpdateReminderPolicy.isUpdateAvailable(installed, version)) {
            abandonSession(ctx, prefs)
            clearPending(editor)
        } else if (prefs.getLong(VERSION, 0) != version || !prefs.contains(PENDING_SINCE)) {
            abandonSession(ctx, prefs)
            clearPending(editor)
            editor.putLong(PENDING_SINCE, System.currentTimeMillis()).putString(STATE, State.AVAILABLE.value)
        } else if (prefs.getString(LAST_ERROR, null) == CHECK_ERROR) {
            editor.remove(LAST_ERROR)
            if (!prefs.contains(LAST_ATTEMPT_AT)) editor.putString(STATE, State.AVAILABLE.value)
        }
        save(editor)
        return readTarget(prefs)
    }

    @Synchronized
    internal fun disable(ctx: Context) {
        val prefs = prefs(ctx)
        abandonSession(ctx, prefs)
        val editor = prefs.edit().remove(VERSION).remove(URL).remove(LABEL)
            .putLong(FETCHED_AT, System.currentTimeMillis())
        clearPending(editor)
        save(editor)
    }

    @Synchronized
    internal fun beginAttempt(ctx: Context, target: Target, automatic: Boolean): Attempt? {
        val prefs = prefs(ctx)
        val current = reconcile(ctx, prefs) ?: return null
        if (current.versionCode != target.versionCode || current.url != target.url) return null
        if (current.state == State.DOWNLOADING || current.state == State.INSTALLING) return null
        val now = System.currentTimeMillis()
        val count = prefs.getInt(ATTEMPT_COUNT, 0).coerceIn(0, 3)
        if (automatic && !UpdateReminderPolicy.automaticInstallDue(
                now, prefs.optionalLong(GLOBAL_ATTEMPT_AT), count, current.state,
            )
        ) return null
        val attempt = Attempt(current, UUID.randomUUID().toString(), automatic, prefs.getInt(SESSION_ID, -1))
        save(prefs.edit().putString(STATE, State.DOWNLOADING.value).putLong(LAST_ATTEMPT_AT, now)
            .putLong(GLOBAL_ATTEMPT_AT, now).putInt(ATTEMPT_COUNT, (count + 1).coerceAtMost(3))
            .putString(ATTEMPT_TOKEN, attempt.token).putBoolean(AUTOMATIC, automatic)
            .putBoolean(CONFIRMATION_DISPATCHED, false).remove(LAST_ERROR))
        return attempt
    }

    @Synchronized
    internal fun isCurrentAttempt(ctx: Context, attempt: Attempt): Boolean = matches(prefs(ctx), attempt)

    @Synchronized
    internal fun sessionReady(ctx: Context, attempt: Attempt, sessionId: Int) {
        val prefs = prefs(ctx)
        if (!matches(prefs, attempt)) throw IOException("The update attempt is no longer pending")
        save(prefs.edit().putInt(SESSION_ID, sessionId).putString(STATE, State.INSTALLING.value))
    }

    @Synchronized
    internal fun attemptFailed(ctx: Context, attempt: Attempt, error: Exception) {
        Log.e(TAG, "Update attempt failed", error)
        val prefs = prefs(ctx)
        if (!matches(prefs, attempt)) return
        val state = readTarget(prefs)?.state
        if (state != State.DOWNLOADING && state != State.INSTALLING) return
        // Retain correlation until a terminal OS result or a new attempt supersedes it.
        save(prefs.edit().putString(STATE, State.FAILED.value)
            .putString(LAST_ERROR, error.message?.take(250) ?: "Update attempt failed"))
    }

    @Synchronized
    internal fun checkFailed(ctx: Context, error: Exception) {
        Log.w(TAG, "Server update check failed; keeping the last published update", error)
        val prefs = prefs(ctx)
        val target = readTarget(prefs) ?: return
        if (target.lastAttemptAt == null && (target.state == State.AVAILABLE || target.state == State.FAILED)) {
            save(prefs.edit().putString(LAST_ERROR, CHECK_ERROR).putString(STATE, State.FAILED.value))
        }
    }

    @Synchronized
    internal fun installResult(ctx: Context, intent: Intent): Boolean {
        val prefs = prefs(ctx)
        if (!matchesResult(prefs, intent)) {
            Log.w(TAG, "Ignoring an unrecognized or superseded install result")
            return false
        }
        val result = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val editor = prefs.edit()
        var dispatch = false
        when (result) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                dispatch = !prefs.getBoolean(CONFIRMATION_DISPATCHED, false)
                editor.putString(STATE, State.ACTION_REQUIRED.value).putBoolean(CONFIRMATION_DISPATCHED, true)
            }
            PackageInstaller.STATUS_SUCCESS -> {
                editor.putString(STATE, State.INSTALLING.value).remove(LAST_ERROR)
                editor.remove(SESSION_ID).remove(ATTEMPT_TOKEN).remove(CONFIRMATION_DISPATCHED)
            }
            else -> {
                val state = if (result == PackageInstaller.STATUS_FAILURE_ABORTED) State.ACTION_REQUIRED else State.FAILED
                val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)?.take(250)
                    ?: "Package installer returned status $result"
                Log.w(TAG, "Package installation did not complete: $message")
                editor.putString(STATE, state.value).putString(LAST_ERROR, message)
                    .remove(SESSION_ID).remove(ATTEMPT_TOKEN).remove(CONFIRMATION_DISPATCHED)
            }
        }
        save(editor)
        reconcile(ctx, prefs)
        return dispatch && readTarget(prefs) != null
    }

    @Synchronized
    internal fun confirmationFailed(ctx: Context, intent: Intent, error: Exception) {
        Log.w(TAG, "System install confirmation could not be opened", error)
        val prefs = prefs(ctx)
        if (!matchesResult(prefs, intent)) return
        save(prefs.edit().putString(STATE, State.ACTION_REQUIRED.value)
            .putString(LAST_ERROR, "Open the app update reminder to retry system confirmation"))
    }

    private fun prefs(ctx: Context): SharedPreferences = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /**
     * Every published update is mandatory: true while one is pending, so the phone
     * stays on the "Update required" screen. The site admin lifts it by turning
     * the manifest off (which clears the pending target).
     */
    @Synchronized
    fun mandatoryPending(ctx: Context): Boolean = try {
        reconcile(ctx, prefs(ctx)) != null
    } catch (error: Exception) {
        Log.w(TAG, "Could not read the pending update", error)
        false
    }

    /** Opens Maryada's own update flow (download progress, then install). */
    fun updateIntent(ctx: Context): Intent = Intent(ctx, MainActivity::class.java).apply {
        action = ACTION_MANUAL_UPDATE
        putExtra(EXTRA_MANUAL_UPDATE, true)
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
    }

    private fun SharedPreferences.optionalLong(key: String): Long? = if (contains(key)) getLong(key, 0) else null

    private fun readTarget(prefs: SharedPreferences): Target? {
        val version = prefs.getLong(VERSION, 0)
        val url = prefs.getString(URL, null) ?: return null
        val since = prefs.optionalLong(PENDING_SINCE) ?: return null
        if (version <= 0) return null
        val state = State.values().firstOrNull { it.value == prefs.getString(STATE, null) } ?: State.AVAILABLE
        return Target(version, url, prefs.getString(LABEL, null) ?: "build $version", since, state,
            prefs.optionalLong(LAST_ATTEMPT_AT))
    }

    private fun reconcile(ctx: Context, prefs: SharedPreferences): Target? {
        val target = readTarget(prefs) ?: return null
        if (UpdateReminderPolicy.shouldClearPending(AppUpdater.currentVersion(ctx), target.versionCode)) {
            abandonSession(ctx, prefs)
            val editor = prefs.edit().putInt(ATTEMPT_COUNT, 0)
            clearPending(editor)
            save(editor)
            return null
        }
        val state = UpdateReminderPolicy.recoverState(
            target.state, System.currentTimeMillis(), target.lastAttemptAt, AppUpdater.hasActiveWork(),
        )
        if (state != target.state) {
            save(prefs.edit().putString(STATE, state.value).putString(LAST_ERROR, "The previous update attempt was interrupted"))
            return target.copy(state = state)
        }
        return target
    }

    private fun clearPending(editor: SharedPreferences.Editor) {
        editor.remove(PENDING_SINCE).remove(STATE).remove(LAST_ATTEMPT_AT).remove(LAST_ERROR)
            .remove(ATTEMPT_TOKEN).remove(AUTOMATIC).remove(SESSION_ID).remove(CONFIRMATION_DISPATCHED)
    }

    private fun matches(prefs: SharedPreferences, attempt: Attempt): Boolean =
        prefs.contains(PENDING_SINCE) && prefs.getLong(VERSION, 0) == attempt.target.versionCode &&
            prefs.getString(ATTEMPT_TOKEN, null) == attempt.token

    private fun matchesResult(prefs: SharedPreferences, intent: Intent): Boolean {
        val token = prefs.getString(ATTEMPT_TOKEN, null) ?: return false
        val sessionId = prefs.getInt(SESSION_ID, -1)
        return prefs.contains(PENDING_SINCE) && sessionId >= 0 &&
            intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1) == sessionId &&
            intent.getLongExtra(AppUpdater.EXTRA_TARGET_VERSION, 0) == prefs.getLong(VERSION, 0) &&
            intent.getStringExtra(AppUpdater.EXTRA_ATTEMPT_TOKEN) == token
    }

    private fun abandonSession(ctx: Context, prefs: SharedPreferences) {
        val sessionId = prefs.getInt(SESSION_ID, -1)
        if (sessionId < 0) return
        try {
            ctx.packageManager.packageInstaller.abandonSession(sessionId)
        } catch (error: Exception) {
            Log.w(TAG, "Could not abandon the previous update session $sessionId", error)
        }
    }

    private fun save(editor: SharedPreferences.Editor) {
        if (!editor.commit()) throw IOException("Could not persist update state")
    }
}