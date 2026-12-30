import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest.dart' as timezone_data;
import 'package:xingji/core/app_controller.dart';
import 'package:xingji/core/local_store.dart';
import 'package:xingji/core/models.dart';
import 'package:xingji/core/vault_crypto.dart';
import 'package:xingji/platform/desktop_service.dart';
import 'package:xingji/platform/device_services.dart';
import 'package:xingji/ui/dialogs.dart';
import 'package:xingji/ui/mobile_workspace.dart';
import 'package:xingji/ui/onboarding.dart';
import 'package:xingji/ui/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  timezone_data.initializeTimeZones();
  late LocalStore store;
  late AppController app;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() async {
    store = LocalStore(':memory:');
    app = AppController(
      store,
      await VaultCrypto.initialize(),
      'isolated-mobile',
    );
    messenger.setMockMethodCallHandler(
      DeviceServices.channel,
      (call) async => switch (call.method) {
        'acquireSync' => true,
        _ => null,
      },
    );
    messenger.setMockMethodCallHandler(
      DesktopService.channel,
      (call) async => switch (call.method) {
        'initialize' => {
          'allowed': true,
          'hotkey': false,
          'activation': '',
          'exact': false,
        },
        'notificationState' => {
          'allowed': true,
          'exact': false,
          'scheduled': 0,
          'delivered': <String>[],
        },
        _ => null,
      },
    );
    await app.initialize();
    await app.create('mobile-synthetic-passphrase', trust: false);
    app.recoveryCode = null;
  });
  tearDown(() async {
    DeviceServices.debugMobileOverride = null;
    if (app.unlocked) await app.lock();
    app.dispose();
    store.close();
    messenger.setMockMethodCallHandler(DesktopService.channel, null);
    messenger.setMockMethodCallHandler(DeviceServices.channel, null);
  });
  Future<void> mount(WidgetTester tester, {double width = 360}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 780);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      AnimatedBuilder(
        animation: app,
        builder: (context, _) => MaterialApp(
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: xingjiTheme(dark: app.darkMode),
          home: app.unlocked ? MobileWorkspace(app: app) : VaultGate(app: app),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    var finished = false;
    app.lock().then((_) => finished = true);
    for (var i = 0; i < 100 && !finished; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(finished, true);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }

  testWidgets('手机 360 宽新建、键盘避让、保存返回及返回键保存', (tester) async {
    await mount(tester);
    await tester.tap(find.text('新建备忘录'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('memo-title')), '手机保存测试');
    await tester.enterText(find.byKey(const Key('memo-body')), '正文在系统返回时也会保存');
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const Key('save-and-return')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('new-memo-reminder-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('prompt-save-without-reminder')));
    await tester.pumpAndSettle();
    expect(find.text('已保存'), findsOneWidget);
    final memo = app.memos.single;
    expect(memo.body, '正文在系统返回时也会保存');
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.tap(find.byKey(const Key('mobile-memos')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('mobile-row-${memo.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-memo')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('memo-title')), '系统返回保存');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(app.selectedId, isNull);
    expect(app.memos.single.title, '系统返回保存');
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('日期导航与详情返回在窄屏保留完成日期筛选', (tester) async {
    final memo = Memo(
      title: '昨天完成的归档',
      status: 'done',
      completedAt: DateTime.now().subtract(const Duration(days: 1)),
    );
    await app.save(memo);
    app.select(null);
    await mount(tester, width: 320);
    await tester.tap(find.byKey(const Key('mobile-dates')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('date-previous')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('date-basis-completed')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('dated-row-${memo.id}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('back-to-dates')), findsOneWidget);
    await tester.tap(find.byKey(const Key('mobile-back')));
    await tester.pumpAndSettle();
    expect(app.dateBasis, 'completed');
    expect(find.byKey(ValueKey('dated-row-${memo.id}')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('320 宽历史预览取消不恢复，确认恢复且能找回恢复前版本', (tester) async {
    final memo = Memo(title: '旧标题', body: '这是完整旧正文', tags: ['工作']);
    await app.save(memo);
    app.saveVersion(memo.id);
    await app.save(memo.edit({'title': '新标题', 'body': '最新正文'}));
    app.saveVersion(memo.id);
    await mount(tester, width: 320);
    await tester.tap(find.byTooltip('修改历史'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预览与恢复').last);
    await tester.pumpAndSettle();
    expect(find.text('版本预览'), findsOneWidget);
    expect(find.text('这是完整旧正文'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(app.memos.single.title, '新标题');
    await tester.tap(find.text('预览与恢复').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复此版本'));
    await tester.pumpAndSettle();
    expect(app.memos.single.title, '旧标题');
    expect(
      store
          .history(memo.id)
          .map(app.crypto.decrypt)
          .any((m) => m.body == '最新正文'),
      true,
    );
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('手机回收站永久删除取消保留、确认入持久同步队列', (tester) async {
    final memo = Memo(title: '待清理的手机测试', deletedAt: DateTime.now());
    await app.save(memo);
    app.select(null);
    await mount(tester);
    await tester.tap(find.byKey(const Key('mobile-memos')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('memo-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-option-trash')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('mobile-row-${memo.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('purge-memo')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(store.get(memo.id), isNotNull);
    await tester.tap(find.byKey(const Key('purge-memo')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-purge')));
    await tester.pumpAndSettle();
    expect(store.get(memo.id), isNull);
    expect(store.pendingPurgeCount, 1);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('手机首页将当天事项放在首屏，保存提示不占据大块空间', (tester) async {
    final memo = Memo(
      title: '首屏事项',
      dueAt: DateTime.now().add(const Duration(minutes: 10)),
    );
    await app.save(memo);
    app.select(null);
    await mount(tester);
    final row = find.byKey(ValueKey('agenda-row-${memo.id}'));
    expect(row, findsOneWidget);
    expect(tester.getTopLeft(row).dy, lessThan(360));
    expect(find.text('查看今天的待办，或记下新的安排。'), findsNothing);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('Android 默认开启闹铃与夜间勿扰，编辑夜间事项给出顺延提示并支持单条突破', (tester) async {
    DeviceServices.debugMobileOverride = true;
    addTearDown(() => DeviceServices.debugMobileOverride = null);
    messenger.setMockMethodCallHandler(
      DeviceServices.channel,
      (call) async => switch (call.method) {
        'acquireSync' => true,
        'releaseSync' => null,
        _ => null,
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(DeviceServices.channel, null),
    );
    expect(app.alarmReminders, true);
    expect(app.desktop.alarmMode, true);
    expect(app.quiet, true);

    final tomorrow = DateTime.now().add(const Duration(days: 1));
    final nightDue = DateTime(
      tomorrow.year,
      tomorrow.month,
      tomorrow.day,
      23,
      15,
    ).toUtc();
    final memo = Memo(title: '夜间测试事项', dueAt: nightDue);
    await app.save(memo);
    app.select(null);
    await mount(tester, width: 360);
    await tester.tap(find.byKey(const Key('mobile-memos')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('mobile-row-${memo.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-memo')));
    await tester.pumpAndSettle();

    final notice = find.byKey(const Key('memo-quiet-hours-notice'));
    await tester.ensureVisible(notice);
    await tester.pumpAndSettle();
    expect(notice, findsOneWidget);

    final forceToggle = find.byKey(const Key('memo-force-alarm'));
    await tester.ensureVisible(forceToggle);
    await tester.pumpAndSettle();
    await tester.tap(forceToggle);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('memo-quiet-hours-notice')), findsNothing);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('手机设置和连接弹窗适配 320 宽与软键盘', (tester) async {
    await mount(tester, width: 320);
    await tester.tap(find.byKey(const Key('mobile-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('配置连接'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pumpAndSettle();
    expect(find.byType(ConnectionDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('取消'));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('配置连接'), findsNothing);
    await app.toggleTheme();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('30 秒原生闹铃测试展示排程、响铃、勿扰静默与诊断复制', (tester) async {
    var requested = 0;
    String? copied;
    final testAt = DateTime.now()
        .add(const Duration(seconds: 30))
        .millisecondsSinceEpoch;
    Map<String, Object> receipt = {};
    final report = jsonEncode({
      'events': List.generate(10, (i) => {'stage': 'fixture', 'time': i}),
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    messenger.setMockMethodCallHandler(DesktopService.channel, (call) async {
      if (call.method == 'scheduleTimedTest') {
        requested++;
        receipt = {
          'at': testAt,
          'stage': 'schedule_submitted',
          'mode': 'alarm_clock',
        };
      }
      if (call.method == 'reminderDiagnostics') return report;
      if (call.method == 'notificationState') {
        return {
          'allowed': true,
          'notificationsAllowed': true,
          'alarmChannelAllowed': true,
          'exact': true,
          'fullScreen': true,
          'scheduled': 1,
          'delivered': <String>[],
          'timedTest': receipt,
        };
      }
      return null;
    });
    await mount(tester, width: 320);
    await tester.tap(find.byKey(const Key('mobile-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('数据库与同步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('系统提醒'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('30 秒后闹铃测试'), 300);
    await tester.pumpAndSettle();
    await tester.tap(find.text('30 秒后闹铃测试'));
    await tester.pumpAndSettle();
    expect(requested, 1);
    expect(find.textContaining('响铃：等待'), findsOneWidget);

    receipt = {
      ...receipt,
      'receivedAt': testAt,
      'foregroundAt': testAt + 120,
      'startedAt': testAt + 200,
      'stage': 'playback_started',
    };
    await app.desktop.refreshState();
    await tester.pumpAndSettle();
    expect(find.textContaining('响铃：已开始（偏差 0.2 秒）'), findsOneWidget);

    receipt = {
      'at': testAt,
      'mode': 'alarm_clock',
      'receivedAt': testAt,
      'dndSkipped': true,
      'stage': 'dnd_total_silence',
    };
    await app.desktop.refreshState();
    await tester.pumpAndSettle();
    expect(find.textContaining('系统完全静音勿扰：已静默留痕'), findsOneWidget);

    final advanced = find.byKey(const Key('advanced-diagnostics'));
    await tester.scrollUntilVisible(advanced, 300);
    await tester.pumpAndSettle();
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    final copy = find.byKey(const Key('copy-reminder-diagnostics'));
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(copied, report);
    expect((jsonDecode(copied!) as Map)['events'], hasLength(10));
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await finish(tester);
  });

  testWidgets('后台守护体检卡片展示全屏/电池/厂商引导，并在回到前台自动刷新', (tester) async {
    DeviceServices.debugMobileOverride = true;
    addTearDown(() => DeviceServices.debugMobileOverride = null);
    var batteryOptimized = true;
    var exact = false;
    var fullScreen = false;
    var batteryCalls = 0;
    var fullScreenCalls = 0;
    var oemCalls = 0;
    var stateCalls = 0;
    final restoreMs = DateTime(2026, 12, 30, 8, 15).millisecondsSinceEpoch;
    final nextMs = DateTime(2026, 12, 30, 18, 0).millisecondsSinceEpoch;
    messenger.setMockMethodCallHandler(DesktopService.channel, (call) async {
      switch (call.method) {
        case 'batteryOptimizationSettings':
          batteryCalls++;
          return 'request_ignore';
        case 'fullScreenSettings':
          fullScreenCalls++;
          return null;
        case 'oemAutostartSettings':
          oemCalls++;
          return 'miui_autostart';
        case 'notificationState':
          stateCalls++;
          return {
            'allowed': true,
            'notificationsAllowed': true,
            'alarmChannelAllowed': true,
            'exact': exact,
            'fullScreen': fullScreen,
            'interruptionFilter': 2,
            'alarmVolume': 5,
            'batteryOptimized': batteryOptimized,
            'manufacturer': 'Xiaomi',
            'scheduled': 3,
            'nextAt': nextMs,
            'lastRestoreAt': restoreMs,
            'lastRestoreAction': 'BOOT_COMPLETED',
            'delivered': <String>[],
          };
        default:
          return null;
      }
    });
    await app.desktop.refreshState();
    await mount(tester, width: 320);
    await tester.tap(find.byKey(const Key('mobile-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('数据库与同步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('系统提醒'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('mobile-background-guard-card')), findsOneWidget);
    expect(find.textContaining('后台闹钟未就绪'), findsOneWidget);
    expect(find.textContaining('最近开机恢复'), findsOneWidget);
    expect(find.text('小米 / 红米（澎湃 OS / MIUI） 后台保护'), findsOneWidget);
    expect(find.textContaining('锁屏显示'), findsOneWidget);
    expect(find.byKey(const Key('guard-system-dnd-info')), findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const Key('guard-fix-fullscreen')), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('guard-fix-fullscreen')));
    await tester.pumpAndSettle();
    expect(fullScreenCalls, 1);

    await tester.scrollUntilVisible(find.byKey(const Key('guard-fix-battery')), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('guard-fix-battery')));
    await tester.pumpAndSettle();
    expect(batteryCalls, 1);

    await tester.scrollUntilVisible(find.byKey(const Key('guard-open-oem')), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('guard-open-oem')));
    await tester.pumpAndSettle();
    expect(oemCalls, 1);

    // Simulate user returning from Android system settings after granting permissions.
    final beforeResume = stateCalls;
    exact = true;
    fullScreen = true;
    batteryOptimized = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(stateCalls, greaterThan(beforeResume));
    expect(find.text('后台闹钟守护就绪 · 3 项待提醒'), findsOneWidget);
    expect(find.byKey(const Key('guard-fix-battery')), findsNothing);
    expect(find.byKey(const Key('guard-fix-exact')), findsNothing);
    expect(find.byKey(const Key('guard-fix-fullscreen')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await finish(tester);
  });

  test('oemGuideFor 正确识别主流国产与三星厂商，未知设备安全回退通用提示', () {
    expect(DesktopService.oemGuideFor('Xiaomi').vendorKey, 'xiaomi');
    expect(DesktopService.oemGuideFor('Xiaomi').tip, contains('锁屏显示'));
    expect(DesktopService.oemGuideFor('Redmi').vendorKey, 'xiaomi');
    expect(DesktopService.oemGuideFor('HUAWEI').vendorKey, 'huawei');
    expect(DesktopService.oemGuideFor('HONOR').vendorKey, 'honor');
    expect(DesktopService.oemGuideFor('OnePlus').vendorKey, 'oppo');
    expect(DesktopService.oemGuideFor('iQOO').vendorKey, 'vivo');
    expect(DesktopService.oemGuideFor('samsung').vendorKey, 'samsung');
    expect(DesktopService.oemGuideFor('Google').vendorKey, 'generic');
    expect(DesktopService.oemGuideFor('').vendorKey, 'generic');
  });

  testWidgets('可选极轻后台常驻守护服务默认关闭，开关可启停并展示单实例计数与资源监控页', (tester) async {
    final setCalls = <bool>[];
    var channelCalls = 0;
    var snapshotCalls = 0;
    var appSettingsCalls = 0;
    var guardRunning = false;
    var guardError = '';
    var guardThrottled = false;
    var guardDuplicates = 0;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    Map<String, Object> statePayload() => {
      'allowed': true,
      'notificationsAllowed': true,
      'alarmChannelAllowed': true,
      'exact': true,
      'fullScreen': true,
      'batteryOptimized': false,
      'manufacturer': 'Xiaomi',
      'scheduled': 2,
      'guardEnabled': app.androidGuardService,
      'guardRunning': guardRunning,
      'guardThrottled': guardThrottled,
      'guardDuplicatesPrevented': guardDuplicates,
      'guardStartedAt': guardRunning ? nowMs - 65000 : 0,
      'guardLastError': guardError,
      'delivered': <String>[],
    };
    Map<String, Object> snapshotPayload() => {
      'capturedAt': nowMs,
      'pid': 14280,
      'processCount': 1,
      'processes': [
        {
          'pid': 14280,
          'name': 'app.xingji.memo',
          'importance': '前台运行',
          'importanceCode': 100,
          'isSelf': true,
          'pssKb': 65536,
          'threads': 24,
        },
      ],
      'components': [
        {
          'id': 'guard_service',
          'name': '后台常驻守护服务',
          'className': 'ReminderGuardService',
          'active': guardRunning,
          'status': guardRunning ? '运行中（单实例）' : '已关闭',
        },
        {
          'id': 'alarm_service',
          'name': '闹铃播放服务',
          'className': 'AlarmPlaybackService',
          'active': false,
          'status': '空闲（仅到点拉起）',
        },
      ],
      'guardEnabled': app.androidGuardService,
      'guardRunning': guardRunning,
      'guardState': guardRunning ? 'running' : 'stopped',
      'guardStartedAt': guardRunning ? nowMs - 65000 : 0,
      'guardDuplicatesPrevented': guardDuplicates,
      'guardThrottled': guardThrottled,
      'guardLastError': guardError,
      'scheduledCount': 2,
      'nextReminderAt': nowMs + 600000,
      'totalPssKb': 65536,
      'dalvikPssKb': 12288,
      'nativePssKb': 30720,
      'graphicsKb': 10240,
      'otherPssKb': 12288,
      'vmRssKb': 73728,
      'threadCount': 24,
      'cpuElapsedMs': 420,
      'processUptimeMs': 65000,
      'ignoringBatteryOptimizations': true,
      'powerSaveMode': false,
      'batteryLevel': 84,
      'batteryCharging': false,
      'standbyBucketCode': 10,
      'standbyBucket': '活跃（无限制）',
      'interruptionFilter': 1,
      'alarmVolume': 6,
    };
    messenger.setMockMethodCallHandler(DesktopService.channel, (call) async {
      switch (call.method) {
        case 'guardServiceSet':
          final enabled = (call.arguments as Map)['enabled'] == true;
          setCalls.add(enabled);
          if (enabled && guardRunning) guardDuplicates++;
          guardRunning = enabled && guardError.isEmpty;
          return statePayload();
        case 'guardChannelSettings':
          channelCalls++;
          return null;
        case 'resourceSnapshot':
          snapshotCalls++;
          return snapshotPayload();
        case 'appSettings':
          appSettingsCalls++;
          return null;
        case 'notificationState':
          return statePayload();
        default:
          return null;
      }
    });
    expect(app.androidGuardService, false);
    await app.desktop.refreshState();
    await mount(tester, width: 320);
    await tester.tap(find.byKey(const Key('mobile-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('数据库与同步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('系统提醒'));
    await tester.pumpAndSettle();

    final toggle = find.byKey(const Key('setting-android-guard-service'));
    await tester.scrollUntilVisible(toggle, 200);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('android-guard-service-status')), findsNothing);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(app.androidGuardService, true);
    expect(setCalls, [true]);
    expect(find.textContaining('常驻守护运行中'), findsOneWidget);

    final channelBtn = find.byKey(const Key('guard-channel-settings'));
    await tester.scrollUntilVisible(channelBtn, 200);
    await tester.pumpAndSettle();
    await tester.tap(channelBtn);
    await tester.pumpAndSettle();
    expect(channelCalls, 1);

    // Open Resource Monitor page and verify process / memory / power / duplicate-prevention display.
    final openMonitor = find.byKey(const Key('open-resource-monitor'));
    await tester.scrollUntilVisible(openMonitor, 200);
    await tester.pumpAndSettle();
    await tester.tap(openMonitor);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('resource-monitor-page')), findsOneWidget);
    expect(snapshotCalls, 1);
    // Clicking start while already running exercises singleton reuse count (exactly +1, not double-fired).
    await tester.tap(find.byKey(const Key('resource-guard-start')));
    await tester.pumpAndSettle();
    expect(guardDuplicates, 1);
    expect(setCalls, [true, true]);
    expect(find.textContaining('已拦截重复启动'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const Key('resource-processes-card')),
      250,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('共 1 个进程'), findsOneWidget);
    expect(find.textContaining('14280'), findsWidgets);

    await tester.scrollUntilVisible(
      find.byKey(const Key('resource-memory-card')),
      250,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('64.0 MB'), findsWidgets);

    // System battery details shortcut & power card verification.
    final sysBattery = find.byKey(const Key('resource-open-system-battery'));
    await tester.scrollUntilVisible(sysBattery, 300);
    await tester.pumpAndSettle();
    expect(find.textContaining('活跃（无限制）'), findsOneWidget);
    expect(find.textContaining('84%'), findsOneWidget);
    await tester.tap(sysBattery);
    await tester.pumpAndSettle();
    expect(appSettingsCalls, 1);

    // Refresh button re-samples snapshot, and returning from system settings auto-refreshes.
    final beforeRefresh = snapshotCalls;
    await tester.tap(find.byKey(const Key('resource-refresh-button')));
    await tester.pumpAndSettle();
    expect(snapshotCalls, greaterThan(beforeRefresh));
    final beforeResume = snapshotCalls;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(snapshotCalls, greaterThan(beforeResume));

    // Pop back to settings and verify throttled/error state & stop toggle.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    guardRunning = false;
    guardThrottled = true;
    guardError = 'restart_throttled';
    await app.desktop.refreshState();
    await tester.pumpAndSettle();
    expect(find.textContaining('自动熔断停服'), findsOneWidget);
    final retryBtn = find.byKey(const Key('guard-restart-service'));
    expect(retryBtn, findsOneWidget);
    guardError = '';
    guardThrottled = false;
    await tester.scrollUntilVisible(retryBtn, 200);
    await tester.pumpAndSettle();
    await tester.tap(retryBtn);
    await tester.pumpAndSettle();
    expect(find.textContaining('常驻守护运行中'), findsOneWidget);

    await tester.scrollUntilVisible(toggle, -200);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(app.androidGuardService, false);
    expect(find.byKey(const Key('android-guard-service-status')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await finish(tester);
  });
}
