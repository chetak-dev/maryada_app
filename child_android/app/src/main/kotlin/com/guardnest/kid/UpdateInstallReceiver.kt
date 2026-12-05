package com.guardnest.kid

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.util.Log
import java.io.IOException

// Only a matching persisted install attempt may dispatch system confirmation.
class UpdateInstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != AppUpdater.ACTION_INSTALL_RESULT) return
        if (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, -1) != PackageInstaller.STATUS_PENDING_USER_ACTION) {
            AppUpdater.progress = null
        }
        try {
            val dispatch = UpdateReminder.installResult(context, intent)
            if (dispatch && intent.getIntExtra(PackageInstaller.EXTRA_STATUS, -1) == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                try {
                    val confirm = if (Build.VERSION.SDK_INT >= 33) {
                        intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                    }
                    if (confirm == null) throw IOException("Package installer did not provide a confirmation intent")
                    context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (error: Exception) {
                    UpdateReminder.confirmationFailed(context, intent, error)
                }
            }
        } catch (error: Exception) {
            Log.e("UpdateInstallReceiver", "Could not record the package installer result", error)
        } finally {
            UpdateReminder.sync(context)
        }
    }
}
