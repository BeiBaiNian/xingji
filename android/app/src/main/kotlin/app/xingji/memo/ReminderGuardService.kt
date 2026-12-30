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
import android.os.Process
import android.os.SystemClock
import org.json.JSONArray
import java.util.Calendar
import java.util.Locale
import java.util.concurrent.CopyOnWriteArraySet

/**
 * Optional, opt-in pure-Kotlin foreground guard service (zero FlutterEngine / zero
 * vault key access). Uses a single-process state machine (with STARTING timeout) to
 * prevent duplicate starts, notification summary deduplication, and a persisted restart
 * circuit breaker to stop OEM kill/restart notification loops.
 *
 * Lock discipline: [lock] guards ONLY fast in-memory state transitions. Never acquire
 * [Reminders]'s monitor or invoke Binder IPC while holding [lock].
 */
class ReminderGuardService : Service() {
    enum class GuardState(val wire: String) {
        STOPPED("stopped"),
        STARTING("starting"),
        RUNNING("running"),
    }

    companion object {
        const val CHANNEL = "xingji_background_guard"
        private const val NOTIFICATION_ID = 31029
        private const val PREF_FILE = "xingji_device"
        private const val KEY_ENABLED = "guard_enabled"
        private const val KEY_LAST_ERROR = "guard_last_error"
        private const val KEY_DUPLICATES_PREVENTED = "guard_duplicates_prevented"
        private const val KEY_STARTED_AT = "guard_started_at"
        private const val KEY_THROTTLED = "guard_throttled"
        private const val KEY_RESTART_TIMESTAMPS = "guard_restart_timestamps"
        internal const val RESTART_WINDOW_MS = 2 * 60 * 1000L
        internal const val MAX_SYSTEM_RESTARTS_IN_WINDOW = 3
        internal const val STARTING_TIMEOUT_MS = 8_000L

        private val lock = Any()
        private val observers = CopyOnWriteArraySet<() -> Unit>()
        @Volatile private var state: GuardState = GuardState.STOPPED
        @Volatile private var startingSinceElapsed: Long = 0L
        @Volatile private var activeInstance: ReminderGuardService? = null
        @Volatile private var lastRenderedSummary: String? = null

        private fun prefs(c: Context) = c.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        private fun manager(c: Context) = c.getSystemService(NotificationManager::class.java)

        fun observe(listener: () -> Unit) { observers.add(listener) }
        fun removeObserver(listener: () -> Unit) { observers.remove(listener) }
        private fun notifyStateChanged() { observers.forEach { it() } }

        private fun expireStaleStartingLocked(nowElapsed: Long = SystemClock.elapsedRealtime()) {
            if (state == GuardState.STARTING &&
                (startingSinceElapsed <= 0L || nowElapsed - startingSinceElapsed >= STARTING_TIMEOUT_MS)
            ) {
                state = GuardState.STOPPED
                startingSinceElapsed = 0L
            }
        }

        fun isEnabled(c: Context): Boolean = prefs(c).getBoolean(KEY_ENABLED, false)
        fun isRunning(): Boolean = state == GuardState.RUNNING && activeInstance != null
        fun stateName(): String = synchronized(lock) {
            expireStaleStartingLocked()
            if (state == GuardState.RUNNING && activeInstance == null) GuardState.STOPPED.wire else state.wire
        }
        fun lastError(c: Context): String = prefs(c).getString(KEY_LAST_ERROR, "") ?: ""
        fun duplicatesPrevented(c: Context): Int = prefs(c).getInt(KEY_DUPLICATES_PREVENTED, 0)
        fun startedAt(c: Context): Long = if (isRunning()) prefs(c).getLong(KEY_STARTED_AT, 0L) else 0L
        fun isThrottled(c: Context): Boolean = prefs(c).getBoolean(KEY_THROTTLED, false)

        private fun setLastError(c: Context, error: String) {
            prefs(c).edit().putString(KEY_LAST_ERROR, error).apply()
        }

        private fun incrementDuplicatesPrevented(c: Context): Int {
            val next = duplicatesPrevented(c) + 1
            prefs(c).edit().putInt(KEY_DUPLICATES_PREVENTED, next).apply()
            return next
        }

        internal fun clearRestartBreaker(c: Context) {
            prefs(c).edit()
                .putBoolean(KEY_THROTTLED, false)
                .putString(KEY_RESTART_TIMESTAMPS, "[]")
                .apply()
        }

        /**
         * Records a system null-intent restart (START_STICKY recovery after process death)
         * and returns true if the restart count in the rolling 2-minute window reaches the cap.
         */
        internal fun recordSystemRestartAndCheckTripped(c: Context, nowMs: Long = System.currentTimeMillis()): Boolean {
            val raw = prefs(c).getString(KEY_RESTART_TIMESTAMPS, "[]") ?: "[]"
            val prev = try { JSONArray(raw) } catch (_: Exception) { JSONArray() }
            val recent = JSONArray()
            for (i in 0 until prev.length()) {
                val ts = prev.optLong(i, 0L)
                if (ts > 0L && nowMs - ts in 0..RESTART_WINDOW_MS) recent.put(ts)
            }
            recent.put(nowMs)
            val tripped = recent.length() >= MAX_SYSTEM_RESTARTS_IN_WINDOW
            prefs(c).edit()
                .putString(KEY_RESTART_TIMESTAMPS, recent.toString())
                .putBoolean(KEY_THROTTLED, tripped)
                .commit()
            return tripped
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

        private fun claimStartLocked(): Boolean {
            expireStaleStartingLocked()
            if ((state == GuardState.RUNNING && activeInstance != null) || state == GuardState.STARTING) {
                return false
            }
            state = GuardState.STARTING
            startingSinceElapsed = SystemClock.elapsedRealtime()
            return true
        }

        fun setEnabled(c: Context, enabled: Boolean): Boolean {
            val previous = isEnabled(c)
            prefs(c).edit().putBoolean(KEY_ENABLED, enabled).commit()
            clearRestartBreaker(c)
            if (enabled) {
                val shouldStart = synchronized(lock) { claimStartLocked() }
                if (!shouldStart) {
                    val count = incrementDuplicatesPrevented(c)
                    ReminderDiagnostics.record(c, "guard_start_reused", detail = "count=$count")
                    refreshIfRunning(c)
                    return true
                }
                return startInternal(c, source = "user")
            } else {
                val shouldStop = synchronized(lock) {
                    previous || state != GuardState.STOPPED || activeInstance != null
                }
                if (shouldStop) stop(c)
                return true
            }
        }

        fun syncEnabled(c: Context, enabled: Boolean, allowStart: Boolean) {
            prefs(c).edit().putBoolean(KEY_ENABLED, enabled).commit()
            if (!enabled) {
                val shouldStop = synchronized(lock) { state != GuardState.STOPPED || activeInstance != null }
                if (shouldStop) stop(c)
                return
            }
            val alreadyActive = synchronized(lock) {
                expireStaleStartingLocked()
                (state == GuardState.RUNNING && activeInstance != null) || state == GuardState.STARTING
            }
            if (alreadyActive) {
                val count = incrementDuplicatesPrevented(c)
                ReminderDiagnostics.record(c, "guard_start_reused", detail = "sync;count=$count")
                refreshIfRunning(c)
                return
            }
            if (!allowStart) {
                // Never call startForegroundService from a non-exempt background context (e.g. JobService).
                ReminderDiagnostics.record(c, "guard_bg_start_skipped", detail = "not_exempt")
                return
            }
            if (isThrottled(c)) {
                ReminderDiagnostics.record(c, "guard_start_skipped_throttled")
                return
            }
            if (synchronized(lock) { claimStartLocked() }) {
                startInternal(c, source = "sync")
            }
        }

        fun sync(c: Context, allowStart: Boolean) {
            if (!isEnabled(c)) {
                val shouldStop = synchronized(lock) { state != GuardState.STOPPED || activeInstance != null }
                if (shouldStop) stop(c)
                return
            }
            val alreadyActive = synchronized(lock) {
                expireStaleStartingLocked()
                (state == GuardState.RUNNING && activeInstance != null) || state == GuardState.STARTING
            }
            if (alreadyActive) {
                refreshIfRunning(c)
                return
            }
            if (!allowStart || isThrottled(c)) return
            if (synchronized(lock) { claimStartLocked() }) {
                startInternal(c, source = "boot")
            }
        }

        private fun startInternal(c: Context, source: String): Boolean {
            createChannel(c)
            val intent = Intent(c, ReminderGuardService::class.java).putExtra("source", source)
            return try {
                c.startForegroundService(intent)
                setLastError(c, "")
                ReminderDiagnostics.record(c, "guard_start_requested", detail = source)
                true
            } catch (e: Exception) {
                synchronized(lock) {
                    if (state == GuardState.STARTING) {
                        state = GuardState.STOPPED
                        startingSinceElapsed = 0L
                    }
                }
                val code = e.javaClass.simpleName
                setLastError(c, code)
                ReminderDiagnostics.record(c, "guard_start_blocked", detail = "$source:$code", error = e)
                notifyStateChanged()
                false
            }
        }

        fun stop(c: Context) {
            synchronized(lock) {
                state = GuardState.STOPPED
                startingSinceElapsed = 0L
                lastRenderedSummary = null
            }
            prefs(c).edit()
                .putString(KEY_LAST_ERROR, "")
                .putLong(KEY_STARTED_AT, 0L)
                .apply()
            try {
                c.stopService(Intent(c, ReminderGuardService::class.java))
            } catch (_: Exception) {
            }
            try {
                manager(c).cancel(NOTIFICATION_ID)
            } catch (_: Exception) {
            }
            ReminderDiagnostics.record(c, "guard_stopped")
            notifyStateChanged()
        }

        fun refreshIfRunning(c: Context, force: Boolean = false) {
            if (!isRunning() || !isEnabled(c)) return
            try {
                // Compute schedule summary OUTSIDE lock so Reminders monitor is never nested inside lock.
                val (count, nextAt) = Reminders.scheduleSummary(c)
                val summary = summaryText(count, nextAt)
                val shouldPost = synchronized(lock) {
                    if (state != GuardState.RUNNING || activeInstance == null) {
                        false
                    } else if (!force && summary == lastRenderedSummary) {
                        false
                    } else {
                        lastRenderedSummary = summary
                        true
                    }
                }
                if (!shouldPost) return
                createChannel(c)
                manager(c).notify(NOTIFICATION_ID, buildNotification(c, summary))
            } catch (_: Exception) {
            }
        }

        private fun buildNotification(c: Context, summary: String): Notification {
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
                .setContentText(summary)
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
        activeInstance = this
        createChannel(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        createChannel(this)
        val (count, nextAt) = Reminders.scheduleSummary(this)
        val summary = summaryText(count, nextAt)
        val notification = buildNotification(this, summary)
        val started = try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            true
        } catch (e: Exception) {
            synchronized(lock) {
                state = GuardState.STOPPED
                startingSinceElapsed = 0L
                lastRenderedSummary = null
            }
            setLastError(this, e.javaClass.simpleName)
            ReminderDiagnostics.record(this, "guard_foreground_failed", error = e)
            stopSelf()
            notifyStateChanged()
            false
        }
        if (!started) return START_NOT_STICKY

        // System START_STICKY recovery after OEM process kill delivers a null intent.
        // Trip the persisted circuit breaker if killed & restarted repeatedly within 2 minutes.
        if (intent == null) {
            val tripped = recordSystemRestartAndCheckTripped(this)
            if (tripped) {
                synchronized(lock) {
                    state = GuardState.STOPPED
                    startingSinceElapsed = 0L
                    lastRenderedSummary = null
                }
                setLastError(this, "restart_throttled")
                ReminderDiagnostics.record(this, "guard_restart_throttled", detail = "pid=${Process.myPid()}")
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                notifyStateChanged()
                return START_NOT_STICKY
            }
            ReminderDiagnostics.record(this, "guard_system_restarted", detail = "pid=${Process.myPid()}")
        } else {
            clearRestartBreaker(this)
        }

        val enabledNow = isEnabled(this)
        val shouldRecordStart = synchronized(lock) {
            if (!enabledNow) {
                state = GuardState.STOPPED
                startingSinceElapsed = 0L
                lastRenderedSummary = null
                null
            } else {
                val alreadyRunning = state == GuardState.RUNNING && activeInstance === this
                state = GuardState.RUNNING
                startingSinceElapsed = 0L
                activeInstance = this
                lastRenderedSummary = summary
                !alreadyRunning
            }
        }
        if (shouldRecordStart == null) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            notifyStateChanged()
            return START_NOT_STICKY
        }
        if (shouldRecordStart || prefs(this).getLong(KEY_STARTED_AT, 0L) <= 0L) {
            prefs(this).edit()
                .putLong(KEY_STARTED_AT, System.currentTimeMillis())
                .putString(KEY_LAST_ERROR, "")
                .apply()
        } else {
            setLastError(this, "")
        }
        notifyStateChanged()
        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Keep the opt-in guard alive when the user swipes MainActivity from Recents;
        // do not call stopSelf() here. Record diagnostics for visibility.
        ReminderDiagnostics.record(this, "guard_task_removed", detail = "pid=${Process.myPid()}")
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        synchronized(lock) {
            if (activeInstance === this) {
                activeInstance = null
                state = GuardState.STOPPED
                startingSinceElapsed = 0L
                lastRenderedSummary = null
            }
        }
        notifyStateChanged()
        super.onDestroy()
    }
}
