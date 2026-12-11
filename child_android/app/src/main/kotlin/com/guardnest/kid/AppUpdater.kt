package com.guardnest.kid

import android.app.KeyguardManager
import android.app.PendingIntent
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.Source
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.HttpsURLConnection

// Server manifest: appConfig/kid -> enabled, versionCode, url, optional versionName.
object AppUpdater {
    const val ACTION_INSTALL_RESULT = "com.guardnest.kid.UPDATE_INSTALL_RESULT"
    internal const val EXTRA_TARGET_VERSION = "com.guardnest.kid.extra.UPDATE_TARGET_VERSION"
    internal const val EXTRA_ATTEMPT_TOKEN = "com.guardnest.kid.extra.UPDATE_ATTEMPT_TOKEN"

    private const val TAG = "AppUpdater"
    private const val MAX_APK_BYTES = 100L * 1024 * 1024
    private const val MAX_REDIRECTS = 5
    private const val DOWNLOAD_TIMEOUT_MS = 15L * 60 * 1000
    private val checking = AtomicBoolean(false)

    enum class Stage { DOWNLOADING, INSTALLING }

    /** [percent] is null when the server does not report the file size. */
    data class Progress(val stage: Stage, val percent: Int?, val at: Long = SystemClock.elapsedRealtime())

    @Volatile internal var progress: Progress? = null

    // A lost installer result must not leave the screen saying "installing" forever.
    private const val INSTALL_DISPLAY_MS = 15L * 60 * 1000

    fun currentProgress(): Progress? = progress?.takeIf {
        it.stage == Stage.DOWNLOADING || SystemClock.elapsedRealtime() - it.at < INSTALL_DISPLAY_MS
    }

    // OTA compares the monotonic package code, not the per-release display revision.
    fun versionLabel(ctx: Context): String = try {
        val info = ctx.packageManager.getPackageInfo(ctx.packageName, 0)
        "v${info.versionName}(${BuildConfig.RELEASE_REVISION})"
    } catch (_: Exception) {
        ""
    }

    internal fun currentVersion(ctx: Context): Long? = try {
        versionCode(ctx.packageManager.getPackageInfo(ctx.packageName, 0))
    } catch (error: Exception) {
        Log.w(TAG, "Cannot read the installed app version", error)
        null
    }

    enum class CheckResult { UP_TO_DATE, DOWNLOADING, BUSY, FAILED }

    // The existing service calls this overload; ordinary devices only get a reminder.
    fun checkAndUpdate(ctx: Context) = checkInBackground(ctx)

    fun checkInBackground(ctx: Context) = check(ctx, manual = false, onResult = null)

    // Only an explicit user action should call this overload, even with a null callback.
    fun checkAndUpdate(ctx: Context, onResult: ((CheckResult) -> Unit)?) = check(ctx, manual = true, onResult = onResult)

    internal fun hasActiveWork(): Boolean = checking.get()

    internal fun isDeviceOwner(ctx: Context): Boolean = try {
        (ctx.getSystemService(Context.DEVICE_POLICY_SERVICE) as? DevicePolicyManager)
            ?.isDeviceOwnerApp(ctx.packageName) == true
    } catch (error: Exception) {
        Log.w(TAG, "Cannot determine device-owner status", error)
        false
    }

    private fun userPresent(ctx: Context): Boolean {
        val power = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val keyguard = ctx.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        return power?.isInteractive == true && keyguard?.isKeyguardLocked != true
    }

    // Android 12+ installs silently only when this app installed the current copy itself.
    private fun canUpdateSilently(ctx: Context): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && try {
        ctx.packageManager.getInstallSourceInfo(ctx.packageName).installingPackageName == ctx.packageName
    } catch (error: Exception) {
        Log.w(TAG, "Cannot read the install source", error)
        false
    }

    private fun check(ctx: Context, manual: Boolean, onResult: ((CheckResult) -> Unit)?) {
        val app = ctx.applicationContext
        val report: (CheckResult) -> Unit = { result ->
            if (onResult != null) Handler(Looper.getMainLooper()).post { onResult(result) }
        }
        UpdateReminder.sync(app)
        if (!checking.compareAndSet(false, true)) {
            report(CheckResult.BUSY)
            return
        }
        val checkFailed: (Exception) -> Unit = { error ->
            try {
                UpdateReminder.checkFailed(app, error)
            } catch (storageError: Exception) {
                Log.e(TAG, "Could not persist the failed update check", storageError)
            } finally {
                checking.set(false)
                UpdateReminder.sync(app)
                report(CheckResult.FAILED)
            }
        }
        try {
            if (!UpdateReminder.claimCheck(app, manual)) {
                checking.set(false)
                return
            }
            FirebaseFirestore.getInstance().collection("appConfig").document("kid").get(Source.SERVER)
                .addOnSuccessListener { doc ->
                    try {
                        if (doc.metadata.isFromCache || doc.metadata.hasPendingWrites()) {
                            throw IOException("The update manifest is not server-confirmed")
                        }
                        if (!doc.exists()) throw IOException("The update manifest is missing")
                        val enabled = doc.get("enabled")
                        if (enabled == false) {
                            UpdateReminder.disable(app)
                            checking.set(false)
                            UpdateReminder.sync(app)
                            report(CheckResult.UP_TO_DATE)
                            return@addOnSuccessListener
                        }
                        if (enabled != null && enabled !is Boolean) throw IOException("Invalid update enabled flag")
                        val number = doc.get("versionCode") as? Number ?: throw IOException("Missing update version code")
                        val version = number.toLong()
                        if (version <= 0 || number.toDouble() != version.toDouble()) throw IOException("Invalid update version code")
                        val url = httpsUrl(doc.getString("url") ?: throw IOException("Missing APK URL")).toExternalForm()
                        val label = listOf(doc.get("versionName"), doc.get("name"))
                            .filterIsInstance<String>().firstOrNull { it.isNotBlank() }
                        val target = UpdateReminder.publish(app, version, url, label)
                        UpdateReminder.sync(app)
                        if (target == null) {
                            checking.set(false)
                            report(CheckResult.UP_TO_DATE)
                            return@addOnSuccessListener
                        }
                        // A prompt-based install only starts while the child can see it.
                        if (!manual && !isDeviceOwner(app) && !canUpdateSilently(app) && !userPresent(app)) {
                            checking.set(false)
                            return@addOnSuccessListener
                        }
                        val attempt = UpdateReminder.beginAttempt(app, target, automatic = !manual)
                        if (attempt == null) {
                            checking.set(false)
                            report(CheckResult.BUSY)
                            return@addOnSuccessListener
                        }
                        val worker = Thread({
                            try {
                                val installer = app.packageManager.packageInstaller
                                if (attempt.previousSessionId >= 0 && installer.getSessionInfo(attempt.previousSessionId) != null) {
                                    installer.abandonSession(attempt.previousSessionId)
                                }
                                val apk = downloadApk(app, attempt)
                                progress = Progress(Stage.INSTALLING, null)
                                UpdateReminder.sync(app)
                                installApk(app, apk, attempt)
                            } catch (error: Exception) {
                                progress = null
                                try {
                                    UpdateReminder.attemptFailed(app, attempt, error)
                                } catch (storageError: Exception) {
                                    Log.e(TAG, "Could not persist the failed update attempt", storageError)
                                }
                                report(CheckResult.FAILED)
                            } finally {
                                checking.set(false)
                                UpdateReminder.sync(app)
                            }
                        }, "guardnest-update").apply { isDaemon = true }
                        UpdateReminder.sync(app)
                        report(CheckResult.DOWNLOADING)
                        try {
                            worker.start()
                        } catch (error: Exception) {
                            UpdateReminder.attemptFailed(app, attempt, error)
                            throw error
                        }
                    } catch (error: Exception) {
                        checkFailed(error)
                    }
                }
                .addOnFailureListener { checkFailed(it) }
        } catch (error: Exception) {
            checkFailed(error)
        }
    }

    private fun downloadApk(ctx: Context, attempt: UpdateReminder.Attempt): File {
        val target = attempt.target
        requireNewerVersion(ctx, target.versionCode)
        progress = Progress(Stage.DOWNLOADING, 0)
        val directory = File(ctx.cacheDir, "guardnest-updates")
        if (!directory.isDirectory && !directory.mkdirs()) throw IOException("Cannot create the APK cache")
        val apk = File(directory, "update-${target.versionCode}.apk")
        if (apk.exists()) {
            try {
                validateApk(ctx, apk, target.versionCode)
                return apk
            } catch (error: Exception) {
                Log.w(TAG, "Discarding an invalid cached APK", error)
                if (!apk.delete()) throw IOException("Cannot remove the invalid cached APK", error)
            }
        }
        val partial = File(directory, "update-${target.versionCode}.partial.apk")
        directory.listFiles()?.filter { it != apk }?.forEach {
            if (!it.delete()) Log.w(TAG, "Could not remove obsolete APK cache entry ${it.name}")
        }
        var url = httpsUrl(target.url)
        val startedAt = SystemClock.elapsedRealtime()
        try {
            for (redirect in 0..MAX_REDIRECTS) {
                ensureAttempt(ctx, attempt, startedAt)
                val connection = (url.openConnection() as HttpsURLConnection).apply {
                    connectTimeout = 30_000
                    readTimeout = 60_000
                    instanceFollowRedirects = false
                    setRequestProperty("Accept-Encoding", "identity")
                }
                try {
                    val response = connection.responseCode
                    if (response in listOf(301, 302, 303, 307, 308)) {
                        if (redirect == MAX_REDIRECTS) throw IOException("Too many APK redirects")
                        val location = connection.getHeaderField("Location") ?: throw IOException("Missing APK redirect location")
                        url = httpsUrl(URL(url, location).toExternalForm())
                        continue
                    }
                    if (response != HttpURLConnection.HTTP_OK) throw IOException("APK download failed (HTTP $response)")
                    val expectedBytes = connection.contentLengthLong
                    if (expectedBytes == 0L || expectedBytes > MAX_APK_BYTES) throw IOException("APK size is invalid or exceeds 100 MiB")
                    if (expectedBytes < 0) progress = Progress(Stage.DOWNLOADING, null)
                    connection.inputStream.use { input ->
                        FileOutputStream(partial).use { output ->
                            val buffer = ByteArray(64 * 1024)
                            var total = 0L
                            var shown = 0
                            var notifiedAt = 0L
                            while (true) {
                                ensureAttempt(ctx, attempt, startedAt)
                                val count = input.read(buffer)
                                if (count < 0) break
                                total += count
                                if (total > MAX_APK_BYTES) throw IOException("APK exceeds 100 MiB")
                                output.write(buffer, 0, count)
                                if (expectedBytes > 0) {
                                    val percent = (total * 100 / expectedBytes).toInt().coerceIn(0, 100)
                                    if (percent != shown) {
                                        shown = percent
                                        progress = Progress(Stage.DOWNLOADING, percent)
                                        // Android drops notification updates posted faster than a few per second.
                                        val now = SystemClock.elapsedRealtime()
                                        if (now - notifiedAt >= 1000L) {
                                            notifiedAt = now
                                            UpdateReminder.sync(ctx)
                                        }
                                    }
                                }
                            }
                            if (total == 0L || (expectedBytes >= 0 && total != expectedBytes)) throw IOException("APK download is incomplete")
                            output.fd.sync()
                        }
                    }
                    validateApk(ctx, partial, target.versionCode)
                    if (!partial.renameTo(apk)) throw IOException("Cannot finalize the cached APK")
                    return apk
                } finally {
                    connection.disconnect()
                }
            }
            throw IOException("APK redirect limit exceeded")
        } finally {
            if (partial.exists() && !partial.delete()) Log.w(TAG, "Could not remove an incomplete APK")
        }
    }

    private fun ensureAttempt(ctx: Context, attempt: UpdateReminder.Attempt, startedAt: Long) {
        if (SystemClock.elapsedRealtime() - startedAt >= DOWNLOAD_TIMEOUT_MS) throw IOException("APK download timed out")
        if (!UpdateReminder.isCurrentAttempt(ctx, attempt)) throw IOException("The update attempt was superseded")
    }

    private fun validateApk(ctx: Context, apk: File, expectedVersion: Long) {
        if (!apk.isFile || apk.length() <= 0 || apk.length() > MAX_APK_BYTES) throw IOException("Invalid APK size")
        val info = ctx.packageManager.getPackageArchiveInfo(apk.absolutePath, 0) ?: throw IOException("Cannot read the APK package")
        if (info.packageName != ctx.packageName) throw IOException("APK package does not match this app")
        if (versionCode(info) != expectedVersion) throw IOException("APK version does not match the published version")
        // PackageInstaller performs the final signing-certificate and platform checks.
    }

    private fun requireNewerVersion(ctx: Context, expectedVersion: Long) {
        val installed = currentVersion(ctx) ?: throw IOException("Cannot read the installed app version")
        if (!UpdateReminderPolicy.isUpdateAvailable(installed, expectedVersion)) throw IOException("APK is not newer than the installed app")
    }

    private fun installApk(ctx: Context, apk: File, attempt: UpdateReminder.Attempt) {
        validateApk(ctx, apk, attempt.target.versionCode)
        requireNewerVersion(ctx, attempt.target.versionCode)
        if (!UpdateReminder.isCurrentAttempt(ctx, attempt)) throw IOException("The update attempt was superseded")
        val installer = ctx.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(ctx.packageName)
            setSize(apk.length())
            // Android falls back to its confirmation prompt when a silent update isn't allowed.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            }
        }
        val sessionId = installer.createSession(params)
        var committed = false
        try {
            // Record the session before streaming so an interrupted write can be abandoned later.
            UpdateReminder.sessionReady(ctx, attempt, sessionId)
            installer.openSession(sessionId).use { session ->
                apk.inputStream().use { input ->
                    session.openWrite("guardnest_update", 0, apk.length()).use { output ->
                        input.copyTo(output)
                        session.fsync(output)
                    }
                }
                val intent = Intent(ctx, UpdateInstallReceiver::class.java).apply {
                    action = ACTION_INSTALL_RESULT
                    putExtra(EXTRA_TARGET_VERSION, attempt.target.versionCode)
                    putExtra(EXTRA_ATTEMPT_TOKEN, attempt.token)
                }
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                val pending = PendingIntent.getBroadcast(ctx, sessionId, intent, flags)
                if (!UpdateReminder.isCurrentAttempt(ctx, attempt)) {
                    throw IOException("The update attempt is no longer authorized")
                }
                session.commit(pending.intentSender)
                committed = true
            }
        } catch (error: Exception) {
            if (!committed) throw error
            Log.w(TAG, "Install committed; waiting for its result despite a session-close error", error)
        } finally {
            if (!committed) {
                try {
                    installer.abandonSession(sessionId)
                } catch (error: Exception) {
                    Log.w(TAG, "Could not abandon the uncommitted install session", error)
                }
            }
        }
    }

    private fun httpsUrl(value: String): URL {
        val url = URL(value)
        if (!url.protocol.equals("https", ignoreCase = true) || url.host.isBlank() || url.userInfo != null) {
            throw IOException("APK URLs and redirects must use HTTPS without embedded credentials")
        }
        return url
    }

    private fun versionCode(info: PackageInfo): Long = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        info.longVersionCode
    } else {
        @Suppress("DEPRECATION")
        info.versionCode.toLong()
    }
}
