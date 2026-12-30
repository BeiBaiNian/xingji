package app.xingji.memo

import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings

/**
 * Best-effort deep links to Android battery optimization and OEM autostart /
 * background protection pages. Every attempt degrades cleanly to app details.
 */
object OemBackgroundSettings {
    fun vendorKey(manufacturer: String = Build.MANUFACTURER): String {
        val m = manufacturer.trim().lowercase()
        return when {
            m.contains("xiaomi") || m.contains("redmi") || m.contains("poco") || m.contains("blackshark") -> "xiaomi"
            m.contains("honor") -> "honor"
            m.contains("huawei") -> "huawei"
            m.contains("oppo") || m.contains("oneplus") || m.contains("realme") -> "oppo"
            m.contains("vivo") || m.contains("iqoo") -> "vivo"
            m.contains("samsung") -> "samsung"
            else -> "generic"
        }
    }

    private fun launch(context: Context, activity: Activity?, intent: Intent): Boolean {
        return try {
            val resolved = context.packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)
            if (resolved == null) return false
            if (activity != null) {
                activity.startActivity(intent)
            } else {
                context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun appDetailsIntent(context: Context): Intent =
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}"))

    fun openBatteryOptimizationSettings(context: Context, activity: Activity?): String {
        val pm = context.getSystemService(PowerManager::class.java)
        val ignoring = pm?.isIgnoringBatteryOptimizations(context.packageName) == true
        val route = when {
            !ignoring && launch(
                context,
                activity,
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:${context.packageName}"))
            ) -> "request_ignore"
            launch(context, activity, Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) -> "battery_list"
            launch(context, activity, appDetailsIntent(context)) -> "app_details"
            else -> "failed"
        }
        ReminderDiagnostics.record(context, "battery_settings_opened", detail = route)
        return route
    }

    private fun vendorCandidates(vendor: String, packageName: String): List<Pair<String, Intent>> = when (vendor) {
        "xiaomi" -> listOf(
            "miui_autostart" to Intent().setComponent(
                ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity")
            ),
            "miui_powerkeeper" to Intent().setComponent(
                ComponentName("com.miui.powerkeeper", "com.miui.powerkeeper.ui.HiddenAppsConfigActivity")
            ).putExtra("package_name", packageName).putExtra("package_label", "星记"),
            "miui_perm_editor" to Intent("miui.intent.action.APP_PERM_EDITOR")
                .putExtra("extra_pkgname", packageName)
        )
        "huawei" -> listOf(
            "huawei_startup" to Intent().setComponent(
                ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity")
            ),
            "huawei_startup_legacy" to Intent().setComponent(
                ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity")
            )
        )
        "honor" -> listOf(
            "honor_startup" to Intent().setComponent(
                ComponentName("com.hihonor.systemmanager", "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity")
            ),
            "huawei_startup" to Intent().setComponent(
                ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity")
            )
        )
        "oppo" -> listOf(
            "coloros_autostart" to Intent().setComponent(
                ComponentName("com.coloros.safecenter", "com.coloros.safecenter.startupapp.StartupAppListActivity")
            ),
            "oplus_battery" to Intent().setComponent(
                ComponentName("com.oplus.battery", "com.oplus.powermanager.fuelgaue.PowerUsageModelActivity")
            ),
            "coloros_startup_alt" to Intent().setComponent(
                ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity")
            )
        )
        "vivo" -> listOf(
            "vivo_autostart" to Intent().setComponent(
                ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity")
            ),
            "iqoo_whitelist" to Intent().setComponent(
                ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity")
            )
        )
        "samsung" -> listOf(
            "samsung_battery" to Intent().setComponent(
                ComponentName("com.samsung.android.lool", "com.samsung.android.sm.battery.ui.BatteryActivity")
            ),
            "samsung_battery_alt" to Intent().setComponent(
                ComponentName("com.samsung.android.lool", "com.samsung.android.sm.ui.battery.BatteryActivity")
            )
        )
        else -> emptyList()
    }

    fun openOemAutostartSettings(context: Context, activity: Activity?): String {
        val vendor = vendorKey()
        for ((name, intent) in vendorCandidates(vendor, context.packageName)) {
            if (launch(context, activity, intent)) {
                ReminderDiagnostics.record(context, "oem_settings_opened", detail = name)
                return name
            }
        }
        val fallback = if (launch(context, activity, appDetailsIntent(context))) "app_details" else "failed"
        ReminderDiagnostics.record(context, "oem_settings_opened", detail = fallback)
        return fallback
    }
}
