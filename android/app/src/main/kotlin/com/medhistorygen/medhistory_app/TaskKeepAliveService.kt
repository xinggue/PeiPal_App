package com.medhistorygen.medhistory_app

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
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

class TaskKeepAliveService : Service() {
    companion object {
        const val ACTION_START = "com.xinggue.docmasterPei.action.KEEP_ALIVE_START"
        const val ACTION_UPDATE = "com.xinggue.docmasterPei.action.KEEP_ALIVE_UPDATE"
        const val ACTION_STOP = "com.xinggue.docmasterPei.action.KEEP_ALIVE_STOP"

        const val EXTRA_TITLE = "extra_title"
        const val EXTRA_BODY = "extra_body"

        const val CHANNEL_RUNNING = "peipal_task_running"
        const val CHANNEL_DONE = "peipal_task_done"

        private const val FOREGROUND_NOTIFICATION_ID = 41001
        private const val WAKE_LOCK_TIMEOUT_MS = 10L * 60L * 1000L

        fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager =
                context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                    ?: return

            val runningChannel = NotificationChannel(
                CHANNEL_RUNNING,
                "后台任务运行中",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "文书生成、语音转写或图像识别进行时的常驻进度通知"
                setShowBadge(false)
                enableVibration(false)
                setSound(null, null)
            }
            manager.createNotificationChannel(runningChannel)

            val doneChannel = NotificationChannel(
                CHANNEL_DONE,
                "任务完成提醒",
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = "应用在后台完成或结束任务时的提醒通知"
            }
            manager.createNotificationChannel(doneChannel)
        }

        fun buildLaunchPendingIntent(context: Context, requestCode: Int): PendingIntent {
            val launchIntent = Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_MAIN
                addCategory(Intent.CATEGORY_LAUNCHER)
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            }
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            return PendingIntent.getActivity(context, requestCode, launchIntent, flags)
        }

        fun showCompletionNotification(
            context: Context,
            notificationId: Int,
            title: String,
            body: String,
        ) {
            ensureChannels(context)
            val safeId = if (notificationId == FOREGROUND_NOTIFICATION_ID) {
                FOREGROUND_NOTIFICATION_ID + 1
            } else {
                notificationId
            }
            val notification = NotificationCompat.Builder(context, CHANNEL_DONE)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                .setContentIntent(buildLaunchPendingIntent(context, safeId))
                .build()
            try {
                NotificationManagerCompat.from(context).notify(safeId, notification)
            } catch (_: SecurityException) {
                // 未授 POST_NOTIFICATIONS 权限时静默忽略
            }
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var isForegroundStarted = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: ACTION_START
        if (action == ACTION_STOP) {
            stopGracefully()
            return START_NOT_STICKY
        }

        val title = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }
            ?: "正在执行后台任务"
        val body = intent?.getStringExtra(EXTRA_BODY)?.takeIf { it.isNotBlank() }
            ?: "请保持网络连接"

        ensureChannels(this)
        val notification = buildRunningNotification(title, body)

        if (!isForegroundStarted) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        FOREGROUND_NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                    )
                } else {
                    startForeground(FOREGROUND_NOTIFICATION_ID, notification)
                }
                isForegroundStarted = true
            } catch (_: Exception) {
                stopGracefully()
                return START_NOT_STICKY
            }
        } else {
            try {
                NotificationManagerCompat.from(this)
                    .notify(FOREGROUND_NOTIFICATION_ID, notification)
            } catch (_: SecurityException) {
                // ignore
            }
        }

        refreshWakeLock()
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopGracefully()
    }

    override fun onDestroy() {
        releaseWakeLock()
        isForegroundStarted = false
        super.onDestroy()
    }

    private fun buildRunningNotification(title: String, body: String): Notification {
        return NotificationCompat.Builder(this, CHANNEL_RUNNING)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(buildLaunchPendingIntent(this, FOREGROUND_NOTIFICATION_ID))
            .build()
    }

    private fun refreshWakeLock() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            if (wakeLock == null) {
                wakeLock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "PeiPal:TaskKeepAlive",
                ).apply {
                    setReferenceCounted(false)
                }
            }
            wakeLock?.acquire(WAKE_LOCK_TIMEOUT_MS)
        } catch (_: Exception) {
            // WakeLock 非强依赖，获取失败时不影响前台服务运行
        }
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Exception) {
            // ignore
        } finally {
            wakeLock = null
        }
    }

    private fun stopGracefully() {
        releaseWakeLock()
        if (isForegroundStarted) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            isForegroundStarted = false
        }
        stopSelf()
    }
}
