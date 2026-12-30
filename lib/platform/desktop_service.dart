import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';

import '../core/local_store.dart';
import '../core/models.dart';
import 'device_services.dart';

class DesktopService {
  DesktopService(this.store, this.onState);
  final LocalStore store;
  final void Function() onState;
  static const channel = MethodChannel('xingji/desktop');
  void Function(String)? onEvent;
  bool ready = false, allowed = false, hotkey = false;
  bool windowMaximized = false;
  bool windowActive = true;
  // xingji_reminder.exe background service (Windows only).
  bool daemonInstalled = false, daemonActive = false;
  bool _daemonPaused = false;
  int daemonPid = 0, daemonMemoryBytes = 0, daemonScheduled = 0;
  String daemonDir = '';
  bool get daemonEnabled =>
      !DeviceServices.mobile &&
      Platform.isWindows &&
      store.getMeta('reminder_daemon') != 'false';
  bool exact = true;
  bool fullScreen = true;
  int alarmVolume = 0;
  int interruptionFilter = 1;
  bool notificationsAllowed = false, alarmChannelAllowed = true;
  bool alarmChannelHighPriority = true;
  bool batteryOptimized = false;
  String manufacturer = '';
  int scheduledCount = 0;
  DateTime? lastRestoreAt;
  String lastRestoreAction = '';
  bool guardRunning = false;
  String guardState = 'stopped';
  bool guardThrottled = false;
  int guardDuplicatesPrevented = 0;
  DateTime? guardStartedAt;
  String guardLastError = '';
  bool get guardServiceEnabled =>
      DeviceServices.mobile && store.getMeta('android_guard_service') == 'true';
  int registrationFailures = 0;
  int inexactSchedules = 0;
  DateTime? nextReminderAt;
  Map<String, dynamic> timedTest = {};
  Map<String, dynamic> resourceSnapshot = {};
  bool get alarmMode =>
      DeviceServices.mobile && store.getMeta('alarm_reminders') != 'false';
  // Alarm readiness also matters when only per-memo force alarms exist.
  bool get alarmNeeded =>
      alarmMode || store.getMeta('force_alarm_items') == 'true';
  String get dndSummary => switch (interruptionFilter) {
    3 => '系统当前为「完全静音勿扰」，到点将静默留痕不发声',
    2 => '系统已开启「勿扰模式」，到点是否发声与振动遵循手机系统闹钟规则',
    4 => '系统当前为「仅闹钟打扰」，到点正常响闹钟',
    _ => '未开启系统勿扰；普通静音/振动模式下按系统闹钟规则响铃',
  };
  String status = '正在检查系统通知';
  String initialActivation = '';
  String _fingerprint = '';
  Future<void> _queue = Future.value();
  Future<void> waitForPending() => _queue;

  bool? _clipboardHasImage;

  Future<bool> hasClipboardImage() async {
    final cached = _clipboardHasImage;
    if (cached == true) return true;
    try {
      // A quick copy and paste can precede WM_CLIPBOARDUPDATE. Check formats
      // before handing a previously empty clipboard back to the text field.
      final status = await channel.invokeMapMethod<String, bool>(
        'clipboardImageStatus',
      );
      final available = status?['hasImage'] == true;
      if (_clipboardHasImage == cached) {
        _clipboardHasImage = status?['listening'] == true ? available : null;
      }
      return _clipboardHasImage ?? available;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> initialize() async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'clipboardImageChanged' &&
          defaultTargetPlatform == TargetPlatform.windows) {
        _clipboardHasImage = call.arguments as bool;
      } else if (call.method == 'windowState' &&
          call.arguments is Map<Object?, Object?>) {
        final state = call.arguments as Map<Object?, Object?>;
        windowMaximized = state['maximized'] == true;
        windowActive = state['active'] != false;
        onState();
      } else if (call.method == 'guardStateChanged' &&
          call.arguments is Map<Object?, Object?>) {
        final state = Map<String, dynamic>.from(
          call.arguments as Map<Object?, Object?>,
        );
        _readState(state);
        _updateStatus(state);
        onState();
      } else if (call.method == 'event') {
        onEvent?.call(call.arguments as String);
      }
    });
    if (defaultTargetPlatform == TargetPlatform.windows) {
      await hasClipboardImage();
    }
    try {
      final result = (await channel.invokeMapMethod<String, dynamic>(
        'initialize',
        {'daemon': daemonEnabled, 'guard': guardServiceEnabled},
      ))!;
      _readState(result);
      hotkey = result['hotkey'] == true;
      windowMaximized = result['maximized'] == true;
      windowActive = result['active'] != false;
      initialActivation = result['activation'] as String? ?? '';
      ready = true;
      _updateStatus(result);
    } on PlatformException catch (e) {
      ready = false;
      status = e.details == -2147024891
          ? '提醒未就绪：无权登记系统提醒，请从正式安装目录启动（见安装说明）'
          : '提醒未就绪：${e.message ?? '系统初始化失败'}';
    } catch (_) {
      ready = false;
      status = '系统提醒未就绪，请在设置中重试';
    }
    onState();
  }

  static String xmlEscape(String text) =>
      const HtmlEscape(HtmlEscapeMode.element)
          .convert(text)
          .replaceAll('"', '&quot;')
          .replaceAll("'", '&apos;');

  static String toastXml({
    required String title,
    required String body,
    String uri = 'xingji://open',
    bool actions = false,
  }) {
    final parsed = Uri.parse(uri);
    String action(String name, [int? minutes]) => xmlEscape(
      parsed
          .replace(
            host: name,
            queryParameters: {
              ...parsed.queryParameters,
              if (minutes != null) 'minutes': '$minutes',
            },
          )
          .toString(),
    );
    return '<toast activationType="protocol" launch="${xmlEscape(uri)}"><visual><binding template="ToastGeneric">'
        '<text>${xmlEscape(title)}</text><text>${xmlEscape(body)}</text></binding></visual>'
        '${actions ? '<actions><action content="完成本次" activationType="protocol" arguments="${action("complete")}"/>'
                  '<action content="稍后 10 分钟" activationType="protocol" arguments="${action("snooze", 10)}"/></actions>' : ''}'
        '<audio src="ms-winsoundevent:Notification.Reminder"/></toast>';
  }

  Future<void> test({bool alarm = false}) async {
    if (!ready) await initialize();
    await channel.invokeMethod('showNotification', {
      'id': 'test',
      'alarm': alarm,
      'title': alarm ? '星记 · 闹铃测试' : '星记 · 提醒测试',
      'body': '看到这条通知，说明系统通知已送达。',
      'uri': 'xingji://open',
      'xml': toastXml(title: '星记 · 提醒测试', body: '看到这条通知，说明系统通知已送达。'),
    });
    await refreshState();
  }

  Future<void> refreshState() async {
    try {
      final result = (await channel.invokeMapMethod<String, dynamic>(
        'notificationState',
      ))!;
      _readState(result);
      _updateStatus(result);
    } catch (_) {
      status = '无法读取提醒状态，请重试';
    }
    onState();
  }

  Future<Map<String, dynamic>> fetchResourceSnapshot() async {
    final result = Map<String, dynamic>.from(
      await channel.invokeMapMethod<String, dynamic>('resourceSnapshot') ?? {},
    );
    resourceSnapshot = result;
    if (result.containsKey('guardRunning')) {
      guardRunning = result['guardRunning'] == true;
    }
    if (result.containsKey('guardState')) {
      guardState = result['guardState'] as String? ?? guardState;
    }
    if (result.containsKey('guardThrottled')) {
      guardThrottled = result['guardThrottled'] == true;
    }
    if (result.containsKey('guardDuplicatesPrevented')) {
      guardDuplicatesPrevented =
          (result['guardDuplicatesPrevented'] as num?)?.toInt() ??
          guardDuplicatesPrevented;
    }
    if (result.containsKey('guardLastError')) {
      guardLastError = result['guardLastError'] as String? ?? '';
    }
    final startedAt = (result['guardStartedAt'] as num?)?.toInt() ?? 0;
    guardStartedAt = startedAt > 0
        ? DateTime.fromMillisecondsSinceEpoch(startedAt)
        : null;
    if (result.containsKey('interruptionFilter')) {
      interruptionFilter =
          (result['interruptionFilter'] as num?)?.toInt() ?? interruptionFilter;
    }
    if (result.containsKey('alarmVolume')) {
      alarmVolume = (result['alarmVolume'] as num?)?.toInt() ?? alarmVolume;
    }
    onState();
    return result;
  }

  void _readState(Map<String, dynamic> result) {
    allowed = result['allowed'] == true;
    notificationsAllowed =
        result['notificationsAllowed'] == true ||
        !result.containsKey('notificationsAllowed') && allowed;
    exact = result['exact'] != false;
    fullScreen = result['fullScreen'] != false;
    alarmChannelAllowed = result['alarmChannelAllowed'] != false;
    alarmChannelHighPriority = result['alarmChannelHighPriority'] != false;
    alarmVolume = (result['alarmVolume'] as num?)?.toInt() ?? 0;
    interruptionFilter = (result['interruptionFilter'] as num?)?.toInt() ?? 1;
    registrationFailures =
        (result['registrationFailures'] as num?)?.toInt() ?? 0;
    inexactSchedules = (result['inexactSchedules'] as num?)?.toInt() ?? 0;
    manufacturer = result['manufacturer'] as String? ?? '';
    batteryOptimized = result['batteryOptimized'] == true;
    scheduledCount = (result['scheduled'] as num?)?.toInt() ?? 0;
    final restoreAt = (result['lastRestoreAt'] as num?)?.toInt() ?? 0;
    lastRestoreAt = restoreAt > 0
        ? DateTime.fromMillisecondsSinceEpoch(restoreAt)
        : null;
    lastRestoreAction = result['lastRestoreAction'] as String? ?? '';
    guardRunning = result['guardRunning'] == true;
    guardState =
        result['guardState'] as String? ??
        (guardRunning ? 'running' : 'stopped');
    guardThrottled = result['guardThrottled'] == true;
    guardDuplicatesPrevented =
        (result['guardDuplicatesPrevented'] as num?)?.toInt() ?? 0;
    final guardStarted = (result['guardStartedAt'] as num?)?.toInt() ?? 0;
    guardStartedAt = guardStarted > 0
        ? DateTime.fromMillisecondsSinceEpoch(guardStarted)
        : null;
    guardLastError = result['guardLastError'] as String? ?? '';
    final at = (result['nextAt'] as num?)?.toInt() ?? 0;
    nextReminderAt = at > 0 ? DateTime.fromMillisecondsSinceEpoch(at) : null;
    timedTest = Map<String, dynamic>.from(result['timedTest'] as Map? ?? {});
  }

  void _updateStatus(Map<String, dynamic> result) {
    if (DeviceServices.mobile) {
      final reasons = <String>[
        if (store.getMeta('notifications') == 'false') '本机提醒已暂停',
        if (!notificationsAllowed) '系统通知已关闭',
        if (alarmNeeded && !alarmChannelAllowed) '闹铃通知渠道已关闭',
        if (alarmNeeded && alarmChannelAllowed && !alarmChannelHighPriority)
          '闹铃渠道未设为高优先级',
        if (!alarmMode && !allowed) '普通提醒渠道已关闭',
        if (!exact) '未允许准时提醒',
        if (alarmNeeded && alarmVolume == 0) '系统闹钟音量为零',
        if (registrationFailures > 0) '$registrationFailures 项系统登记失败',
        if (exact && inexactSchedules > 0) '$inexactSchedules 项已降级为非精确排程',
      ];
      status = reasons.isNotEmpty
          ? '${alarmNeeded ? '闹铃未就绪' : '提醒未就绪'}：${reasons.join('；')}'
          : '${alarmMode
                ? '亮屏与息屏默认响闹钟（遵循系统静音/勿扰规则）'
                : alarmNeeded
                ? '强提醒事项到点响闹钟，其余事项用普通通知'
                : '系统提醒已就绪'} · ${result['scheduled'] ?? 0} 项本机计划';
    } else {
      status = allowed
          ? daemonActive
                ? '后台提醒服务守护中 · $daemonScheduled 项待发'
                : exact
                ? '系统提醒已就绪 · ${result['scheduled']} 项待发'
                : '非精确提醒 · 请在设置中允许“闹钟和提醒”'
          : '系统通知已关闭，请在系统设置中开启';
    }
  }

  Future<void> scheduleTimedTest() async {
    await channel.invokeMethod('scheduleTimedTest');
    await refreshState();
  }

  Future<void> cancelTimedTest() async {
    await channel.invokeMethod('cancelTimedTest');
    await refreshState();
  }

  Future<String> reminderDiagnostics() async =>
      await channel.invokeMethod<String>('reminderDiagnostics') ?? '';

  Future<void> reconcile(
    List<({Memo memo, CipherRecord packet})> records, {
    required bool enabled,
    required bool showTitles,
    required bool quiet,
    bool force = false,
  }) {
    _queue = _queue
        .then(
          (_) => _reconcile(
            records,
            enabled: enabled,
            showTitles: showTitles,
            quiet: quiet,
            force: force,
          ),
        )
        .catchError((Object _) {
          status = '提醒排程失败，任务已保存，请在设置中重试';
          onState();
        });
    return _queue;
  }

  Future<void> _reconcile(
    List<({Memo memo, CipherRecord packet})> records, {
    required bool enabled,
    required bool showTitles,
    required bool quiet,
    required bool force,
  }) async {
    if (!ready) {
      if (force) await initialize();
      if (!ready) return;
    }
    // Persisted before the fingerprint short-circuit so readiness survives restarts.
    final forceItems =
        DeviceServices.mobile &&
        records.any((r) {
          final m = r.memo;
          return m.forceAlarm && !m.done && !m.deleted && m.dueAt != null;
        });
    store.setMeta('force_alarm_items', forceItems.toString());
    final fingerprint = jsonEncode([
      enabled,
      showTitles,
      quiet,
      alarmMode,
      records.map((e) => e.packet.operationId).toList()..sort(),
    ]);
    if (!force && _fingerprint == fingerprint) return;
    final now = DateTime.now();
    final old = {
      for (final row in store.db.select('SELECT * FROM reminders'))
        row['id'] as String: row,
    };
    final state = (await channel.invokeMapMethod<String, dynamic>(
      'notificationState',
    ))!;
    final delivered = (state['delivered'] as List? ?? [])
        .cast<String>()
        .toSet();
    final snoozed = (state['snoozed'] as List? ?? []).cast<String>().toSet();
    if (daemonEnabled) {
      await refreshDaemon();
      delivered.addAll(_daemonDelivered());
    }
    final next = <Json>[];
    final schedule = <Json>[];
    final overdueIds = <String>{};
    if (enabled) {
      for (final record in records) {
        final memo = record.memo;
        if (memo.done || memo.deleted || memo.dueAt == null) continue;
        // Per-memo force alarms bypass quiet hours and global alarm toggle on Android.
        final forceAlarm = DeviceServices.mobile && memo.forceAlarm;
        final times = memo.snoozedUntil != null
            ? [memo.snoozedUntil!]
            : memo.reminderOffsets
                  .toSet()
                  .map(
                    (offset) => memo.dueAt!.subtract(Duration(minutes: offset)),
                  )
                  .toList();
        final seenFireMillis = <int>{};
        for (var index = 0; index < times.length; index++) {
          var fire = times[index].toLocal();
          if (quiet && !forceAlarm && (fire.hour >= 22 || fire.hour < 8)) {
            fire = DateTime(
              fire.year,
              fire.month,
              fire.day + (fire.hour >= 22 ? 1 : 0),
              8,
            );
          }
          // Deduplicate multiple offsets that collapse onto the same 08:00 post-quiet instant.
          if (!seenFireMillis.add(fire.millisecondsSinceEpoch)) continue;
          final id =
              '${record.packet.operationId.replaceAll('-', '').substring(0, 12)}$index';
          final previous = old[id];
          var handled = previous?['handled'] as int? ?? 0;
          if (fire.isAfter(now)) {
            final uri = Uri(
              scheme: 'xingji',
              host: 'open',
              queryParameters: {
                'id': memo.id,
                'occurrence': memo.occurrence,
                'generation': record.packet.operationId,
              },
            ).toString();
            schedule.add({
              'id': id,
              'at': fire.millisecondsSinceEpoch,
              'record_id': memo.id,
              'occurrence': memo.occurrence,
              'generation': record.packet.operationId,
              'title': showTitles ? memo.title : '星记 · 有一项备忘录到期',
              'body': '打开星记，解锁后查看详情。',
              'uri': uri,
              'actions': true,
              'alarm': alarmMode || forceAlarm,
              'forceAlarm': forceAlarm,
              'xml': toastXml(
                title: showTitles ? memo.title : '星记 · 有一项备忘录到期',
                body: '打开星记，解锁后查看详情。',
                uri: uri,
                actions: true,
              ),
            });
          } else {
            if (delivered.contains(id) || snoozed.contains(id)) handled = 1;
            if (handled == 0 &&
                (previous == null || now.difference(fire).inMinutes >= 5)) {
              overdueIds.add(memo.id);
              handled = 1;
            }
          }
          next.add({
            'id': id,
            'record_id': memo.id,
            'generation': record.packet.operationId,
            'occurrence': memo.occurrence,
            'fire_at': fire.millisecondsSinceEpoch,
            'handled': handled,
          });
        }
      }
    }
    schedule.sort((a, b) => (a['at'] as int).compareTo(b['at'] as int));
    final limit = DeviceServices.mobile ? 480 : 512;
    final bounded = schedule.take(limit).toList();
    final activeIds = next.map((r) => r['id']).toSet();
    if (daemonEnabled) {
      // The daemon becomes the only deliverer once it is confirmed running,
      // otherwise Windows scheduled toasts remain as the fallback.
      final synced = await _daemonCall('daemonSync', {
        'json': daemonSnapshot(
          bounded,
          enabled: enabled,
          showTitles: showTitles,
          now: now,
        ),
        'start': !_daemonPaused,
      });
      _readDaemon(synced);
      daemonScheduled = bounded.length;
    } else {
      daemonActive = false;
    }
    await channel.invokeMethod('replaceSchedules', {
      'alarmMode': enabled && alarmNeeded,
      'items': daemonActive ? <Json>[] : bounded,
      'activeIds': activeIds.toList(),
      'removeIds': old.keys.where((id) => !activeIds.contains(id)).toList(),
    });
    if (overdueIds.isNotEmpty) {
      await channel.invokeMethod('showNotification', {
        'id': 'overdue',
        'title': '星记 · 逾期提醒',
        'body': '有 ${overdueIds.length} 项备忘录需要处理，打开星记查看。',
        'uri': 'xingji://open',
        'xml': toastXml(
          title: '星记 · 逾期提醒',
          body: '有 ${overdueIds.length} 项备忘录需要处理，打开星记查看。',
        ),
      });
    }
    store.transaction(() {
      store.db.execute('DELETE FROM reminders');
      for (final row in next) {
        store.db.execute(
          'INSERT INTO reminders(id,record_id,generation,occurrence,fire_at,handled) VALUES (?,?,?,?,?,?)',
          [
            row['id'],
            row['record_id'],
            row['generation'],
            row['occurrence'],
            row['fire_at'],
            row['handled'],
          ],
        );
      }
    });
    _fingerprint = fingerprint;
    await refreshState();
    if (!enabled) status = '本机提醒已暂停';
    if (schedule.length > limit) status += ' · 仅安排最近 $limit 项，运行时自动补排';
    onState();
  }

  /// Serialised, DPAPI-encrypted by the native runner before touching disk.
  /// Respects the title privacy switch: no memo body is ever included.
  static String daemonSnapshot(
    List<Json> schedule, {
    required bool enabled,
    required bool showTitles,
    DateTime? now,
  }) => jsonEncode({
    'schema_version': 1,
    'generated_at_ms': (now ?? DateTime.now()).millisecondsSinceEpoch,
    'enabled': enabled,
    'show_titles': showTitles,
    'items': [
      for (final s in schedule)
        {
          'id': s['id'],
          'record_id': s['record_id'],
          'occurrence': s['occurrence'],
          'generation': s['generation'],
          'fire_at_ms': s['at'],
          'title': showTitles ? s['title'] : '星记 · 有一项备忘录到期',
          'body': '打开星记，解锁后查看详情。',
          'uri': s['uri'],
          'actions': s['actions'] == true,
        },
    ],
  });

  Future<Map<String, dynamic>> _daemonCall(
    String method, [
    Map<String, dynamic>? args,
  ]) async {
    if (!Platform.isWindows) return {};
    try {
      return Map<String, dynamic>.from(
        await channel.invokeMapMethod<String, dynamic>(method, args) ?? {},
      );
    } catch (_) {
      return {};
    }
  }

  void _readDaemon(Map<String, dynamic> result) {
    daemonInstalled = result['installed'] == true;
    daemonActive = result['running'] == true;
    daemonPid = (result['pid'] as num?)?.toInt() ?? 0;
    daemonMemoryBytes = (result['memoryBytes'] as num?)?.toInt() ?? 0;
    daemonDir = result['dir'] as String? ?? daemonDir;
  }

  Future<void> refreshDaemon() async {
    if (!Platform.isWindows) return;
    _readDaemon(await _daemonCall('daemonStatus'));
  }

  void resumeDaemon() {
    _daemonPaused = false;
  }

  Future<void> startDaemon() async {
    _daemonPaused = false;
    _readDaemon(await _daemonCall('daemonStart'));
    onState();
  }

  Future<void> stopDaemon() async {
    _daemonPaused = true;
    _readDaemon(await _daemonCall('daemonStop'));
    daemonActive = false;
    onState();
  }

  /// Called before the UI exits so reminders keep firing without it.
  Future<void> ensureDaemonOnExit() async {
    if (daemonEnabled && !_daemonPaused) await _daemonCall('daemonStart');
  }

  /// Ids the daemon already toasted (so the app never repeats overdue ones).
  Set<String> _daemonDelivered() {
    if (daemonDir.isEmpty) return {};
    try {
      final file = File(
        '$daemonDir${Platform.pathSeparator}reminder_delivered.json',
      );
      if (!file.existsSync()) return {};
      final decoded = jsonDecode(file.readAsStringSync());
      final ids = decoded is Map ? decoded['ids'] : null;
      return ids is Map ? ids.keys.cast<String>().toSet() : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> show() => channel.invokeMethod('show');
  Future<void> setTheme(bool dark) async {
    try {
      await channel.invokeMethod('theme', {'dark': dark});
    } catch (_) {
      /* Older native runners use their system titlebar theme. */
    }
  }

  Future<void> hide() => channel.invokeMethod('hide');
  Future<void> exit() => channel.invokeMethod('exit');
  Future<void> startWindowDrag() => _invokeWindowControl('windowStartDrag');
  Future<void> minimizeWindow() => _invokeWindowControl('windowMinimize');
  Future<void> toggleMaximizeWindow() =>
      _invokeWindowControl('windowToggleMaximize');
  Future<void> closeWindow() => _invokeWindowControl('windowClose');
  Future<void> _invokeWindowControl(String method) async {
    try {
      await channel.invokeMethod<void>(method);
    } on MissingPluginException {
      // Non-Windows platforms or unit tests without native window handlers.
    } catch (_) {
      // Best-effort native window control.
    }
  }

  Future<void> setStartup(bool enabled) =>
      channel.invokeMethod('startup', {'enabled': enabled});
  Future<void> openNotificationSettings() =>
      channel.invokeMethod('notificationSettings');
  Future<void> requestPermissions() async {
    await channel.invokeMethod('requestNotifications');
    await refreshState();
  }

  Future<void> exactSettings() => channel.invokeMethod('exactSettings');
  Future<void> alarmSoundSettings() =>
      channel.invokeMethod('alarmSoundSettings');
  Future<void> fullScreenSettings() =>
      channel.invokeMethod('fullScreenSettings');
  Future<void> alarmChannelSettings() =>
      channel.invokeMethod('alarmChannelSettings');
  Future<void> appSettings() => channel.invokeMethod('appSettings');
  Future<void> batteryOptimizationSettings() async {
    await channel.invokeMethod('batteryOptimizationSettings');
    await refreshState();
  }

  Future<void> oemAutostartSettings() async {
    await channel.invokeMethod('oemAutostartSettings');
    await refreshState();
  }

  Future<void> setGuardService(bool enabled) async {
    final result = await channel.invokeMapMethod<String, dynamic>(
      'guardServiceSet',
      {'enabled': enabled},
    );
    if (result != null) {
      _readState(result);
      _updateStatus(result);
    } else {
      guardRunning = false;
    }
    onState();
  }

  Future<void> guardChannelSettings() =>
      channel.invokeMethod('guardChannelSettings');

  static ({
    String vendorKey,
    String displayName,
    String buttonLabel,
    String tip,
  })
  oemGuideFor(String manufacturer) {
    final m = manufacturer.trim().toLowerCase();
    if (m.contains('xiaomi') ||
        m.contains('redmi') ||
        m.contains('poco') ||
        m.contains('blackshark')) {
      return (
        vendorKey: 'xiaomi',
        displayName: '小米 / 红米（澎湃 OS / MIUI）',
        buttonLabel: '打开自启动设置',
        tip: '请开启「自启动」、将省电策略设为「无限制」，并在「其他权限」允许「锁屏显示」（锁屏全屏闹铃需要）。',
      );
    }
    if (m.contains('huawei') || m.contains('honor')) {
      return (
        vendorKey: m.contains('honor') ? 'honor' : 'huawei',
        displayName: '华为 / 荣耀',
        buttonLabel: '打开应用启动管理',
        tip: '请在「应用启动管理」中关闭自动管理，手动开启「允许自启动」与「允许后台活动」。',
      );
    }
    if (m.contains('oppo') || m.contains('oneplus') || m.contains('realme')) {
      return (
        vendorKey: 'oppo',
        displayName: 'OPPO / 一加 / 真我',
        buttonLabel: '打开自启动与耗电设置',
        tip: '请开启「允许自启动」与「允许完全后台行为」，并将电池策略设为「不优化」。',
      );
    }
    if (m.contains('vivo') || m.contains('iqoo')) {
      return (
        vendorKey: 'vivo',
        displayName: 'vivo / iQOO',
        buttonLabel: '打开后台高耗电设置',
        tip: '请在「电池 → 后台耗电管理」允许星记后台高耗电，并在权限管理中开启「自启动」。',
      );
    }
    if (m.contains('samsung')) {
      return (
        vendorKey: 'samsung',
        displayName: '三星（One UI）',
        buttonLabel: '打开电池后台设置',
        tip: '请在「电池」中将星记设为「不受限制」，并确保未加入「休眠 / 深度休眠应用」列表。',
      );
    }
    return (
      vendorKey: 'generic',
      displayName: '当前 Android 设备',
      buttonLabel: '打开应用后台设置',
      tip: '请在系统应用信息中允许后台运行、关闭电池优化，并避免在系统设置中「强行停止」星记。',
    );
  }
}
