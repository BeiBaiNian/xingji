import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../platform/desktop_service.dart';
import 'theme.dart';

/// Android background reminder readiness & OEM keep-alive checklist panel.
class MobileBackgroundGuardPanel extends StatelessWidget {
  const MobileBackgroundGuardPanel({
    super.key,
    required this.app,
    required this.busy,
    required this.action,
  });

  final AppController app;
  final bool busy;
  final Future<void> Function(Future<void> Function() work) action;

  String _formatLocalMinute(DateTime time) {
    final l = time.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }

  String _restoreActionLabel(String actionName) => switch (actionName) {
    'BOOT_COMPLETED' => '开机恢复',
    'MY_PACKAGE_REPLACED' => '更新恢复',
    'TIME_SET' => '时间变更恢复',
    'TIMEZONE_CHANGED' => '时区变更恢复',
    'SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED' => '准时权限变更恢复',
    _ => '系统恢复',
  };

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final d = app.desktop;
    final guide = DesktopService.oemGuideFor(d.manufacturer);
    final notifOk =
        d.notificationsAllowed &&
        (app.alarmReminders ? d.screenOnAllowed : d.allowed);
    final exactOk = d.exact;
    final batteryOk = !d.batteryOptimized;
    final clockMissing = d.alarmNeeded && !d.clockBackgroundAllowed;

    final Color dotColor;
    final String headline;
    if (!app.notificationsEnabled) {
      dotColor = c.muted;
      headline = '本机提醒已暂停 · 开启后恢复系统守护';
    } else if (!notifOk || !exactOk) {
      dotColor = Theme.of(context).colorScheme.error;
      headline = '后台守护未就绪 · 缺少关键系统权限';
    } else if (!batteryOk || clockMissing) {
      dotColor = const Color(0xFFD97706);
      headline = '后台守护待加固 · 建议完成下方推荐设置';
    } else {
      dotColor = const Color(0xFF2E9F6B);
      headline = '后台提醒守护就绪 · ${d.scheduledCount} 项待提醒';
    }

    final subParts = <String>[
      d.nextReminderAt != null
          ? '下次计划：${_formatLocalMinute(d.nextReminderAt!)}'
          : '暂无待发提醒',
      if (d.lastRestoreAt != null)
        '最近${_restoreActionLabel(d.lastRestoreAction)}：${_formatLocalMinute(d.lastRestoreAt!)}',
    ];

    final small = TextStyle(fontSize: 12, color: c.muted);
    final hasRemote = app.sync.config != null;
    final bgLocked = app.store.getMeta('background_locked') == 'true';
    final bgLastSuccess = app.store.getMeta('background_last_success');
    final bgLastResult = app.store.getMeta('background_last_result');
    final bool syncOk;
    final String syncSummary;
    if (!hasRemote) {
      syncOk = true;
      syncSummary = '未配置远程同步（本机离线提醒照常由系统守护）';
    } else if (!app.backgroundSync) {
      syncOk = false;
      syncSummary = '已关闭后台补同步，电脑新增事项需打开星记同步后才会提醒';
    } else if (!app.remember) {
      syncOk = false;
      syncSummary = '需开启「三天内免输主密码」才能在后台自动补同步';
    } else if (bgLocked) {
      syncOk = false;
      syncSummary = '已手动锁定，解锁资料库后自动恢复后台补同步';
    } else {
      syncOk = bgLastResult != 'retry';
      final suffix = bgLastSuccess != null
          ? ' · 上次成功 ${bgLastSuccess.length >= 16 ? bgLastSuccess.substring(0, 16).replaceFirst('T', ' ') : bgLastSuccess}'
          : bgLastResult == 'retry'
          ? ' · 上次待重试'
          : '';
      syncSummary = '已启用（约每 15 分钟补同步电脑新增提醒）$suffix';
    }

    Widget checkRow({
      required Key key,
      required IconData icon,
      required Color iconColor,
      required String title,
      required String subtitle,
      Widget? actionButton,
    }) => Padding(
      key: key,
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(icon, size: 16, color: iconColor),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(subtitle, style: small),
                  ],
                ),
              ),
            ],
          ),
          if (actionButton != null) ...[
            const SizedBox(height: 6),
            Padding(padding: const EdgeInsets.only(left: 24), child: actionButton),
          ],
        ],
      ),
    );

    return Padding(
      key: const Key('mobile-background-guard-card'),
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: c.raised,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: c.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Icon(Icons.circle, size: 10, color: dotColor),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      headline,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(subParts.join(' · '), style: small),
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 18),
          checkRow(
            key: const Key('guard-check-notifications'),
            icon: notifOk
                ? Icons.check_circle_outline
                : Icons.error_outline,
            iconColor: notifOk
                ? const Color(0xFF2E9F6B)
                : Theme.of(context).colorScheme.error,
            title: '系统通知权限',
            subtitle: notifOk ? '已开启，到点可正常弹出提醒' : '未开启系统通知或提醒渠道被关闭',
            actionButton: notifOk
                ? null
                : OutlinedButton(
                    key: const Key('guard-fix-notifications'),
                    onPressed: busy
                        ? null
                        : () => action(d.openNotificationSettings),
                    child: const Text('开启通知'),
                  ),
          ),
          checkRow(
            key: const Key('guard-check-exact'),
            icon: exactOk
                ? Icons.check_circle_outline
                : Icons.error_outline,
            iconColor: exactOk
                ? const Color(0xFF2E9F6B)
                : Theme.of(context).colorScheme.error,
            title: '准时提醒（精确闹钟）',
            subtitle: exactOk ? '已授权，可按计划分钟准时触发' : '未授权精确闹钟，系统可能会推迟提醒',
            actionButton: exactOk
                ? null
                : OutlinedButton(
                    key: const Key('guard-fix-exact'),
                    onPressed: busy ? null : () => action(d.exactSettings),
                    child: const Text('去授权'),
                  ),
          ),
          checkRow(
            key: const Key('guard-check-battery'),
            icon: batteryOk
                ? Icons.check_circle_outline
                : Icons.warning_amber_rounded,
            iconColor: batteryOk
                ? const Color(0xFF2E9F6B)
                : const Color(0xFFD97706),
            title: '电池优化（后台无限制）',
            subtitle: batteryOk
                ? '已加入电池白名单，锁屏与划走界面更稳妥'
                : '当前受电池优化限制，锁屏或划走后可能延迟提醒',
            actionButton: batteryOk
                ? null
                : OutlinedButton(
                    key: const Key('guard-fix-battery'),
                    onPressed: busy
                        ? null
                        : () => action(d.batteryOptimizationSettings),
                    child: const Text('设为无限制'),
                  ),
          ),
          checkRow(
            key: const Key('guard-check-oem'),
            icon: Icons.tune_outlined,
            iconColor: c.cyan,
            title: '${guide.displayName} 后台保护',
            subtitle: '${guide.tip}（厂商自启动状态系统不开放读取，设置后可用下方 30 秒测试验证）',
            actionButton: OutlinedButton(
              key: const Key('guard-open-oem'),
              onPressed: busy ? null : () => action(d.oemAutostartSettings),
              child: Text(guide.buttonLabel),
            ),
          ),
          checkRow(
            key: const Key('guard-check-sync'),
            icon: syncOk
                ? Icons.check_circle_outline
                : Icons.info_outline,
            iconColor: syncOk ? const Color(0xFF2E9F6B) : c.muted,
            title: '跨端后台补同步',
            subtitle: syncSummary,
          ),
          const Divider(height: 20),
          SwitchListTile.adaptive(
            key: const Key('setting-android-guard-service'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text(
              '极轻后台常驻守护服务（可选）',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
            subtitle: Text(
              '默认关闭。开启后在通知栏底部挂一条静默状态通知（纯原生零界面进程、不接触主密码），可减轻国产机型杀后台带来的延迟。',
              style: small,
            ),
            value: app.androidGuardService,
            onChanged: busy
                ? null
                : (v) => action(() => app.setting('android_guard_service', v)),
          ),
          if (app.androidGuardService) ...[
            const SizedBox(height: 4),
            Row(
              key: const Key('android-guard-service-status'),
              children: [
                Icon(
                  Icons.circle,
                  size: 8,
                  color: d.guardRunning
                      ? const Color(0xFF2E9F6B)
                      : const Color(0xFFD97706),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    d.guardRunning
                        ? '常驻守护运行中 · 纯原生静默护航（与系统闹钟双保险）'
                        : '常驻守护未运行${d.guardLastError.isNotEmpty ? '（系统限制：${d.guardLastError}，系统闹钟仍照常生效）' : '，可点下方重试启动'}',
                    style: small,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!d.guardRunning)
                  OutlinedButton(
                    key: const Key('guard-restart-service'),
                    onPressed: busy
                        ? null
                        : () => action(() => d.setGuardService(true)),
                    child: const Text('重试启动守护'),
                  ),
                TextButton(
                  key: const Key('guard-channel-settings'),
                  onPressed: busy ? null : () => action(d.guardChannelSettings),
                  child: const Text('调整常驻通知折叠/静音'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 6),
          Text(
            app.androidGuardService
                ? '按 Android 系统规范，常驻服务需保留通知栏常驻项；若在系统设置中手动“强行停止”，需再次打开星记恢复。'
                : '默认由系统闹钟与开机恢复守护，无需常驻界面（0 MB 后台待机）；请勿在系统设置中对星记执行“强行停止”。',
            style: small,
          ),
        ],
          ),
        ),
      ),
    );
  }
}
