package ai.type.agent.coder

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log

/**
 * Dịch vụ Foreground chạy ngầm 24/7 giúp giữ tiến trình đọc thông báo Vietcombank luôn sống
 * trên Xiaomi/MIUI/HyperOS/OPPO/Samsung, tự phát hiện khi có mạng trở lại để xả hàng đợi retry
 * và tự gọi requestRebind nếu hệ thống Android ngắt kết nối NotificationListenerService.
 */
class BankListenerKeepAliveService : Service() {

    companion object {
        private const val TAG = "BankKeepAliveService"
        private const val CHANNEL_ID = "aitype_vcb_listener_keepalive"
        private const val CHANNEL_NAME = "Lắng nghe thông báo Vietcombank 24/7"
        private const val NOTIFICATION_ID = 42019
        private const val WATCHDOG_INTERVAL_MS = 3 * 60 * 1000L
        const val ACTION_START_OR_UPDATE = "ai.type.agent.coder.action.START_KEEPALIVE"
        const val ACTION_STOP = "ai.type.agent.coder.action.STOP_KEEPALIVE"

        @Volatile
        var isRunning: Boolean = false
            private set

        fun syncState(context: Context) {
            val appCtx = context.applicationContext
            val shouldRun = BankNotificationListenerService.isEnabled(appCtx) &&
                BankNotificationListenerService.isPermissionGranted(appCtx)
            if (shouldRun) {
                startOrUpdate(appCtx)
            } else {
                stop(appCtx)
            }
        }

        fun startOrUpdate(context: Context) {
            val appCtx = context.applicationContext
            val intent = Intent(appCtx, BankListenerKeepAliveService::class.java).apply {
                action = ACTION_START_OR_UPDATE
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    appCtx.startForegroundService(intent)
                } else {
                    appCtx.startService(intent)
                }
            } catch (e: Exception) {
                // Tránh crash ForegroundServiceStartNotAllowedException khi Android 14+ chặn khởi chạy từ nền
                Log.w(TAG, "Cannot start foreground keep-alive service right now: ${e.message}")
            }
        }

        fun updateNotificationIfRunning(context: Context) {
            if (!isRunning) return
            val appCtx = context.applicationContext
            try {
                val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
                ensureChannel(appCtx, nm)
                nm.notify(NOTIFICATION_ID, buildNotification(appCtx))
            } catch (e: Exception) {
                Log.w(TAG, "updateNotificationIfRunning error: ${e.message}")
            }
        }

        fun stop(context: Context) {
            val appCtx = context.applicationContext
            try {
                appCtx.stopService(Intent(appCtx, BankListenerKeepAliveService::class.java))
            } catch (e: Exception) {
                Log.w(TAG, "stop keep-alive service error: ${e.message}")
            }
            isRunning = false
        }

        private fun ensureChannel(context: Context, nm: NotificationManager) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val existing = nm.getNotificationChannel(CHANNEL_ID)
                if (existing == null) {
                    val channel = NotificationChannel(
                        CHANNEL_ID,
                        CHANNEL_NAME,
                        NotificationManager.IMPORTANCE_LOW,
                    ).apply {
                        description = "Giữ kết nối lắng nghe thông báo Vietcombank và tự đồng bộ lại khi có mạng."
                        setShowBadge(false)
                        setSound(null, null)
                        enableVibration(false)
                        enableLights(false)
                    }
                    nm.createNotificationChannel(channel)
                }
            }
        }

        private fun buildNotification(context: Context): Notification {
            val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingIntent = PendingIntent.getActivity(context, 0, launchIntent, pendingFlags)

            val pendingCount = BankNotificationListenerService.getPendingRetryCount(context)
            val connected = BankNotificationListenerService.isServiceConnected()
            val contentText = when {
                pendingCount > 0 -> "Đang chờ mạng để gửi bù $pendingCount thông báo Vietcombank..."
                !connected -> "Đang giữ kết nối lại dịch vụ đọc thông báo Vietcombank..."
                else -> "Đang lắng nghe 24/7 · Tự động lưu biến động số dư về apiv3.type.vn"
            }

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }

            val smallIcon = context.applicationInfo.icon.takeIf { it != 0 }
                ?: android.R.drawable.stat_notify_sync

            return builder
                .setContentTitle("AI Type Agent · Vietcombank 24/7")
                .setContentText(contentText)
                .setSmallIcon(smallIcon)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(pendingIntent)
                .build()
        }
    }

    private val watchdogHandler = Handler(Looper.getMainLooper())
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var watchdogActive = false

    private val watchdogRunnable = object : Runnable {
        override fun run() {
            val appCtx = applicationContext
            val shouldKeep = BankNotificationListenerService.isEnabled(appCtx) &&
                BankNotificationListenerService.isPermissionGranted(appCtx)
            if (!shouldKeep) {
                stopSelf()
                return
            }
            if (!BankNotificationListenerService.isServiceConnected()) {
                BankNotificationListenerService.requestServiceRebind(appCtx)
            }
            if (BankNotificationListenerService.getPendingRetryCount(appCtx) > 0) {
                BankNotificationListenerService.flushPendingQueueAsync(appCtx)
            }
            updateNotificationIfRunning(appCtx)
            watchdogHandler.postDelayed(this, WATCHDOG_INTERVAL_MS)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        registerNetworkRecoveryCallback()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }

        val appCtx = applicationContext
        val shouldKeep = BankNotificationListenerService.isEnabled(appCtx) &&
            BankNotificationListenerService.isPermissionGranted(appCtx)
        if (!shouldKeep) {
            stopSelf()
            return START_NOT_STICKY
        }

        if (!promoteToForeground()) {
            stopSelf()
            return START_NOT_STICKY
        }

        isRunning = true
        BankNotificationListenerService.requestServiceRebind(appCtx)
        BankNotificationListenerService.flushPendingQueueAsync(appCtx)

        if (!watchdogActive) {
            watchdogActive = true
            watchdogHandler.postDelayed(watchdogRunnable, WATCHDOG_INTERVAL_MS)
        }

        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        val appCtx = applicationContext
        if (BankNotificationListenerService.isEnabled(appCtx) &&
            BankNotificationListenerService.isPermissionGranted(appCtx)
        ) {
            BankNotificationListenerService.requestServiceRebind(appCtx)
            scheduleSafeRestart(appCtx)
        }
    }

    override fun onDestroy() {
        watchdogActive = false
        watchdogHandler.removeCallbacks(watchdogRunnable)
        unregisterNetworkRecoveryCallback()
        isRunning = false
        super.onDestroy()
    }

    private fun promoteToForeground(): Boolean {
        return try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            if (nm != null) {
                ensureChannel(this, nm)
            }
            val notification = buildNotification(this)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            true
        } catch (e: Exception) {
            Log.w(TAG, "promoteToForeground failed: ${e.message}")
            false
        }
    }

    private fun registerNetworkRecoveryCallback() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N || networkCallback != null) return
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    val appCtx = applicationContext
                    if (BankNotificationListenerService.getPendingRetryCount(appCtx) > 0) {
                        Log.i(TAG, "Network recovered -> flushing pending Vietcombank notifications")
                        BankNotificationListenerService.flushPendingQueueAsync(appCtx, forceImmediate = true)
                    }
                    if (!BankNotificationListenerService.isServiceConnected()) {
                        BankNotificationListenerService.requestServiceRebind(appCtx)
                    }
                }
            }
            cm.registerDefaultNetworkCallback(cb)
            networkCallback = cb
        } catch (e: Exception) {
            Log.w(TAG, "registerDefaultNetworkCallback failed: ${e.message}")
        }
    }

    private fun unregisterNetworkRecoveryCallback() {
        val cb = networkCallback ?: return
        networkCallback = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            try {
                val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                cm?.unregisterNetworkCallback(cb)
            } catch (_: Exception) {}
        }
    }

    private fun scheduleSafeRestart(context: Context) {
        try {
            val restartIntent = Intent(context, BankListenerBootReceiver::class.java).apply {
                action = BankListenerBootReceiver.ACTION_RESTART_KEEPALIVE
            }
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_ONE_SHOT
            }
            val pi = PendingIntent.getBroadcast(context, 42020, restartIntent, flags)
            val am = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            am.set(
                AlarmManager.ELAPSED_REALTIME_WAKEUP,
                SystemClock.elapsedRealtime() + 2_000L,
                pi,
            )
        } catch (e: Exception) {
            Log.w(TAG, "scheduleSafeRestart failed: ${e.message}")
        }
    }
}
