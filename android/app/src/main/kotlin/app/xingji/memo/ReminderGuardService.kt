package app.xingji.memo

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
import java.util.Calendar
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Optional, opt-in pure-Kotlin foreground service (zero FlutterEngine / zero
 * vault key access). Shows a low-priority silent ongoing status notification
 * so aggressive OEMs keep reminder schedules resilient while main UI is closed.
 */
class ReminderGuardService : Service() {
    companion object {
        const val CHANNEL = "xingji_background_guard"
        private const val NOTIFICATION_ID = 31029
        private const val PREF_FILE = "xingji_device"
        private const val KEY_ENABLED = "guard_enabled"
        private const val KEY_LAST_ERROR = "guard_last_error"

        private val running = AtomicBoolean(false)

        private fun prefs(c: Context) = c.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        private fun manager(c: Context) = c.getSystemService(NotificationManager::class.java)

        fun isEnabled(c: Context): Boolean = prefs(c).getBoolean(KEY_ENABLED, false)
        fun isRunning(): Boolean = running.get()
        fun lastError(c: Context): String = prefs(c).getString(KEY_LAST_ERROR, "") ?: ""

        private fun setLastError(c: Context, error: String) {
            prefs(c).edit().putString(KEY_LAST_ERROR, error).apply()
        }

        fun createChannel(c: Context) {
            val channel = NotificationChannel(
                CHANNEL,
                "后台提醒守护状态",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "开启可选后台常驻守护服务时，在通知栏底部显示静默守护状态与下次提醒时间"
                setShowBadge(false)
                setSound(null, null)
                enableVibration(false)
                enableLights(false)
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            }
            manager(c).createNotificationChannel(channel)
        }

        internal fun formatNextTime(nextAtMs: Long, nowMs: Long = System.currentTimeMillis()): String {
            val target = Calendar.getInstance().apply { timeInMillis = nextAtMs }
            val current = Calendar.getInstance().apply { timeInMillis = nowMs }
            val sameDay = target.get(Calendar.YEAR) == current.get(Calendar.YEAR) &&
                target.get(Calendar.DAY_OF_YEAR) == current.get(Calendar.DAY_OF_YEAR)
            return if (sameDay) {
                String.format(
                    Locale.US,
                    "今天 %02d:%02d",
                    target.get(Calendar.HOUR_OF_DAY),
                    target.get(Calendar.MINUTE)
                )
            } else {
                String.format(
                    Locale.US,
                    "%02d-%02d %02d:%02d",
                    target.get(Calendar.MONTH) + 1,
                    target.get(Calendar.DAY_OF_MONTH),
                    target.get(Calendar.HOUR_OF_DAY),
                    target.get(Calendar.MINUTE)
                )
            }
        }

        internal fun summaryText(scheduledCount: Int, nextAtMs: Long, nowMs: Long = System.currentTimeMillis()): String {
            return if (scheduledCount > 0 && nextAtMs > 0L) {
                "下次提醒 ${formatNextTime(nextAtMs, nowMs)} · 共 $scheduledCount 项待提醒"
            } else {
                "暂无待发提醒 · 系统闹钟持续守护"
            }
        }

        fun setEnabled(c: Context, enabled: Boolean): Boolean {
            val previous = isEnabled(c)
            prefs(c).edit().putBoolean(KEY_ENABLED, enabled).commit()
            return if (enabled) {
                if (running.get()) {
                    refreshIfRunning(c)
                    true
                } else {
                    start(c, fromBoot = false)
                }
            } else {
                if (previous || running.get()) stop(c)
                true
            }
        }

        fun syncEnabled(c: Context, enabled: Boolean, fromBackground: Boolean = false) {
            if (enabled == isEnabled(c) && enabled == running.get()) {
                if (enabled) refreshIfRunning(c)
                return
            }
            prefs(c).edit().putBoolean(KEY_ENABLED, enabled).commit()
            if (enabled) {
                if (running.get()) refreshIfRunning(c) else start(c, fromBoot = fromBackground)
            } else if (running.get()) {
                stop(c)
            }
        }

        fun sync(c: Context, fromBoot: Boolean = false) {
            if (isEnabled(c)) {
                if (running.get()) {
                    refreshIfRunning(c)
                } else {
                    start(c, fromBoot = fromBoot)
                }
            } else if (running.get()) {
                stop(c)
            }
        }

        fun start(c: Context, fromBoot: Boolean = false): Boolean {
            createChannel(c)
            val intent = Intent(c, ReminderGuardService::class.java)
            return try {
                c.startForegroundService(intent)
                running.set(true)
                setLastError(c, "")
                ReminderDiagnostics.record(
                    c,
                    "guard_start_requested",
                    detail = if (fromBoot) "boot" else "user"
                )
                true
            } catch (e: Exception) {
                running.set(false)
                val code = e.javaClass.simpleName
                setLastError(c, code)
                ReminderDiagnostics.record(
                    c,
                    "guard_start_blocked",
                    detail = if (fromBoot) "boot:$code" else code,
                    error = e
                )
                false
            }
        }

        fun stop(c: Context) {
            running.set(false)
            setLastError(c, "")
            try {
                c.stopService(Intent(c, ReminderGuardService::class.java))
            } catch (_: Exception) {
            }
            try {
                manager(c).cancel(NOTIFICATION_ID)
            } catch (_: Exception) {
            }
            ReminderDiagnostics.record(c, "guard_stopped")
        }

        fun refreshIfRunning(c: Context) {
            if (!running.get() || !isEnabled(c)) return
            try {
                createChannel(c)
                manager(c).notify(NOTIFICATION_ID, buildNotification(c))
            } catch (_: Exception) {
            }
        }

        private fun buildNotification(c: Context): Notification {
            val (count, nextAt) = Reminders.scheduleSummary(c)
            val open = PendingIntent.getActivity(
                c,
                31029,
                Intent(c, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                },
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val builder = Notification.Builder(c, CHANNEL)
                .setSmallIcon(R.drawable.ic_notify)
                .setContentTitle("星记后台守护中")
                .setContentText(summaryText(count, nextAt))
                .setCategory(Notification.CATEGORY_SERVICE)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setContentIntent(open)
                .addAction(Notification.Action.Builder(null, "打开星记", open).build())
            if (Build.VERSION.SDK_INT >= 31) {
                builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_DEFERRED)
            }
            return builder.build()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        createChannel(this)
        val notification = buildNotification(this)
        val started = try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            true
        } catch (e: Exception) {
            running.set(false)
            setLastError(this, e.javaClass.simpleName)
            ReminderDiagnostics.record(this, "guard_foreground_failed", error = e)
            stopSelf()
            false
        }
        if (!started) return START_NOT_STICKY
        if (!isEnabled(this)) {
            running.set(false)
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        running.set(true)
        setLastError(this, "")
        return START_STICKY
    }

    override fun onDestroy() {
        running.set(false)
        super.onDestroy()
    }
}
