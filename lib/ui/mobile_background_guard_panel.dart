import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../platform/desktop_service.dart';
import 'mobile_resource_monitor_page.dart';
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
        (d.alarmNeeded
            ? (d.alarmChannelAllowed && d.alarmChannelHighPriority)
            : d.allowed);
    final exactOk = d.exact;
    final fullScreenOk = !d.alarmNeeded || d.fullScreen;
    final batteryOk = !d.batteryOptimized;

    final Color dotColor;
    final String headline;
    if (!app.notificationsEnabled) {
      dotColor = c.muted;
      headline = '本机提醒已暂停 · 开启后恢复系统闹钟守护';
    } else if (!notifOk || !exactOk) {
      dotColor = Theme.of(context).colorScheme.error;
      headline = '后台闹钟未就绪 · 缺少关键系统权限';
    } else if (!batteryOk || !fullScreenOk) {
      dotColor = const Color(0xFFD97706);
      headline = '后台闹钟待加固 · 建议完成下方推荐设置';
    } else {
      dotColor = const Color(0xFF2E9F6B);
      headline = '后台闹钟守护就绪 · ${d.scheduledCount} 项待提醒';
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
      syncSummary = '未配置远程同步（本机离线闹钟照常由系统守护）';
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
            Padding(
              padding: const EdgeInsets.only(left: 24),
              child: actionButton,
            ),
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
                title: '系统通知与闹铃渠道权限',
                subtitle: notifOk
                    ? '已开启，到点可正常响铃并显示关闭入口'
                    : d.notificationsAllowed && d.alarmNeeded && d.alarmChannelAllowed
                    ? '「闹铃提醒」渠道未设为高优先级，横幅与锁屏弹窗可能受限'
                    : '未开启系统通知或「闹铃提醒」渠道被关闭',
                actionButton: notifOk
                    ? null
                    : OutlinedButton(
                        key: const Key('guard-fix-notifications'),
                        onPressed: busy
                            ? null
                            : () => action(
                                d.notificationsAllowed && d.alarmNeeded
                                    ? d.alarmChannelSettings
                                    : d.openNotificationSettings,
                              ),
                        child: const Text('开启通知/渠道'),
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
                subtitle: exactOk
                    ? '已授权，可按设定时间准时触发系统级闹钟'
                    : '未授权精确闹钟，系统可能会推迟提醒',
                actionButton: exactOk
                    ? null
                    : OutlinedButton(
                        key: const Key('guard-fix-exact'),
                        onPressed: busy ? null : () => action(d.exactSettings),
                        child: const Text('去授权'),
                      ),
              ),
              if (d.alarmNeeded)
                checkRow(
                  key: const Key('guard-check-fullscreen'),
                  icon: fullScreenOk
                      ? Icons.check_circle_outline
                      : Icons.warning_amber_rounded,
                  iconColor: fullScreenOk
                      ? const Color(0xFF2E9F6B)
                      : const Color(0xFFD97706),
                  title: '锁屏全屏闹铃界面',
                  subtitle: fullScreenOk
                      ? '已允许，息屏锁屏时可直接亮屏弹出关闭界面'
                      : '未允许全屏通知，锁屏时将退化为通知横幅（建议开启）',
                  actionButton: fullScreenOk
                      ? null
                      : OutlinedButton(
                          key: const Key('guard-fix-fullscreen'),
                          onPressed: busy
                              ? null
                              : () => action(d.fullScreenSettings),
                          child: const Text('允许锁屏全屏'),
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
                    : '当前受电池优化限制，划掉卡片几分钟后可能被系统冻结',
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
                icon: syncOk ? Icons.check_circle_outline : Icons.info_outline,
                iconColor: syncOk ? const Color(0xFF2E9F6B) : c.muted,
                title: '跨端后台补同步',
                subtitle: syncSummary,
              ),
              const SizedBox(height: 10),
              Container(
                key: const Key('guard-system-dnd-info'),
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.panel,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.line),
                ),
                child: Text(
                  '系统闹钟音量：${d.alarmVolume} · ${d.dndSummary}',
                  style: small,
                ),
              ),
              const Divider(height: 20),
              SwitchListTile.adaptive(
                key: const Key('setting-android-guard-service'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  '极轻后台常驻守护服务（可选 · 严格单实例）',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                ),
                subtitle: Text(
                  '默认关闭。开启后保留唯一纯原生守护实例并带防死循环熔断，绝不随重复打开应用叠加；国产强杀机型可按需与系统闹钟双保险。',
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
                          : d.guardState == 'starting'
                          ? c.cyan
                          : d.guardThrottled
                          ? Theme.of(context).colorScheme.error
                          : const Color(0xFFD97706),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        d.guardRunning
                            ? '常驻守护运行中（单实例 · 已防重复启动 ${d.guardDuplicatesPrevented} 次）'
                            : d.guardState == 'starting'
                            ? '正在启动单实例后台守护服务…'
                            : d.guardThrottled
                            ? '系统连续清理进程已自动熔断停服（系统精确闹钟仍独立生效），请先检查自启动后重试'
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
                    if (!d.guardRunning && d.guardState != 'starting')
                      OutlinedButton(
                        key: const Key('guard-restart-service'),
                        onPressed: busy
                            ? null
                            : () => action(() => d.setGuardService(true)),
                        child: const Text('重试启动守护'),
                      ),
                    TextButton(
                      key: const Key('guard-channel-settings'),
                      onPressed: busy
                          ? null
                          : () => action(d.guardChannelSettings),
                      child: const Text('调整常驻通知折叠/静音'),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const Key('open-resource-monitor'),
                onPressed: busy
                    ? null
                    : () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => MobileResourceMonitorPage(app: app),
                        ),
                      ),
                icon: const Icon(Icons.monitor_heart_outlined, size: 18),
                label: const Text('查看后台程序与资源监控（进程 / 内存 / 电量）'),
              ),
              const SizedBox(height: 6),
              Text(
                app.androidGuardService
                    ? '按 Android 系统规范，常驻服务需保留通知栏常驻项；若在系统设置中手动「强行停止」，需再次打开星记恢复。'
                    : '默认由系统最高优先级闹钟与开机恢复守护，平时 0 MB 后台待机；状态栏出现闹钟图标属 Android 精确唤醒正常标记。',
                style: small,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
