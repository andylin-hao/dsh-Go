package io.github.ccch1mneyyy.dsh_app.phone

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import io.github.ccch1mneyyy.dsh_app.MainActivity
import io.github.ccch1mneyyy.dsh_app.R
import io.github.ccch1mneyyy.dsh_app.i18n.AppStrings
import io.github.ccch1mneyyy.dsh_app.runtime.DshService

/**
 * Keeps the process, and with it Dart's dsh-go-link connections to computers, up while any
 * computer may use the phone (docs/design/remote-agents.md). Without it Android freezes the app in
 * the background (seen on a vivo with Android 16 within seconds): the link stops answering and the
 * agent's call fails. When [DshService] is already in the foreground it keeps the process alive on
 * its own, so this service stands down to avoid showing two persistent notifications at once, and
 * steps back in if [DshService] stops while a computer is still linked.
 */
class PhoneLinkService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannel(this)
        val n = notification(this)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(NOTIFICATION_ID, n)
            }
            if (!shouldRun(wanted, DshService.isRunning)) {
                running = false
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE)
                else @Suppress("DEPRECATION") stopForeground(true)
                stopSelf(startId)
                return START_NOT_STICKY
            }
            running = true
        } catch (e: Exception) {
            Log.w("DshPhoneLink", "link service could not go foreground", e)
            running = false
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL_ID = "dsh-phone-link"
        private const val NOTIFICATION_ID = 3091

        @Volatile var running = false
            private set

        @Volatile private var wanted = false

        /** Only run our own foreground notification when a computer is linked and [DshService] isn't already keeping the process up. */
        internal fun shouldRun(linkWanted: Boolean, localServiceRunning: Boolean): Boolean =
            linkWanted && !localServiceRunning

        /** Records whether computers need background keepalive ([on]) and reconciles with [DshService]. */
        fun ensure(context: Context, on: Boolean): Boolean {
            wanted = on
            return reconcile(context)
        }

        /** Starts or stops the service to match [wanted] and [DshService.isRunning]. */
        fun reconcile(context: Context): Boolean {
            val need = shouldRun(wanted, DshService.isRunning)
            if (need == running) return running
            try {
                if (need) {
                    context.startForegroundService(Intent(context, PhoneLinkService::class.java))
                    running = true
                } else {
                    context.stopService(Intent(context, PhoneLinkService::class.java))
                    running = false
                }
            } catch (e: Exception) {
                // Background start refused (a vendor policy): the link still works while the app is open.
                Log.w("DshPhoneLink", "link service ${if (need) "start" else "stop"} refused", e)
                running = false
            }
            return running
        }

        private fun ensureChannel(context: Context) {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, AppStrings.get(context, R.string.phone_link_channel), NotificationManager.IMPORTANCE_MIN).apply {
                    setShowBadge(false)
                },
            )
        }

        private fun notification(context: Context): Notification {
            val open = PendingIntent.getActivity(
                context, NOTIFICATION_ID,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            return Notification.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_stat_dsh)
                .setContentTitle(AppStrings.APP_NAME)
                .setContentText(AppStrings.get(context, R.string.phone_link_running))
                .setOngoing(true)
                .setContentIntent(open)
                .addAction(Notification.Action.Builder(null, AppStrings.get(context, R.string.service_exit_app), DshService.exitAppPendingIntent(context, NOTIFICATION_ID + 100)).build())
                .build()
        }
    }
}
