package com.guardnest.kid

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

object TempAccessNotice {
    private const val NOTIF_ID = 1002
    private const val CHANNEL_ID = "maryada_banking_access"

    fun begin(ctx: Context): Boolean {
        if (!ChildStore.beginTemporaryAccess(ctx)) return false
        post(ctx)
        return true
    }

    fun sync(ctx: Context) {
        if (!ChildStore.isPaired(ctx) || !ChildStore.tempAccessNotice(ctx)) {
            cancelLegacy(ctx)
            return
        }
        if (!Permissions.hasAccessibility(ctx)) ChildStore.markTemporaryAccessPaused(ctx)
        post(ctx)
    }

    private fun post(ctx: Context) {
        try {
            val manager = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(NotificationChannel(
                    CHANNEL_ID, "Restore monitoring after banking", NotificationManager.IMPORTANCE_DEFAULT,
                ))
            }
            val open = PendingIntent.getActivity(
                ctx, NOTIF_ID, Intent(ctx, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val dismissed = PendingIntent.getBroadcast(
                ctx, NOTIF_ID, Intent(ctx, DismissReceiver::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(ctx, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION") Notification.Builder(ctx)
            }
            val text = "Monitoring is paused. Restore App blocking after banking. Chrome, WhatsApp and YouTube are temporarily restricted."
            manager.notify(NOTIF_ID, builder
                .setSmallIcon(android.R.drawable.stat_sys_warning)
                .setContentTitle("Temporary Access is active")
                .setContentText(text)
                .setStyle(Notification.BigTextStyle().bigText(text))
                .setContentIntent(open)
                .setDeleteIntent(dismissed)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build())
        } catch (e: Exception) {
            Diag.warn(ctx, "temporaryAccessNotice", e)
        }
    }

    fun cancelLegacy(ctx: Context): Boolean = try {
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(NOTIF_ID)
        true
    } catch (e: Exception) {
        Diag.warn(ctx, "cancelLegacyTempAccessNotice", e)
        false
    }

    class DismissReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent?) = sync(context.applicationContext)
    }
}
