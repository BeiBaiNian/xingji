import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/sync_engine.dart';
import 'theme.dart';

/// On-demand Android background guard singleton status, process/service inventory,
/// memory breakdown (PSS/VmRSS), CPU time and battery/standby monitor page.
class MobileResourceMonitorPage extends StatefulWidget {
  const MobileResourceMonitorPage({super.key, required this.app});
  final AppController app;

  @override
  State<MobileResourceMonitorPage> createState() =>
      _MobileResourceMonitorPageState();
}

class _MobileResourceMonitorPageState extends State<MobileResourceMonitorPage>
    with WidgetsBindingObserver {
  AppController get app => widget.app;
  bool loading = true;
  bool busy = false;
  String? errorText;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    if (mounted) {
      setState(() {
        loading = true;
        errorText = null;
      });
    }
    try {
      await app.desktop.fetchResourceSnapshot();
    } catch (e) {
      if (mounted) errorText = safeError(e);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _run(Future<void> Function() work) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await work();
      await app.desktop.fetchResourceSnapshot();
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

  String _formatMb(num kb) => '${(kb / 1024).toStringAsFixed(1)} MB';

  String _formatDuration(int ms) {
    if (ms <= 0) return '—';
    final totalSec = ms ~/ 1000;
    if (totalSec < 60) return '$totalSec 秒';
    final totalMin = totalSec ~/ 60;
    if (totalMin < 60) return '$totalMin 分钟 ${totalSec % 60} 秒';
    final hours = totalMin ~/ 60;
    return '$hours 小时 ${totalMin % 60} 分钟';
  }

  String _formatTime(int ms) {
    if (ms <= 0) return '—';
    final l = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}:${two(l.second)}';
  }

  String _formatCpu(int cpuMs, int uptimeMs) {
    final sec = (cpuMs / 1000).toStringAsFixed(2);
    final pct = uptimeMs > 0
        ? (cpuMs * 100.0 / uptimeMs).clamp(0.0, 100.0).toStringAsFixed(2)
        : '0.00';
    return '$sec 秒（占本次进程运行时间约 $pct%）';
  }

  Widget _card({
    Key? key,
    required String title,
    required IconData icon,
    required List<Widget> children,
  }) {
    final c = colorsOf(context);
    return Card(
      key: key,
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: c.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.line),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: c.cyan),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const Divider(height: 18),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _kv(String label, String value, {Color? valueColor}) {
    final c = colorsOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 124,
            child: Text(label, style: TextStyle(fontSize: 12, color: c.muted)),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: valueColor ?? c.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final small = TextStyle(fontSize: 12, color: c.muted);
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        final s = app.desktop.resourceSnapshot;
        final hasData = s.isNotEmpty;
        final guardRunning = app.desktop.guardRunning;
        final guardState = app.desktop.guardState;
        final guardThrottled = app.desktop.guardThrottled;
        final guardEnabled = app.androidGuardService;
        final guardStartedAt =
            app.desktop.guardStartedAt?.millisecondsSinceEpoch ?? 0;
        final guardDuplicates = app.desktop.guardDuplicatesPrevented;
        final guardLastError = app.desktop.guardLastError;
        final capturedAt = (s['capturedAt'] as num?)?.toInt() ?? 0;
        final nowMs = capturedAt > 0
            ? capturedAt
            : DateTime.now().millisecondsSinceEpoch;
        final pid = (s['pid'] as num?)?.toInt() ?? 0;
        final processCount = (s['processCount'] as num?)?.toInt() ?? 0;
        final processes = (s['processes'] as List? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        final components = (s['components'] as List? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        final totalPssKb = (s['totalPssKb'] as num?)?.toInt() ?? 0;
        final dalvikPssKb = (s['dalvikPssKb'] as num?)?.toInt() ?? 0;
        final nativePssKb = (s['nativePssKb'] as num?)?.toInt() ?? 0;
        final graphicsKb = (s['graphicsKb'] as num?)?.toInt() ?? 0;
        final otherPssKb = (s['otherPssKb'] as num?)?.toInt() ?? 0;
        final vmRssKb = (s['vmRssKb'] as num?)?.toInt() ?? 0;
        final threadCount = (s['threadCount'] as num?)?.toInt() ?? 0;
        final cpuMs = (s['cpuElapsedMs'] as num?)?.toInt() ?? 0;
        final uptimeMs = (s['processUptimeMs'] as num?)?.toInt() ?? 0;
        final batteryLevel = (s['batteryLevel'] as num?)?.toInt() ?? -1;
        final batteryCharging = s['batteryCharging'] == true;
        final ignoringBattery = s['ignoringBatteryOptimizations'] == true;
        final powerSaveMode = s['powerSaveMode'] == true;
        final standbyBucket = s['standbyBucket'] as String? ?? '—';
        final scheduledCount = (s['scheduledCount'] as num?)?.toInt() ?? 0;
        final nextReminderAt = (s['nextReminderAt'] as num?)?.toInt() ?? 0;
        final alarmVolume =
            (s['alarmVolume'] as num?)?.toInt() ?? app.desktop.alarmVolume;

        final guardDotColor = guardRunning
            ? const Color(0xFF2E9F6B)
            : guardState == 'starting'
            ? c.cyan
            : guardThrottled
            ? Theme.of(context).colorScheme.error
            : guardEnabled
            ? const Color(0xFFD97706)
            : c.muted;

        final guardHeadline = guardRunning
            ? '运行中（严格单实例）'
            : guardState == 'starting'
            ? '正在启动单实例守护服务…'
            : guardThrottled
            ? '已触发防死循环熔断（系统反复清理进程）'
            : guardEnabled
            ? '已开启但当前未运行'
            : '已关闭（默认由系统精确闹钟 0 MB 守护）';

        return Scaffold(
          key: const Key('resource-monitor-page'),
          appBar: AppBar(
            title: const Text('后台守护与资源监控'),
            actions: [
              IconButton(
                key: const Key('resource-refresh-button'),
                tooltip: '刷新资源快照',
                onPressed: loading || busy ? null : _refresh,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: AppAmbient(
            child: SafeArea(
              top: false,
              child: loading && !hasData
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        if (errorText != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              errorText!,
                              style: TextStyle(color: c.danger, fontSize: 13),
                            ),
                          ),
                        _card(
                          key: const Key('resource-guard-status'),
                          title: '后台常驻守护服务（严格单实例）',
                          icon: Icons.verified_user_outlined,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.circle,
                                  size: 10,
                                  color: guardDotColor,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    guardHeadline,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            _kv('当前进程 PID', pid > 0 ? '$pid' : '—'),
                            _kv(
                              '本次守护运行时长',
                              guardRunning && guardStartedAt > 0
                                  ? _formatDuration(nowMs - guardStartedAt)
                                  : guardState == 'starting'
                                  ? '启动中'
                                  : '未运行',
                            ),
                            _kv('已拦截重复启动', '$guardDuplicates 次（同实例直接复用，不叠加）'),
                            if (guardLastError.isNotEmpty)
                              _kv(
                                '最近状态提示',
                                guardLastError == 'restart_throttled'
                                    ? '2 分钟内连续被系统清理重启达 3 次，已自动停服止损；请核对自启动与电池无限制'
                                    : guardLastError,
                                valueColor: const Color(0xFFD97706),
                              ),
                            const SizedBox(height: 6),
                            SwitchListTile.adaptive(
                              key: const Key('resource-guard-switch'),
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                              title: const Text('启用极轻后台常驻守护（可选）'),
                              subtitle: Text(
                                '默认关闭；即使多次打开星记也只会保持 1 个单实例，不会在后台无限叠加。',
                                style: small,
                              ),
                              value: guardEnabled,
                              onChanged: busy
                                  ? null
                                  : (v) => _run(
                                      () => app.setting(
                                        'android_guard_service',
                                        v,
                                      ),
                                    ),
                            ),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                OutlinedButton(
                                  key: const Key('resource-guard-start'),
                                  onPressed: busy
                                      ? null
                                      : () => _run(
                                          () => app.setting(
                                            'android_guard_service',
                                            true,
                                          ),
                                        ),
                                  child: Text(guardRunning ? '检测复用/刷新' : '启动守护'),
                                ),
                                if (guardRunning || guardEnabled)
                                  OutlinedButton(
                                    key: const Key('resource-guard-stop'),
                                    onPressed: busy
                                        ? null
                                        : () => _run(
                                            () => app.setting(
                                              'android_guard_service',
                                              false,
                                            ),
                                          ),
                                    child: const Text('停止守护'),
                                  ),
                                TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => _run(
                                          app.desktop.guardChannelSettings,
                                        ),
                                  child: const Text('常驻通知静音/折叠'),
                                ),
                              ],
                            ),
                          ],
                        ),
                        _card(
                          key: const Key('resource-processes-card'),
                          title: '整 App 存活进程与后台任务（共 $processCount 个进程）',
                          icon: Icons.layers_outlined,
                          children: [
                            for (final proc in processes)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: c.raised,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: c.line),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${proc['name']}  ·  PID ${proc['pid']}',
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '状态：${proc['importance']}'
                                        '${(proc['pssKb'] as num? ?? 0) > 0 ? ' · 内存 ${_formatMb(proc['pssKb'] as num)}' : ''}'
                                        '${(proc['threads'] as num? ?? 0) > 0 ? ' · ${proc['threads']} 线程' : ''}',
                                        style: small,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            const SizedBox(height: 4),
                            Text('后台服务与调度组件明细', style: small),
                            const SizedBox(height: 6),
                            for (final item in components)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 4),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.circle,
                                      size: 8,
                                      color: item['active'] == true
                                          ? const Color(0xFF2E9F6B)
                                          : c.muted,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '${item['name']}（${item['className']}）',
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                    Text(
                                      '${item['status']}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: item['active'] == true
                                            ? c.ink
                                            : c.muted,
                                        fontWeight: item['active'] == true
                                            ? FontWeight.w500
                                            : FontWeight.normal,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            if (scheduledCount > 0 && nextReminderAt > 0) ...[
                              const SizedBox(height: 6),
                              _kv('下次系统闹钟', _formatTime(nextReminderAt)),
                            ],
                          ],
                        ),
                        _card(
                          key: const Key('resource-memory-card'),
                          title: '内存占用（按需实时采样）',
                          icon: Icons.memory_outlined,
                          children: [
                            _kv(
                              '实际物理内存 (PSS)',
                              totalPssKb > 0 ? _formatMb(totalPssKb) : '—',
                            ),
                            _kv(
                              '常驻集 (VmRSS)',
                              vmRssKb > 0 ? _formatMb(vmRssKb) : '—',
                            ),
                            _kv('Java / Kotlin 堆', _formatMb(dalvikPssKb)),
                            _kv('Native / Flutter 堆', _formatMb(nativePssKb)),
                            _kv('图形缓冲 (Graphics)', _formatMb(graphicsKb)),
                            _kv('代码及其他', _formatMb(otherPssKb)),
                            _kv(
                              '活跃线程数',
                              threadCount > 0 ? '$threadCount' : '—',
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '当前数值为打开监控页时的前台占用（含界面引擎）。返回退出或划走主界面卡片后，界面引擎随主界面销毁释放，纯后台守护内存会明显下降；按 Home 暂切后台时会保留界面缓存以便快速恢复。关闭常驻守护后平时 0 MB 后台驻留，由系统闹钟到点唤醒。',
                              style: small,
                            ),
                          ],
                        ),
                        _card(
                          key: const Key('resource-power-card'),
                          title: '电量、CPU 与系统省电策略',
                          icon: Icons.battery_charging_full_outlined,
                          children: [
                            _kv(
                              '进程累计 CPU 耗时',
                              hasData ? _formatCpu(cpuMs, uptimeMs) : '—',
                            ),
                            _kv('本次进程已运行', _formatDuration(uptimeMs)),
                            _kv('系统待机限权分组', standbyBucket),
                            _kv(
                              '电池优化策略',
                              ignoringBattery
                                  ? '无限制（已加白名单）'
                                  : '受系统优化限制（建议设为无限制）',
                              valueColor: ignoringBattery
                                  ? const Color(0xFF2E9F6B)
                                  : const Color(0xFFD97706),
                            ),
                            _kv('系统省电模式', powerSaveMode ? '已开启' : '未开启'),
                            _kv(
                              '当前设备电量',
                              batteryLevel >= 0
                                  ? '$batteryLevel%${batteryCharging ? '（充电中）' : ''}'
                                  : '—',
                            ),
                            _kv('系统闹钟音量', '$alarmVolume'),
                            _kv('系统勿扰状态', app.desktop.dndSummary),
                            const SizedBox(height: 6),
                            Text(
                              '注：CPU 耗时为本次进程启动后的累计值（含界面渲染与密码加解密）。受 Android 系统沙箱限制，第三方应用无法直接读取系统级「24 小时精确 mAh 耗电量」，可通过下方按钮直达系统应用信息页核查。',
                              style: small,
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                OutlinedButton.icon(
                                  key: const Key('resource-open-system-battery'),
                                  onPressed: busy
                                      ? null
                                      : () => _run(app.desktop.appSettings),
                                  icon: const Icon(Icons.open_in_new, size: 16),
                                  label: const Text('打开系统应用耗电详情'),
                                ),
                                if (!ignoringBattery)
                                  OutlinedButton(
                                    onPressed: busy
                                        ? null
                                        : () => _run(
                                            app
                                                .desktop
                                                .batteryOptimizationSettings,
                                          ),
                                    child: const Text('设为电池无限制'),
                                  ),
                              ],
                            ),
                          ],
                        ),
                        if (capturedAt > 0)
                          Align(
                            alignment: Alignment.centerRight,
                            child: Text(
                              '采样时间：${_formatTime(capturedAt)}（仅打开或手动刷新时采样，平时 0 轮询）',
                              style: small,
                            ),
                          ),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}
