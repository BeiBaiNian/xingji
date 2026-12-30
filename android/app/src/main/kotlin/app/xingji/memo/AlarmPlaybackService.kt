package app.xingji.memo

import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.database.ContentObserver
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.Settings
import org.json.JSONObject
import java.util.UUID

data class RingPresentation(val token: String, val title: String, val startedAt: Long, val lockScreen: Boolean)

/** Exists only while an alarm is sounding; audio and vibration follow Android USAGE_ALARM / DND rules. */
class AlarmPlaybackService : Service() {
    companion object {
        const val CHANNEL = "xingji_alarm_playback"
        private const val IN_APP_CHANNEL = "xingji_alarm_in_app"
        private const val NOTIFICATION = 31027
        @Volatile private var active: AlarmPlaybackService? = null
        private val listeners = mutableSetOf<() -> Unit>()

        fun current(): RingPresentation? = active?.let {
            if (it.stopping) null else it.presentation
        }

        fun isRunning(): Boolean = active?.let { !it.stopping && it.item != null } == true

        fun observe(listener: () -> Unit) { listeners.add(listener) }
        fun removeObserver(listener: () -> Unit) { listeners.remove(listener) }
        private fun changed() { listeners.toList().forEach { it() } }

        fun dismiss(token: String, snooze: Boolean = false): Boolean {
            val service = active ?: return false
            if (service.stopping || service.presentation?.token != token) return false
            if (snooze) service.item?.let { Reminders.snoozeAlarm(service, it) }
            service.finishRinging(if (snooze) "snoozed" else "dismissed")
            return true
        }

        fun createChannels(c: Context) {
            val manager = c.getSystemService(NotificationManager::class.java)
            // Keep channel silent and without setBypassDnd(true): MediaPlayer + Vibrator use USAGE_ALARM
            // so Android's native AudioService / ZenMode decides sound and vibration under mute & DND.
            val attributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "闹铃提醒", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "备忘录到期闹铃提醒，使用系统闹钟音轨并遵循系统静音与勿扰规则"
                    setSound(null, attributes)
                    enableVibration(false)
                    lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                }
            )
            manager.createNotificationChannel(
                NotificationChannel(IN_APP_CHANNEL, "应用内闹铃状态", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "在星记应用内弹出闹铃窗口时的前置状态通知"
                    setSound(null, attributes)
                    enableVibration(false)
                    lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                }
            )
        }

        fun channelAllowed(c: Context): Boolean {
            createChannels(c)
            val manager = c.getSystemService(NotificationManager::class.java)
            return manager.areNotificationsEnabled() &&
                manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
        }

        fun start(c: Context, item: JSONObject) {
            check(channelAllowed(c))
            c.startForegroundService(
                Intent(c, AlarmPlaybackService::class.java)
                    .setAction("ring")
                    .putExtra("item", item.toString())
            )
        }

        fun stop(c: Context, id: String? = null) {
            if (active != null && (id == null || active?.item?.optString("id") == id)) {
                active?.finishRinging("cancelled")
            }
        }

        fun retain(c: Context, ids: Set<String>, enabled: Boolean) {
            val id = active?.item?.optString("id") ?: return
            if (!enabled || id != "test" && id != ReminderDiagnostics.TIMED_TEST && id !in ids) stop(c)
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    private var player: MediaPlayer? = null
    private var focus: AudioFocusRequest? = null
    private var wake: PowerManager.WakeLock? = null
    private var item: JSONObject? = null
    private var presentation: RingPresentation? = null
    private var stopping = false
    private var foregrounded = false
    private var alarmStartedElapsed = 0L
    private var lastAlarmVolume = -1

    private val attributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ALARM)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
        .build()

    private fun readAlarmVolume(): Int =
        getSystemService(AudioManager::class.java).getStreamVolume(AudioManager.STREAM_ALARM)

    private val volumeObserver = object : ContentObserver(handler) {
        override fun onChange(selfChange: Boolean) {
            val next = readAlarmVolume()
            if (!stopping && alarmStartedElapsed != 0L &&
                SystemClock.elapsedRealtime() - alarmStartedElapsed > 750 &&
                lastAlarmVolume >= 0 && next != lastAlarmVolume
            ) {
                finishRinging("volume changed")
            }
            lastAlarmVolume = next
        }
    }

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SHUTDOWN) {
                finishRinging("shutdown")
                return
            }
            // Treat screen-off as an explicit power-button stop only when AlarmActivity is in foreground
            // or paused immediately (<1.5s) before ACTION_SCREEN_OFF without user leaving via Home/Recents.
            if (intent.action == Intent.ACTION_SCREEN_OFF &&
                AlarmActivity.isPowerButtonStopWindow() &&
                !getSystemService(PowerManager::class.java).isInteractive
            ) {
                finishRinging("power button screen off")
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        active = this
        lastAlarmVolume = readAlarmVolume()
        contentResolver.registerContentObserver(Settings.System.CONTENT_URI, true, volumeObserver)
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF).apply { addAction(Intent.ACTION_SHUTDOWN) }
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(screenReceiver, filter, RECEIVER_NOT_EXPORTED)
        else registerReceiver(screenReceiver, filter)
    }

    private fun action(name: String, token: String): PendingIntent = PendingIntent.getBroadcast(
        this,
        0,
        Intent(this, AlarmActionReceiver::class.java)
            .setAction(name)
            .setData(Uri.parse("xingji-ring://$name/$token"))
            .putExtra("token", token),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )

    private fun beginForeground(notification: Notification) {
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(NOTIFICATION, notification)
        }
        foregrounded = true
    }

    private fun buildMinimalNotification(): Notification {
        createChannels(this)
        return Notification.Builder(this, IN_APP_CHANNEL)
            .setSmallIcon(R.drawable.ic_notify)
            .setContentTitle("星记 · 闹铃")
            .setContentText("正在更新闹铃状态")
            .setCategory(Notification.CATEGORY_ALARM)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .build()
    }

    private fun stopSafelyAfterForegroundStart() {
        if (!foregrounded) {
            try {
                beginForeground(buildMinimalNotification())
            } catch (_: Exception) {
            }
        }
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
        }
        stopSelf()
    }

    private fun buildAlarmNotification(
        channelId: String,
        title: String,
        token: String,
        attachFullScreen: Boolean,
    ): Notification {
        val open = AlarmActivity.pending(this, token)
        val builder = Notification.Builder(this, channelId)
            .setSmallIcon(R.drawable.ic_notify)
            .setContentTitle(title)
            .setContentText("闹铃响铃中 · 点击打开关闭界面")
            .setCategory(Notification.CATEGORY_ALARM)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOngoing(true)
            .setContentIntent(open)
            .setDeleteIntent(action("stop", token))
            .addAction(Notification.Action.Builder(null, "关闭闹铃", action("stop", token)).build())
            .addAction(Notification.Action.Builder(null, "10 分钟后再响", action("snooze", token)).build())
        // Always attach fullScreenIntent when no in-app host is displaying the dialog: on lockscreen
        // this wakes and shows AlarmActivity; on screen-on (and Android 14+ without FSI grant)
        // Android automatically renders it as a high-priority heads-up banner.
        if (attachFullScreen) builder.setFullScreenIntent(open, true)
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = try {
        handleStart(intent)
    } catch (e: Exception) {
        ReminderDiagnostics.record(this, "service_failed", item?.optString("id").orEmpty(), error = e)
        if (!foregrounded || stopping) {
            stopSafelyAfterForegroundStart()
        } else {
            finishWithNotification("service failed")
        }
        START_NOT_STICKY
    }

    private fun handleStart(intent: Intent?): Int {
        if (intent?.action == "stop" || intent?.action == "snooze") {
            if (!dismiss(intent.getStringExtra("token") ?: "", intent.action == "snooze") &&
                (item == null || stopping)
            ) {
                stopSafelyAfterForegroundStart()
            }
            return START_NOT_STICKY
        }
        val value = try {
            JSONObject(intent?.getStringExtra("item") ?: "")
        } catch (_: Exception) {
            if (item == null || stopping) stopSafelyAfterForegroundStart()
            return START_NOT_STICKY
        }
        if (!Reminders.isCurrent(this, value)) {
            ReminderDiagnostics.record(this, "stale_service_ignored", value.optString("id"))
            if (item == null || stopping) stopSafelyAfterForegroundStart()
            return START_NOT_STICKY
        }
        if (!stopping) {
            item?.let { previous ->
                if (previous.optString("id") != value.optString("id")) {
                    Reminders.show(
                        this,
                        JSONObject(previous.toString()).put("alarm", false).put("silent", true)
                    )
                }
            }
        }
        releaseAudio()
        stopping = false
        item = value
        alarmStartedElapsed = SystemClock.elapsedRealtime()
        val power = getSystemService(PowerManager::class.java)
        val lockScreen = getSystemService(KeyguardManager::class.java).isKeyguardLocked || !power.isInteractive
        val existingAlarmUi = AlarmActivity.foregroundActivity
        val host = if (lockScreen) null else existingAlarmUi ?: MainActivity.foregroundActivity
        val title = value.optString("title", "星记 · 闹铃提醒")
        val view = RingPresentation(UUID.randomUUID().toString(), title, System.currentTimeMillis(), lockScreen)
        presentation = view
        lastAlarmVolume = readAlarmVolume()
        createChannels(this)

        val channel = if (host == null) CHANNEL else IN_APP_CHANNEL
        val notification = buildAlarmNotification(
            channelId = channel,
            title = title,
            token = view.token,
            attachFullScreen = host == null,
        )
        val manager = getSystemService(NotificationManager::class.java)
        try {
            beginForeground(notification)
            ReminderDiagnostics.record(
                this,
                "service_foreground",
                value.optString("id"),
                value.optLong("at"),
                detail = "dnd=${manager.currentInterruptionFilter};locked=$lockScreen"
            )
        } catch (e: Exception) {
            ReminderDiagnostics.record(this, "foreground_failed", value.optString("id"), error = e)
            finishWithNotification("foreground failed")
            return START_NOT_STICKY
        }

        // Record delivery as soon as the foreground alarm surface is active, decoupled from
        // MediaPlayer preparation so muted / in-call / vibration-only alarms never re-fire.
        val id = value.optString("id")
        if (id.isNotEmpty()) Reminders.markDelivered(this, id)

        // When AlarmActivity is already in foreground, changed() updates it in-place via observer.
        // Only launch a new Activity when MainActivity is the foreground host.
        if (host != null && host !is AlarmActivity) {
            try {
                AlarmActivity.open(host, view.token)
            } catch (e: Exception) {
                ReminderDiagnostics.record(this, "window_failed", id, error = e)
                try {
                    beginForeground(
                        buildAlarmNotification(
                            channelId = CHANNEL,
                            title = title,
                            token = view.token,
                            attachFullScreen = true,
                        )
                    )
                } catch (_: Exception) {
                }
            }
        }
        changed()
        handler.postDelayed({ finishWithNotification("timeout") }, 60000)

        try {
            wake = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "xingji:alarm").apply { acquire(65000) }
        } catch (e: Exception) {
            ReminderDiagnostics.record(this, "wakelock_failed", id, error = e)
        }

        startVibration(id)
        startAlarmAudio(value, view, manager.currentInterruptionFilter)
        return START_NOT_STICKY
    }

    private fun candidateAlarmUris(): List<Uri> = listOfNotNull(
        RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM),
        RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
        RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION),
    ).distinct()

    private fun startVibration(id: String) {
        try {
            val vibrator = getSystemService(Vibrator::class.java)
            if (vibrator == null || !vibrator.hasVibrator()) return
            val effect = VibrationEffect.createWaveform(longArrayOf(0, 500, 500), 0)
            if (Build.VERSION.SDK_INT >= 33) {
                vibrator.vibrate(
                    effect,
                    VibrationAttributes.Builder().setUsage(VibrationAttributes.USAGE_ALARM).build()
                )
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(effect, attributes)
            }
        } catch (e: Exception) {
            ReminderDiagnostics.record(this, "vibration_failed", id, error = e)
        }
    }

    private fun startAlarmAudio(value: JSONObject, view: RingPresentation, interruptionFilter: Int) {
        val id = value.optString("id")
        try {
            val audio = getSystemService(AudioManager::class.java)
            val inCall = audio.mode == AudioManager.MODE_IN_CALL ||
                audio.mode == AudioManager.MODE_IN_COMMUNICATION
            if (inCall) {
                ReminderDiagnostics.record(this, "audio_skipped", id, value.optLong("at"), detail = "in_call")
                return
            }
            val volume = audio.getStreamVolume(AudioManager.STREAM_ALARM)
            if (volume <= 0) {
                ReminderDiagnostics.record(this, "audio_skipped", id, value.optLong("at"), detail = "alarm_volume_zero")
                return
            }
            val candidates = candidateAlarmUris()
            if (candidates.isEmpty()) {
                ReminderDiagnostics.record(this, "playback_failed", id, detail = "no_ringtone_uri")
                return
            }
            focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
                .setAudioAttributes(attributes)
                .setOnAudioFocusChangeListener({ change ->
                    if (presentation?.token == view.token && !stopping &&
                        (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT)
                    ) {
                        stopPlayerOnly()
                        ReminderDiagnostics.record(this, "audio_focus", id, detail = "lost:$change")
                    }
                }, handler)
                .build()
            val focusResult = audio.requestAudioFocus(focus!!)
            val granted = focusResult == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            ReminderDiagnostics.record(this, "audio_focus", id, detail = if (granted) "granted" else "denied")
            if (!granted) return

            var lastError: Exception? = null
            for (uri in candidates) {
                val mp = MediaPlayer()
                try {
                    mp.setAudioAttributes(attributes)
                    mp.setDataSource(this@AlarmPlaybackService, uri)
                    mp.isLooping = true
                    mp.setOnPreparedListener { prepared ->
                        if (presentation?.token == view.token && !stopping && player === prepared) {
                            try {
                                prepared.start()
                                lastAlarmVolume = readAlarmVolume()
                                ReminderDiagnostics.record(
                                    this@AlarmPlaybackService,
                                    "playback_started",
                                    id,
                                    value.optLong("at"),
                                    detail = "dnd=$interruptionFilter"
                                )
                            } catch (e: Exception) {
                                ReminderDiagnostics.record(this@AlarmPlaybackService, "playback_failed", id, error = e)
                                stopPlayerOnly()
                            }
                        }
                    }
                    mp.setOnErrorListener { _, what, extra ->
                        if (presentation?.token == view.token && !stopping) {
                            ReminderDiagnostics.record(this@AlarmPlaybackService, "playback_failed", id, detail = "$what/$extra")
                            stopPlayerOnly()
                        }
                        true
                    }
                    player = mp
                    mp.prepareAsync()
                    return
                } catch (e: Exception) {
                    lastError = e
                    if (player === mp) player = null
                    try {
                        mp.release()
                    } catch (_: Exception) {
                    }
                }
            }
            if (lastError != null) {
                ReminderDiagnostics.record(this, "playback_failed", id, error = lastError)
                stopPlayerOnly()
            }
        } catch (e: Exception) {
            ReminderDiagnostics.record(this, "playback_failed", id, error = e)
            stopPlayerOnly()
        }
    }

    private fun stopPlayerOnly() {
        try {
            player?.release()
        } catch (_: Exception) {
        }
        player = null
        focus?.let {
            try {
                getSystemService(AudioManager::class.java).abandonAudioFocusRequest(it)
            } catch (_: Exception) {
            }
        }
        focus = null
    }

    private fun finishWithNotification(reason: String) {
        if (stopping) return
        item?.let {
            val fallback = JSONObject(it.toString()).put("alarm", false)
            if (reason == "timeout") {
                fallback.put("silent", true)
                fallback.put("body", "闹铃已超时，打开星记查看详情。")
            }
            Reminders.show(this, fallback)
        }
        finishRinging(reason)
    }

    private fun finishRinging(reason: String) {
        if (stopping) return
        stopping = true
        val id = item?.optString("id").orEmpty()
        item = null
        presentation = null
        ReminderDiagnostics.record(this, "stopped", id, detail = reason)
        releaseAudio()
        changed()
        stopSelf()
    }

    private fun releaseAudio() {
        handler.removeCallbacksAndMessages(null)
        stopPlayerOnly()
        try {
            getSystemService(Vibrator::class.java)?.cancel()
        } catch (_: Exception) {
        }
        if (wake?.isHeld == true) {
            try {
                wake?.release()
            } catch (_: Exception) {
            }
        }
        wake = null
    }

    override fun onDestroy() {
        if (!stopping && item != null) {
            ReminderDiagnostics.record(this, "stopped", item!!.optString("id"), detail = "service destroyed")
        }
        stopping = true
        foregrounded = false
        item = null
        presentation = null
        releaseAudio()
        try {
            contentResolver.unregisterContentObserver(volumeObserver)
        } catch (_: Exception) {
        }
        try {
            unregisterReceiver(screenReceiver)
        } catch (_: Exception) {
        }
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
        }
        if (active === this) active = null
        changed()
        super.onDestroy()
    }
}

class AlarmActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val token = intent.getStringExtra("token") ?: return
        if (action == "stop" || action == "snooze") {
            AlarmPlaybackService.dismiss(token, snooze = action == "snooze")
        }
    }
}
