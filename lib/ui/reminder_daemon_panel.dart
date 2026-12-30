import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import 'theme.dart';

/// Windows settings card for the xingji_reminder.exe background service.
class ReminderDaemonPanel extends StatefulWidget {
  const ReminderDaemonPanel({
    super.key,
    required this.app,
    required this.busy,
    required this.action,
  });
  final AppController app;
  final bool busy;
  final Future<void> Function(Future<void> Function() work) action;

  @override
  State<ReminderDaemonPanel> createState() => _ReminderDaemonPanelState();
}

class _ReminderDaemonPanelState extends State<ReminderDaemonPanel> {
  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    await app.desktop.refreshDaemon();
    if (mounted) setState(() {});
  }

  String get _statusText {
    final d = app.desktop;
    if (!app.reminderDaemon) return '后台提醒服务已关闭 · 由星记窗口自身管理提醒';
    if (!d.daemonInstalled) return '未找到后台提醒服务程序 · 当前使用系统计划通知';
    if (!d.daemonActive) return '后台提醒服务未运行 · 当前使用系统计划通知';
    final mb = d.daemonMemoryBytes > 0
        ? ' · 约 ${(d.daemonMemoryBytes / 1048576).toStringAsFixed(1)} MB'
        : '';
    return '后台提醒服务运行中 · PID ${d.daemonPid}$mb · ${d.daemonScheduled} 项待提醒';
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final running = app.desktop.daemonActive;
    final small = TextStyle(color: c.muted, fontSize: 12);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          key: const Key('reminder-daemon-status'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: c.raised,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.line),
          ),
          child: Row(
            children: [
              Icon(
                Icons.circle,
                size: 10,
                color: running ? const Color(0xFF2E9F6B) : c.muted,
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(_statusText)),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Text('在任务管理器中可查看“星记后台提醒服务”（xingji_reminder.exe）', style: small),
        SwitchListTile.adaptive(
          key: const Key('setting-reminder-daemon'),
          contentPadding: EdgeInsets.zero,
          value: app.reminderDaemon,
          onChanged: widget.busy
              ? null
              : (v) => widget.action(() async {
                  await app.setting('reminder_daemon', v);
                  await _refresh();
                }),
          title: const Text('启用后台提醒常驻服务'),
          subtitle: Text('关闭主窗口后释放界面内存，仅保留极轻后台程序守候提醒与托盘图标。', style: small),
        ),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            OutlinedButton(
              onPressed: widget.busy || !app.reminderDaemon
                  ? null
                  : () => widget.action(() async {
                      await app.desktop.stopDaemon();
                      await app.desktop.startDaemon();
                      await app.schedule(force: true);
                      await _refresh();
                    }),
              child: const Text('立即启动 / 重启服务'),
            ),
            OutlinedButton(
              onPressed: widget.busy || !running
                  ? null
                  : () => widget.action(() async {
                      await app.desktop.stopDaemon();
                      await app.schedule(force: true);
                      await _refresh();
                    }),
              child: const Text('停止服务'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '手机端新增的提醒需先在本机星记中同步一次，后台服务才会知道；它不连接数据库，也不接触主密码。',
          style: small,
        ),
      ],
    );
  }
}
