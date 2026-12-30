import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_controller.dart';
import '../core/sync_engine.dart';
import 'dialogs.dart';
import 'mobile_background_guard_panel.dart';
import 'mobile_resource_monitor_page.dart';
import 'theme.dart';

class MobileSettings extends StatefulWidget {
  const MobileSettings({super.key, required this.app});
  final AppController app;
  @override
  State<MobileSettings> createState() => _MobileSettingsState();
}

class _MobileSettingsState extends State<MobileSettings>
    with WidgetsBindingObserver {
  AppController get app => widget.app;
  bool busy = false;
  Timer? _testRefresh;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _watchTest();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(app.desktop.refreshState());
    }
  }

  void _watchTest() {
    _testRefresh?.cancel();
    if (app.desktop.timedTest['at'] == null) return;
    _testRefresh = Timer.periodic(const Duration(seconds: 2), (_) {
      final at = app.desktop.timedTest['at'] as int?;
      if (at != null && DateTime.now().millisecondsSinceEpoch < at + 90000) {
        unawaited(app.desktop.refreshState());
      } else {
        _testRefresh?.cancel();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _testRefresh?.cancel();
    super.dispose();
  }

  String timeOf(int at) => MaterialLocalizations.of(context).formatTimeOfDay(
    TimeOfDay.fromDateTime(DateTime.fromMillisecondsSinceEpoch(at)),
    alwaysUse24HourFormat: true,
  );

  String get testStatus {
    final result = app.desktop.timedTest;
    final at = result['at'] as int?;
    if (at == null) return '';
    final submitted = result['mode'] != 'failed';
    final received = result['receivedAt'] as int?;
    final foregroundAt = result['foregroundAt'] as int?;
    final started = result['startedAt'] as int?;
    final stage = result['stage'];
    final dndSkipped = result['dndSkipped'] == true;
    final audioSkipped = result['audioSkipped'] as String?;
    final snoozed = result['reason'] == 'snoozed' && started == null;
    return '30 秒闹铃链路测试 ${timeOf(at)}\n'
        '排程：${submitted
            ? result['mode'] == 'inexact'
                  ? '非精确提交'
                  : '已提交（系统精确闹钟）'
            : '登记失败'} · 触发：${received != null ? '已收到' : '等待'} · '
        '${dndSkipped
            ? '系统完全静音勿扰：已静默留痕'
            : started != null
            ? '响铃：已开始（偏差 ${((started - at) / 1000).toStringAsFixed(1)} 秒）'
            : foregroundAt != null
            ? '告警界面已弹出${audioSkipped == 'alarm_volume_zero'
                  ? '（闹钟音量为 0，仅振动）'
                  : audioSkipped == 'in_call'
                  ? '（通话中仅振动）'
                  : ''}'
            : '响铃：等待'}'
        '${stage == 'test_cancelled' ? '\n测试已取消' : ''}'
        '${stage == 'notification_posted' && !dndSkipped ? '\n已降级为普通通知，请检查闹铃渠道与精确闹钟权限' : ''}'
        '${snoozed
            ? '\n已延后 10 分钟，等待下一次触发'
            : result['stoppedAt'] != null
            ? started != null || foregroundAt != null
                  ? '\n本轮闹铃已结束'
                  : '\n未开始响铃，请复制诊断排查'
            : ''}'
        '${stage != 'test_cancelled' && !dndSkipped && started == null && foregroundAt == null && DateTime.now().millisecondsSinceEpoch > at + 10000 ? '\n尚未确认到达，请检查自启动与电池无限制并复制诊断' : ''}';
  }

  Future<void> action(Future<void> Function() work) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await work();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(safeError(e))));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget section(
    String title,
    IconData icon,
    List<Widget> children, {
    bool expanded = false,
  }) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    elevation: 0,
    clipBehavior: Clip.antiAlias,
    color: colorsOf(context).panel,
    child: ExpansionTile(
      initiallyExpanded: expanded,
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: colorsOf(context).cyan.withValues(alpha: .10),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 20, color: colorsOf(context).cyan),
      ),
      title: Text(
        title,
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: children,
    ),
  );

  Widget text(String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        value,
        style: TextStyle(fontSize: 12, color: colorsOf(context).muted),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: app,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: AppAmbient(
        child: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              section('数据库与同步', Icons.cloud_outlined, [
                text(app.sync.status),
                if (app.sync.config != null)
                  text(
                    '${app.sync.config!.host}:${app.sync.config!.port} / ${app.sync.config!.database}',
                  ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: busy
                          ? null
                          : () => action(() async {
                              final config = await connectionDialog(
                                context,
                                app.sync.config,
                              );
                              if (config != null) await app.configure(config);
                            }),
                      icon: const Icon(Icons.cable),
                      label: const Text('配置连接'),
                    ),
                    OutlinedButton(
                      onPressed: busy ? null : () => action(app.sync.sync),
                      child: const Text('立即同步'),
                    ),
                    if (app.sync.config != null)
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => action(() => app.configure(null)),
                        child: const Text('切换离线'),
                      ),
                  ],
                ),
                text('连接电脑数据库时，请填写电脑的局域网或 VPN 地址。127.0.0.1 在手机上指向手机自己。'),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('后台补同步'),
                  subtitle: const Text('系统允许时运行；需要记住设备和连接信息'),
                  value: app.backgroundSync,
                  onChanged: busy
                      ? null
                      : (v) => action(() => app.setting('background_sync', v)),
                ),
                text(
                  '后台约每 15 分钟获得一次运行机会，也可能被系统延后。电脑刚新增的事项，需要手机成功同步后才会安排提醒。手动锁定会暂停后台同步。',
                ),
                if (app.store.getMeta('background_last_success') != null)
                  text(
                    '上次后台同步：${app.store.getMeta('background_last_success')}',
                  ),
                if (app.sync.envelopeConflict) ...[
                  text('两台设备更改了主密码，请选择保留哪一份密钥包。'),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: () => action(
                          () =>
                              app.sync.resolveEnvelopeConflict(keepLocal: true),
                        ),
                        child: const Text('保留本机'),
                      ),
                      OutlinedButton(
                        onPressed: () => action(
                          () => app.sync.resolveEnvelopeConflict(
                            keepLocal: false,
                          ),
                        ),
                        child: const Text('采用服务器'),
                      ),
                    ],
                  ),
                ],
                if (app.sync.devices.isNotEmpty) ...[
                  const Divider(),
                  text('已登记设备'),
                  for (final device in app.sync.devices)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${device['device_id']}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      subtitle: Text(
                        '游标 ${device['last_cursor'] ?? device['ack_cursor'] ?? '—'} · ${device['last_seen'] ?? ''}',
                      ),
                    ),
                ],
              ], expanded: true),
              section('系统提醒', Icons.notifications_outlined, [
                MobileBackgroundGuardPanel(
                  app: app,
                  busy: busy,
                  action: action,
                ),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('备忘录到期提醒'),
                ),
                text(app.desktop.status),
                if (!app.notificationsEnabled) text('本机提醒已暂停，开启后才会登记事项闹铃。'),
                if (app.desktop.nextReminderAt != null)
                  text(
                    '下一次本机计划：${app.desktop.nextReminderAt!.toLocal().toString().substring(0, 16)}',
                  ),
                SwitchListTile.adaptive(
                  key: const Key('alarm-reminders'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('到点自动响闹钟'),
                  subtitle: const Text('默认开启 · 亮屏与息屏均按手机系统闹钟铃声与静音/勿扰规则响铃'),
                  value: app.alarmReminders,
                  onChanged: busy
                      ? null
                      : (v) => action(() => app.setting('alarm_reminders', v)),
                ),
                if (app.alarmReminders || app.hasForceAlarmMemos) ...[
                  text(
                    '设好提醒时间保存后，默认使用 Android 最高优先级系统闹钟调度。无论亮屏还是息屏，到点均以系统默认闹钟铃声与系统闹钟音量响铃：普通静音/振动与勿扰模式完全遵循手机系统闹钟规则，星记不额外干预；关闭闹铃不会完成备忘录。',
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: busy || !app.notificationsEnabled
                            ? null
                            : () => action(() async {
                                await app.desktop.scheduleTimedTest();
                                _watchTest();
                              }),
                        child: const Text('30 秒后闹铃测试'),
                      ),
                      OutlinedButton(
                        onPressed: () =>
                            action(app.desktop.alarmChannelSettings),
                        child: const Text('闹铃通知渠道'),
                      ),
                      TextButton(
                        onPressed: () => action(app.desktop.alarmSoundSettings),
                        child: const Text('调整闹钟音量'),
                      ),
                    ],
                  ),
                  text('此测试与真实备忘录使用同一套系统精确闹钟和响铃链路。点击后可直接划掉星记或锁屏等待，不会新增备忘录。'),
                  if (testStatus.isNotEmpty) ...[
                    text(testStatus),
                    TextButton(
                      onPressed: () => action(app.desktop.cancelTimedTest),
                      child: const Text('取消定时测试'),
                    ),
                  ],
                ],
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('本机提醒'),
                  value: app.notificationsEnabled,
                  onChanged: busy
                      ? null
                      : (v) => action(() => app.setting('notifications', v)),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('通知显示标题'),
                  subtitle: const Text('开启后标题会出现在闹铃与通知界面中'),
                  value: app.showTitles,
                  onChanged: busy
                      ? null
                      : (v) => action(() => app.setting('show_titles', v)),
                ),
                SwitchListTile.adaptive(
                  key: const Key('setting-quiet-hours'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('夜间勿扰'),
                  subtitle: const Text('默认开启 · 22:00—08:00 的普通提醒顺延到 08:00（可手动关闭）'),
                  value: app.quiet,
                  onChanged: busy
                      ? null
                      : (v) => action(() => app.setting('quiet', v)),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () => action(app.desktop.requestPermissions),
                      child: const Text('申请通知权限'),
                    ),
                    OutlinedButton(
                      onPressed: () =>
                          action(app.desktop.openNotificationSettings),
                      child: const Text('通知设置'),
                    ),
                    if (!app.desktop.exact)
                      OutlinedButton(
                        onPressed: () => action(app.desktop.exactSettings),
                        child: const Text('允许准时提醒'),
                      ),
                    OutlinedButton(
                      onPressed: () => action(app.desktop.test),
                      child: const Text('测试普通通知'),
                    ),
                    TextButton(
                      onPressed: () => action(() => app.schedule(force: true)),
                      child: const Text('重新排程'),
                    ),
                  ],
                ),
                text('已同步并登记的提醒可离线工作。手机关机、强行停止、关闭通知或厂商省电策略可能影响送达；重新打开会检查并补排。'),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => action(app.desktop.appSettings),
                      child: const Text('打开星记系统设置'),
                    ),
                    TextButton(
                      onPressed: () => action(app.desktop.refreshState),
                      child: const Text('刷新提醒状态'),
                    ),
                  ],
                ),
                const Divider(height: 24),
                ListTile(
                  key: const Key('settings-open-resource-monitor'),
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.monitor_heart_outlined,
                    color: colorsOf(context).cyan,
                  ),
                  title: const Text(
                    '后台守护与资源监控',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    '查看守护启停、单实例防重复计数、整 App 进程/内存与电量策略',
                    style: TextStyle(
                      fontSize: 12,
                      color: colorsOf(context).muted,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MobileResourceMonitorPage(app: app),
                    ),
                  ),
                ),
                ExpansionTile(
                  key: const Key('advanced-diagnostics'),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(top: 4, bottom: 8),
                  title: const Text(
                    '高级排障与诊断',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    '导出最近 10 条提醒事件与设备状态摘要（不含标题正文）',
                    style: TextStyle(
                      fontSize: 12,
                      color: colorsOf(context).muted,
                    ),
                  ),
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        key: const Key('copy-reminder-diagnostics'),
                        onPressed: busy
                            ? null
                            : () => action(() async {
                                final report = await app.desktop
                                    .reminderDiagnostics();
                                if (report.isEmpty) {
                                  throw StateError('empty diagnostics');
                                }
                                await Clipboard.setData(
                                  ClipboardData(text: report),
                                );
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        '已复制最近 10 条事件与状态摘要，不含事项标题正文',
                                      ),
                                    ),
                                  );
                                }
                              }),
                        icon: const Icon(Icons.copy_outlined),
                        label: const Text('复制最近 10 条诊断'),
                      ),
                    ),
                  ],
                ),
              ]),
              section('安全与备份', Icons.shield_outlined, [
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('三天内免输主密码'),
                  subtitle: const Text('使用设备密钥保护，每三天验证一次'),
                  value: app.remember,
                  onChanged: busy ? null : (v) => action(() => app.setTrust(v)),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: busy
                          ? null
                          : () => action(() async {
                              final value = await secretDialog(
                                context,
                                title: '更改主密码',
                                newPassword: true,
                                allowRecovery: false,
                              );
                              if (value != null) {
                                await app.changePassword(value.secret);
                              }
                            }),
                      child: const Text('更改主密码'),
                    ),
                    OutlinedButton(
                      onPressed: busy
                          ? null
                          : () => action(() => exportBackup(context, app)),
                      child: const Text('导出加密备份'),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => action(() async {
                              await app.lock();
                              if (context.mounted) Navigator.pop(context);
                            }),
                      child: const Text('立即锁定'),
                    ),
                  ],
                ),
                text(
                  '备份可在手机或电脑的首次使用页面恢复。本机图片未纳入备份。请保存主密码或恢复码。更改主密码后重新导出备份；已有备份不会自动失效。',
                ),
                text('资料库 ID'),
                SelectableText(
                  app.crypto.vaultId ?? '',
                  style: const TextStyle(fontSize: 12),
                ),
                TextButton(
                  onPressed: () => Clipboard.setData(
                    ClipboardData(text: app.crypto.vaultId ?? ''),
                  ),
                  child: const Text('复制资料库 ID'),
                ),
              ]),
              section('编辑与偏好', Icons.edit_note_rounded, [
                SwitchListTile.adaptive(
                  key: const Key('setting-markdown-enabled'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('默认使用 Markdown 渲染正文'),
                  subtitle: const Text('详情页与历史预览默认识别 Markdown，不加载外部网络图片'),
                  value: app.markdownEnabled,
                  onChanged: busy
                      ? null
                      : (v) =>
                            action(() => app.setting('markdown_enabled', v)),
                ),
                SwitchListTile.adaptive(
                  key: const Key('setting-prompt-reminder-on-save'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('新建未设提醒时保存前提示'),
                  subtitle: const Text('仅新建备忘录未设提醒点击保存时轻提示'),
                  value: app.promptReminderOnNewSave,
                  onChanged: busy
                      ? null
                      : (v) => action(
                          () => app.setting('prompt_reminder_on_new_save', v),
                        ),
                ),
                const SizedBox(height: 8),
                MaxImagesPerMemoControl(app: app),
              ]),
              section('外观与资料', Icons.info_outline, [
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('深色模式'),
                  value: app.darkMode,
                  onChanged: (_) => app.toggleTheme(),
                ),
                text('星记 ${appBuildName ?? '0.5.3'} · Android\n兼容 Android 8.0 及以上'),
                TextButton(
                  onPressed: () => showLicensePage(
                    context: context,
                    applicationName: '星记',
                    applicationVersion: appBuildName,
                  ),
                  child: const Text('开源组件许可'),
                ),
                text('本地资料目录'),
                SelectableText(
                  app.dataDirectory,
                  style: const TextStyle(fontSize: 12),
                ),
                text(
                  '备忘录内容加密保存在本机 SQLite，并与 PostgreSQL 同步。完成归档长期保留；永久删除需二次确认。系统运行元数据和提醒时间并非全部加密。',
                ),
              ]),
            ],
          ),
        ),
      ),
    ),
  );
}
