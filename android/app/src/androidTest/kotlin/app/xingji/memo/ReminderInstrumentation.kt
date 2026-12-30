package app.xingji.memo

import android.app.Activity
import android.app.AlarmManager
import android.app.Instrumentation
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import org.json.JSONArray
import org.json.JSONObject

/** No test components are compiled into the release APK. Emulator fixtures only. */
class ReminderInstrumentation : Instrumentation() {
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        check(
            arguments?.getString("isolated") == "true" &&
                (Build.HARDWARE == "ranchu" || Build.HARDWARE == "goldfish")
        ) { "Isolated emulator required" }
        start()
    }

    private fun onMain(work: () -> Unit) {
        var failure: Throwable? = null
        runOnMainSync { try { work() } catch (e: Throwable) { failure = e } }
        failure?.let { throw it }
    }

    private fun waitUntil(label: String, condition: () -> Boolean) {
        val end = System.currentTimeMillis() + 45000
        while (System.currentTimeMillis() < end) {
            var done = false
            onMain { done = condition() }
            if (done) return
            Thread.sleep(100)
        }
        error("Timed out: $label")
    }

    override fun onStart() {
        val result = Bundle()
        val completed = mutableListOf<String>()
        var resultCode = Activity.RESULT_OK
        val c = targetContext
        val p = c.getSharedPreferences("xingji_schedules", Context.MODE_PRIVATE)
        fun data(name: String) = JSONObject(p.getString(name, "{}") ?: "{}")
        fun row(id: String, at: Long) = mapOf<String, Any?>(
            "id" to id,
            "at" to at,
            "alarm" to true,
            "title" to "PRIVATE_FIXTURE_TITLE",
            "body" to "PRIVATE_FIXTURE_BODY",
        )
        fun reset() {
            onMain {
                Reminders.cancelTest(c)
                AlarmPlaybackService.stop(c)
                ReminderGuardService.setEnabled(c, false)
                ReminderGuardService.clearRestartBreaker(c)
                Reminders.replace(c, emptyList(), emptyList(), emptyList(), false)
            }
            waitUntil("service stopped") { AlarmPlaybackService.current() == null }
            p.edit().clear().commit()
        }
        fun test(name: String, work: () -> Unit) { work(); completed.add(name) }

        try {
            reset()
            onMain {
                c.getSystemService(NotificationManager::class.java).createNotificationChannel(
                    NotificationChannel("xingji_reminders", "fixture ordinary", NotificationManager.IMPORTANCE_NONE)
                )
            }
            test("alarm_clock_registration_and_near_due_sync") {
                val at = System.currentTimeMillis() + 1500
                onMain {
                    Reminders.replace(c, listOf(row("fixture-near", at)), emptyList(), listOf("fixture-near"), true)
                    check(data("registrations").getJSONObject("fixture-near").getString("mode") == "alarm_clock")
                    Reminders.replace(c, emptyList(), emptyList(), listOf("fixture-near"), true)
                    check(data("items").has("fixture-near"))
                    check(c.getSystemService(AlarmManager::class.java).nextAlarmClock?.triggerTime == at)
                }
                reset()
            }
            test("cancelled_rows_are_removed") {
                val at = System.currentTimeMillis() + 300000
                onMain {
                    Reminders.replace(c, listOf(row("fixture-remove", at)), emptyList(), listOf("fixture-remove"), true)
                    Reminders.replace(c, emptyList(), listOf("fixture-remove"), emptyList(), true)
                    check(!data("items").has("fixture-remove"))
                    check(!data("registrations").has("fixture-remove"))
                }
            }
            test("service_request_is_not_delivery_and_stale_trigger_is_ignored") {
                val at = System.currentTimeMillis() - 10
                onMain {
                    Reminders.replace(c, listOf(row("fixture-ring", at)), emptyList(), listOf("fixture-ring"), true)
                    Reminders.fire(c, "fixture-ring", at - 1000)
                    check(!data("requests").has("fixture-ring"))
                    Reminders.fire(c, "fixture-ring", at)
                    check(!data("delivered").has("fixture-ring"))
                }
                waitUntil("real foreground delivery acknowledgement") { data("delivered").has("fixture-ring") }
                onMain {
                    Reminders.replace(c, emptyList(), emptyList(), listOf("fixture-ring"), true)
                    check(AlarmPlaybackService.current() != null)
                }
                reset()
            }
            test("too_early_reschedules_up_to_cap_instead_of_dropping") {
                val at = System.currentTimeMillis() + 30000
                onMain {
                    Reminders.replace(c, listOf(row("fixture-early", at)), emptyList(), listOf("fixture-early"), true)
                    repeat(3) { Reminders.fire(c, "fixture-early", at) }
                    check(!data("delivered").has("fixture-early"))
                    check(data("earlyRetries").getJSONObject("fixture-early").getInt("count") == 3)
                }
                reset()
            }
            test("timed_test_survives_sync_and_reaches_real_receiver") {
                onMain {
                    // A disabled ordinary channel must not disable the independent alarm channel.
                    check(Reminders.state(c)["allowed"] == false)
                    check(Reminders.state(c)["notificationsAllowed"] == true)
                    Reminders.scheduleTest(c)
                    Reminders.replace(c, emptyList(), emptyList(), emptyList(), true)
                    check(data("items").has(ReminderDiagnostics.TIMED_TEST))
                    check(!data("delivered").has(ReminderDiagnostics.TIMED_TEST))
                }
                waitUntil("30 second receiver and foreground alarm") {
                    val receipt = ReminderDiagnostics.test(c)
                    receipt.containsKey("startedAt") || receipt.containsKey("foregroundAt")
                }
                val receipt = ReminderDiagnostics.test(c)
                check(receipt.containsKey("receivedAt"))
                val at = receipt["at"] as Long
                val actual = (receipt["startedAt"] ?: receipt["foregroundAt"]) as Long
                check(actual - at in 0..5000)
                result.putLong("plannedAt", at)
                result.putLong("receivedAt", receipt["receivedAt"] as Long)
                result.putLong("startedAt", actual)
            }
            var oldToken = ""
            test("native_ten_minute_snooze_exposed_in_state") {
                onMain {
                    oldToken = AlarmPlaybackService.current()!!.token
                    check(AlarmPlaybackService.dismiss(oldToken, true))
                    val at = data("snoozes").getJSONObject(ReminderDiagnostics.TIMED_TEST).getLong("at")
                    check(at - System.currentTimeMillis() in 590000..600000)
                    Reminders.replace(c, emptyList(), emptyList(), emptyList(), true)
                    check(data("items").getJSONObject(ReminderDiagnostics.TIMED_TEST).getLong("at") == at)
                    val snoozed = Reminders.state(c)["snoozed"] as List<*>
                    check(ReminderDiagnostics.TIMED_TEST in snoozed)
                }
                waitUntil("snooze stopped service") { AlarmPlaybackService.current() == null }
            }
            test("old_tokens_cannot_stop_new_ring_and_screen_on_rings_too") {
                uiAutomation.executeShellCommand("input keyevent 224").close()
                waitUntil("screen on") { c.getSystemService(PowerManager::class.java).isInteractive }
                onMain { Reminders.show(c, JSONObject().put("id", "test").put("alarm", true)) }
                waitUntil("preview ring while screen on") { AlarmPlaybackService.current() != null }
                onMain {
                    check(!AlarmPlaybackService.dismiss(oldToken))
                    check(AlarmPlaybackService.current() != null)
                    AlarmPlaybackService.dismiss(AlarmPlaybackService.current()!!.token)
                }
                reset()
            }
            test("guard_restart_circuit_breaker_and_resource_monitor") {
                val now = System.currentTimeMillis()
                onMain {
                    ReminderGuardService.clearRestartBreaker(c)
                    check(!ReminderGuardService.recordSystemRestartAndCheckTripped(c, now))
                    check(!ReminderGuardService.recordSystemRestartAndCheckTripped(c, now + 10_000L))
                    check(ReminderGuardService.recordSystemRestartAndCheckTripped(c, now + 20_000L))
                    check(ReminderGuardService.isThrottled(c))
                    ReminderGuardService.clearRestartBreaker(c)
                    check(!ReminderGuardService.isThrottled(c))
                }
                val snap = AppResourceMonitor.capture(c)
                check((snap["pid"] as Int) > 0)
                check((snap["processCount"] as Int) >= 1)
                check((snap["totalPssKb"] as Int) > 0)
                check((snap["cpuElapsedMs"] as Long) >= 0L)
                check((snap["components"] as List<*>).size == 4)
            }
            test("restore_overdue_backlog_summarizes_into_one_notification_and_records_receipt") {
                val now = System.currentTimeMillis()
                val fresh = listOf(
                    JSONObject().put("id", "f1").put("at", now - 60000),
                    JSONObject().put("id", "f2").put("at", now - 30000),
                )
                val freshPlan = Reminders.planRestoreOverdue(fresh, now)
                check(freshPlan.singles.size == 2 && freshPlan.summaryIds.isEmpty())
                val stale = listOf(JSONObject().put("id", "s1").put("at", now - 6 * 60 * 1000))
                val stalePlan = Reminders.planRestoreOverdue(stale, now)
                check(stalePlan.singles.isEmpty() && stalePlan.summaryIds == listOf("s1"))
                val many = listOf(
                    JSONObject().put("id", "m1").put("at", now - 10000),
                    JSONObject().put("id", "m2").put("at", now - 20000),
                    JSONObject().put("id", "m3").put("at", now - 30000),
                )
                val manyPlan = Reminders.planRestoreOverdue(many, now)
                check(manyPlan.singles.isEmpty() && manyPlan.summaryIds == listOf("m3", "m2", "m1"))
                check(OemBackgroundSettings.vendorKey("Redmi") == "xiaomi")
                check(OemBackgroundSettings.vendorKey("Google") == "generic")
                onMain {
                    Reminders.restore(c, Intent.ACTION_BOOT_COMPLETED)
                    val state = Reminders.state(c)
                    check((state["lastRestoreAt"] as Long) > 0L)
                    check(state["lastRestoreAction"] == "BOOT_COMPLETED")
                    check(state["guardEnabled"] == false)
                    check(state["guardRunning"] == false)
                }
                check(ReminderGuardService.summaryText(0, 0L, now).contains("暂无待发提醒"))
                check(ReminderGuardService.summaryText(3, now + 60_000L, now).contains("共 3 项待提醒"))
                check(ReminderGuardService.summaryText(2, now + 2 * 86_400_000L, now).contains("共 2 项待提醒"))
            }
            test("diagnostics_export_only_latest_ten_events_and_keep_private_summary") {
                repeat(205) { ReminderDiagnostics.record(c, "fixture_event", "non-business-fixture", detail = "$it") }
                val report = JSONObject(ReminderDiagnostics.export(c))
                val events = report.getJSONArray("events")
                check(events.length() == 10 && report.getInt("eventLimit") == 10)
                check(events.getJSONObject(0).getString("detail") == "195")
                check(events.getJSONObject(9).getString("detail") == "204")
                check(
                    JSONArray(
                        c.getSharedPreferences("xingji_reminder_diagnostics", Context.MODE_PRIVATE)
                            .getString("events", "[]")
                    ).length() == 200
                )
                check(report.has("version") && report.has("osBuild"))
                check(!report.toString().contains("PRIVATE_FIXTURE"))
                check(!report.getJSONObject("state").has("delivered"))
                check(!report.getJSONObject("state").has("snoozed"))
            }
            result.putString("passed", completed.joinToString(","))
            result.putInt("count", completed.size)
        } catch (e: Throwable) {
            result.putString("passed", completed.joinToString(","))
            result.putString("failure", e.stackTraceToString())
            resultCode = Activity.RESULT_CANCELED
        } finally { reset() }
        finish(resultCode, result)
    }
}
