package cn.com.omnimind.bot.agent.runtime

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
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import cn.com.omnimind.baselib.util.OmniLog
import cn.com.omnimind.bot.R
import cn.com.omnimind.bot.activity.MainActivity

/** Foreground lease for the bundled Tailscale dialer process. */
class OmniTailnetService : Service() {
    companion object {
        private const val TAG = "OmniTailnetService"
        private const val CHANNEL_ID = "omni_tailnet_connection"
        private const val NOTIFICATION_ID = 2048130
        private const val EXTRA_LEASE_ID = "leaseId"

        fun start(context: Context, leaseId: String) {
            val intent = Intent(context, OmniTailnetService::class.java)
                .putExtra(EXTRA_LEASE_ID, leaseId)
            runCatching {
                ContextCompat.startForegroundService(context, intent)
            }.onFailure { error ->
                OmniLog.w(TAG, "Tailscale foreground service unavailable", error)
            }
        }

        fun stop(context: Context) {
            runCatching {
                context.stopService(Intent(context, OmniTailnetService::class.java))
            }
        }
    }

    private var leaseId: String? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
        try {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                buildNotification(),
                if (Build.VERSION.SDK_INT >= 34) {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                } else {
                    0
                },
            )
            OmniLog.d(TAG, "Tailscale foreground service created")
        } catch (error: Exception) {
            OmniLog.w(TAG, "Could not show Tailscale foreground notification", error)
            stopSelf()
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val incomingLease = intent?.getStringExtra(EXTRA_LEASE_ID)
        if (incomingLease != null) {
            leaseId = incomingLease
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int) {
        handleForegroundTimeout()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        handleForegroundTimeout()
    }

    private fun handleForegroundTimeout() {
        val currentLease = leaseId
        leaseId = null
        TailnetConnectionManager.getIfInitialized()?.handleServiceTimeout(currentLease)
        stopSelf()
    }

    override fun onDestroy() {
        val currentLease = leaseId
        leaseId = null
        OmniLog.d(TAG, "Tailscale foreground service destroyed")
        TailnetConnectionManager.getIfInitialized()?.handleServiceDestroyed(currentLease)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun createChannel() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                "内置 Tailscale 连接",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "保持内置 Tailscale 隧道连接"
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
            },
        )
    }

    private fun buildNotification(): Notification {
        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val openAppPendingIntent = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("内置 Tailscale 连接")
            .setContentText("正在保持安全隧道连接")
            .setContentIntent(openAppPendingIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }
}
