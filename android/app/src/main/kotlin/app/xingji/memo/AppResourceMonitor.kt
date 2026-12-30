package app.xingji.memo

import android.app.ActivityManager
import android.app.NotificationManager
import android.app.job.JobScheduler
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.os.BatteryManager
import android.os.Build
import android.os.Debug
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import java.io.File

/**
 * Zero-permission, on-demand process, background service, memory, CPU and battery snapshot
 * collector. Always invoke off the main thread because Debug.getMemoryInfo inspects smaps.
 */
object AppResourceMonitor {
    fun capture(c: Context): Map<String, Any> {
        val nowMs = System.currentTimeMillis()
        val myPid = Process.myPid()

        // Memory for current process: Debug.getMemoryInfo is not throttled by ActivityManager.
        val memInfo = Debug.MemoryInfo()
        Debug.getMemoryInfo(memInfo)
        val totalPssKb = memInfo.totalPss.coerceAtLeast(0)
        val dalvikPssKb = memInfo.dalvikPss.coerceAtLeast(0)
        val nativePssKb = memInfo.nativePss.coerceAtLeast(0)
        val rawOtherPssKb = memInfo.otherPss.coerceAtLeast(0)
        val graphicsKb = memInfo.getMemoryStat("summary.graphics")?.toIntOrNull()?.coerceAtLeast(0) ?: 0
        // summary.graphics is already included inside otherPss; subtract to avoid double counting.
        val otherPssKb = (rawOtherPssKb - graphicsKb).coerceAtLeast(0)
        val (vmRssKb, threadCount) = readProcStatus()

        val am = c.getSystemService(ActivityManager::class.java)
        val processes = mutableListOf<Map<String, Any>>()
        val running = try { am?.runningAppProcesses ?: emptyList() } catch (_: Exception) { emptyList() }
        for (proc in running) {
            val isSelf = proc.pid == myPid
            processes.add(
                mapOf(
                    "pid" to proc.pid,
                    "name" to (proc.processName ?: c.packageName),
                    "importance" to importanceLabel(proc.importance),
                    "importanceCode" to proc.importance,
                    "isSelf" to isSelf,
                    "pssKb" to if (isSelf) totalPssKb else 0,
                    "threads" to if (isSelf) threadCount else 0,
                )
            )
        }
        if (processes.isEmpty()) {
            processes.add(
                mapOf(
                    "pid" to myPid,
                    "name" to c.packageName,
                    "importance" to "前台运行",
                    "importanceCode" to ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND,
                    "isSelf" to true,
                    "pssKb" to totalPssKb,
                    "threads" to threadCount,
                )
            )
        }

        val cpuMs = try { Process.getElapsedCpuTime().coerceAtLeast(0L) } catch (_: Exception) { 0L }
        val uptimeMs = try {
            (SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime()).coerceAtLeast(1L)
        } catch (_: Exception) {
            1L
        }

        val pm = c.getSystemService(PowerManager::class.java)
        val ignoringBattery = try { pm?.isIgnoringBatteryOptimizations(c.packageName) == true } catch (_: Exception) { false }
        val powerSaveMode = try { pm?.isPowerSaveMode == true } catch (_: Exception) { false }
        val (batteryLevel, batteryCharging) = readBattery(c)
        val (standbyBucketCode, standbyBucketLabel) = readStandbyBucket(c)

        val jobs = c.getSystemService(JobScheduler::class.java)
        val syncJobPending = try { jobs?.getPendingJob(SyncJobService.JOB_ID) != null } catch (_: Exception) { false }
        val syncJobRunning = SyncJobService.isRunning()
        val syncEnabled = c.getSharedPreferences("xingji_device", Context.MODE_PRIVATE).getBoolean("background", false)

        val (scheduledCount, nextAt) = Reminders.scheduleSummary(c)
        val nm = c.getSystemService(NotificationManager::class.java)
        val interruptionFilter = try { nm?.currentInterruptionFilter ?: NotificationManager.INTERRUPTION_FILTER_ALL } catch (_: Exception) { NotificationManager.INTERRUPTION_FILTER_ALL }
        val alarmVolume = try {
            c.getSystemService(AudioManager::class.java)?.getStreamVolume(AudioManager.STREAM_ALARM) ?: 0
        } catch (_: Exception) {
            0
        }

        val guardEnabled = ReminderGuardService.isEnabled(c)
        val guardRunning = ReminderGuardService.isRunning()
        val guardStartedAt = ReminderGuardService.startedAt(c)
        val alarmRunning = AlarmPlaybackService.isRunning()

        val components = listOf(
            mapOf(
                "id" to "guard_service",
                "name" to "后台常驻守护服务",
                "className" to "ReminderGuardService",
                "active" to guardRunning,
                "status" to when {
                    guardRunning -> "运行中（单实例）"
                    ReminderGuardService.stateName() == "starting" -> "正在启动…"
                    ReminderGuardService.isThrottled(c) -> "已熔断暂停"
                    guardEnabled -> "已开启但未运行"
                    else -> "已关闭"
                },
            ),
            mapOf(
                "id" to "alarm_service",
                "name" to "闹铃播放服务",
                "className" to "AlarmPlaybackService",
                "active" to alarmRunning,
                "status" to if (alarmRunning) "响铃中" else "空闲（仅到点拉起）",
            ),
            mapOf(
                "id" to "sync_job",
                "name" to "后台补同步任务",
                "className" to "SyncJobService",
                "active" to (syncJobRunning || syncJobPending),
                "status" to when {
                    syncJobRunning -> "正在同步"
                    syncJobPending -> "已排程（约 15 分钟系统调度）"
                    syncEnabled -> "等待系统排程"
                    else -> "已关闭"
                },
            ),
            mapOf(
                "id" to "alarm_schedules",
                "name" to "系统提醒排程",
                "className" to "AlarmManager",
                "active" to (scheduledCount > 0),
                "status" to if (scheduledCount > 0) "待发 $scheduledCount 项" else "暂无待发提醒",
            ),
        )

        return mapOf(
            "capturedAt" to nowMs,
            "pid" to myPid,
            "processCount" to processes.size,
            "processes" to processes,
            "components" to components,
            "guardEnabled" to guardEnabled,
            "guardRunning" to guardRunning,
            "guardState" to ReminderGuardService.stateName(),
            "guardStartedAt" to guardStartedAt,
            "guardDuplicatesPrevented" to ReminderGuardService.duplicatesPrevented(c),
            "guardThrottled" to ReminderGuardService.isThrottled(c),
            "guardLastError" to ReminderGuardService.lastError(c),
            "alarmRunning" to alarmRunning,
            "syncJobPending" to syncJobPending,
            "syncJobRunning" to syncJobRunning,
            "scheduledCount" to scheduledCount,
            "nextReminderAt" to nextAt,
            "totalPssKb" to totalPssKb,
            "dalvikPssKb" to dalvikPssKb,
            "nativePssKb" to nativePssKb,
            "graphicsKb" to graphicsKb,
            "otherPssKb" to otherPssKb,
            "vmRssKb" to vmRssKb,
            "threadCount" to threadCount,
            "cpuElapsedMs" to cpuMs,
            "processUptimeMs" to uptimeMs,
            "ignoringBatteryOptimizations" to ignoringBattery,
            "powerSaveMode" to powerSaveMode,
            "batteryLevel" to batteryLevel,
            "batteryCharging" to batteryCharging,
            "standbyBucketCode" to standbyBucketCode,
            "standbyBucket" to standbyBucketLabel,
            "interruptionFilter" to interruptionFilter,
            "alarmVolume" to alarmVolume,
        )
    }

    private fun readProcStatus(): Pair<Int, Int> {
        var vmRssKb = 0
        var threads = 0
        try {
            File("/proc/self/status").forEachLine { line ->
                when {
                    line.startsWith("VmRSS:") -> {
                        vmRssKb = line.substringAfter("VmRSS:").trim().substringBefore(' ').toIntOrNull() ?: 0
                    }
                    line.startsWith("Threads:") -> {
                        threads = line.substringAfter("Threads:").trim().toIntOrNull() ?: 0
                    }
                }
            }
        } catch (_: Exception) {
        }
        return vmRssKb to threads
    }

    private fun readBattery(c: Context): Pair<Int, Boolean> {
        var level = -1
        var charging = false
        try {
            val intent = c.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            if (intent != null) {
                val rawLevel = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
                if (rawLevel >= 0 && scale > 0) {
                    level = (rawLevel * 100) / scale
                }
                val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
                charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                    status == BatteryManager.BATTERY_STATUS_FULL
            }
            if (level < 0) {
                val bm = c.getSystemService(BatteryManager::class.java)
                val cap = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: Int.MIN_VALUE
                if (cap in 0..100) level = cap
            }
        } catch (_: Exception) {
        }
        return level to charging
    }

    private fun readStandbyBucket(c: Context): Pair<Int, String> {
        if (Build.VERSION.SDK_INT < 28) return 0 to "Android 8 系统不支持分组"
        return try {
            val usage = c.getSystemService(UsageStatsManager::class.java)
                ?: return 0 to "未知"
            val bucket = usage.appStandbyBucket
            if (bucket <= 0) return 0 to "未知"
            val label = when {
                bucket <= UsageStatsManager.STANDBY_BUCKET_ACTIVE -> "活跃（无限制）"
                bucket <= UsageStatsManager.STANDBY_BUCKET_WORKING_SET -> "工作集（轻度限制）"
                bucket <= UsageStatsManager.STANDBY_BUCKET_FREQUENT -> "常用（中度限制）"
                bucket <= UsageStatsManager.STANDBY_BUCKET_RARE -> "极少（较高限制）"
                Build.VERSION.SDK_INT >= 30 && bucket >= UsageStatsManager.STANDBY_BUCKET_RESTRICTED -> "受限（系统严格省电）"
                else -> "分组 $bucket"
            }
            bucket to label
        } catch (_: Exception) {
            0 to "未知"
        }
    }

    private fun importanceLabel(code: Int): String = when {
        code <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND -> "前台运行"
        code <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND_SERVICE -> "前台服务"
        code <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE -> "可见进程"
        code <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_SERVICE -> "后台服务"
        else -> "后台缓存"
    }
}
