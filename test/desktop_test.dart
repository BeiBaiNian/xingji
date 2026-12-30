import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest.dart' as timezone_data;
import 'package:xingji/core/app_controller.dart';
import 'package:xingji/core/local_store.dart';
import 'package:xingji/core/models.dart';
import 'package:xingji/core/vault_crypto.dart';
import 'package:xingji/platform/desktop_service.dart';
import 'package:xingji/platform/device_services.dart';
import 'package:xingji/ui/desktop_title_bar.dart';
import 'package:xingji/ui/onboarding.dart';
import 'package:xingji/ui/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  timezone_data.initializeTimeZones();
  late LocalStore store;
  late VaultCrypto crypto;
  late AppController app;
  var shown = 0;
  var replacements = 0;
  var darkTitlebar = false;
  List<String> scheduled = [];
  List<dynamic> scheduledItems = [];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() async {
    store = LocalStore(':memory:');
    crypto = await VaultCrypto.initialize();
    app = AppController(store, crypto, 'isolated-unit-test');
    shown = 0;
    replacements = 0;
    scheduled = [];
    scheduledItems = [];
    messenger.setMockMethodCallHandler(DesktopService.channel, (call) async {
      switch (call.method) {
        case 'initialize':
          return {'allowed': true, 'hotkey': true, 'activation': ''};
        case 'notificationState':
          return {
            'allowed': true,
            'scheduled': scheduled.length,
            'ids': scheduled,
            'delivered': <String>[],
          };
        case 'replaceSchedules':
          replacements++;
          scheduledItems = (call.arguments as Map)['items'] as List;
          scheduled = scheduledItems.map((r) => r['id'] as String).toList();
          return scheduled.length;
        case 'showNotification':
          shown++;
          return null;
        case 'theme':
          darkTitlebar = (call.arguments as Map)['dark'] as bool;
          return null;
        default:
          return null;
      }
    });
    await app.initialize();
    await app.create('unit-desktop-passphrase', trust: false);
    app.recoveryCode = null;
    await app.schedule(force: true);
  });
  tearDown(() async {
    await app.lock();
    app.dispose();
    store.db.close();
    messenger.setMockMethodCallHandler(DesktopService.channel, null);
  });

  test('后台守护快照遵守标题隐私，守护在线时由其唯一投递并剔除已取消提醒', () async {
    String? snapshot;
    var daemonRunning = true;
    messenger.setMockMethodCallHandler(DesktopService.channel, (call) async {
      switch (call.method) {
        case 'initialize':
          return {'allowed': true, 'hotkey': true, 'activation': ''};
        case 'notificationState':
          return {'allowed': true, 'scheduled': 0, 'ids': [], 'delivered': []};
        case 'replaceSchedules':
          scheduledItems = (call.arguments as Map)['items'] as List;
          return 0;
        case 'daemonStatus':
          return {'installed': true, 'running': daemonRunning, 'pid': 42};
        case 'daemonSync':
          snapshot = (call.arguments as Map)['json'] as String;
          return {'installed': true, 'running': daemonRunning, 'pid': 42};
        default:
          return null;
      }
    });
    final memo = Memo(
      title: '机密合同标题',
      body: '机密正文内容',
      dueAt: DateTime.now().toUtc().add(const Duration(hours: 2)),
    );
    await app.save(memo);
    await app.schedule(force: true);
    var data = jsonDecode(snapshot!) as Map<String, dynamic>;
    expect(data['schema_version'], 1);
    expect(data['enabled'], true);
    expect((data['items'] as List).length, 1);
    expect(snapshot, isNot(contains('机密合同标题')));
    expect(snapshot, isNot(contains('机密正文内容')));
    final item = (data['items'] as List).single as Map<String, dynamic>;
    expect(item['title'], '星记 · 有一项备忘录到期');
    expect(item['record_id'], memo.id);
    expect(item['uri'], startsWith('xingji://open?'));
    expect(scheduledItems, isEmpty, reason: '守护在线时不再登记 Windows 计划通知');

    await app.setting('show_titles', true);
    await app.schedule(force: true);
    data = jsonDecode(snapshot!) as Map<String, dynamic>;
    expect(((data['items'] as List).single as Map)['title'], '机密合同标题');
    expect(snapshot, isNot(contains('机密正文内容')));

    await app.toggleDone(memo);
    await app.schedule(force: true);
    data = jsonDecode(snapshot!) as Map<String, dynamic>;
    expect(data['items'], isEmpty);

    daemonRunning = false;
    await app.setting('show_titles', false);
    await app.save(
      Memo(
        title: '回退提醒',
        dueAt: DateTime.now().toUtc().add(const Duration(hours: 3)),
      ),
    );
    await app.schedule(force: true);
    expect(scheduledItems.length, 1, reason: '守护不可用时回退到系统计划通知');
  });

  test('手动停止守护后重排不会秘密拉起服务，重启服务后立即恢复托管', () async {
    var daemonRunning = true;
    bool? lastSyncStart;
    var startCalls = 0;
    messenger.setMockMethodCallHandler(DesktopService.channel, (call) async {
      switch (call.method) {
        case 'initialize':
          return {'allowed': true, 'hotkey': true, 'activation': ''};
        case 'notificationState':
          return {'allowed': true, 'scheduled': 0, 'ids': [], 'delivered': []};
        case 'replaceSchedules':
          scheduledItems = (call.arguments as Map)['items'] as List;
          return 0;
        case 'daemonStart':
          startCalls++;
          daemonRunning = true;
          return {'installed': true, 'running': true, 'pid': 77};
        case 'daemonStop':
          daemonRunning = false;
          return {'installed': true, 'running': false, 'pid': 0};
        case 'daemonSync':
          final args = call.arguments as Map;
          lastSyncStart = args['start'] as bool?;
          if (lastSyncStart == true) daemonRunning = true;
          return {
            'installed': true,
            'running': daemonRunning,
            'pid': daemonRunning ? 77 : 0,
          };
        default:
          return null;
      }
    });
    await app.save(
      Memo(
        title: '守护启停测试',
        dueAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
      ),
    );
    await app.schedule(force: true);
    expect(app.desktop.daemonActive, true);
    expect(scheduledItems, isEmpty);

    await app.desktop.stopDaemon();
    await app.schedule(force: true);
    expect(lastSyncStart, false);
    expect(app.desktop.daemonActive, false);
    expect(scheduledItems, hasLength(1), reason: '手动停止服务后应保持停止并回退系统计划通知');

    await app.desktop.ensureDaemonOnExit();
    expect(startCalls, 0, reason: '本会话手动停止服务后，关闭窗口不偷偷拉起');

    await app.desktop.startDaemon();
    await app.schedule(force: true);
    expect(startCalls, 1);
    expect(lastSyncStart, true);
    expect(app.desktop.daemonActive, true);
    expect(scheduledItems, isEmpty, reason: '重启服务后恢复由守护进程唯一投递');
  });

  test('主题切换保存偏好，并同步原生标题栏；两种配色均保持文字对比度', () async {
    expect(app.darkMode, false);
    await app.toggleTheme();
    expect(store.getMeta('appearance'), 'dark');
    expect(darkTitlebar, true);
    await app.toggleTheme();
    expect(store.getMeta('appearance'), 'light');
    expect(darkTitlebar, false);
    for (final dark in [false, true]) {
      final theme = xingjiTheme(dark: dark);
      final p = theme.extension<XingjiColors>()!;
      double contrast(Color a, Color b) {
        final values = [a.computeLuminance(), b.computeLuminance()]..sort();
        return (values.last + .05) / (values.first + .05);
      }

      expect(contrast(theme.colorScheme.onSurface, p.panel), greaterThan(4.5));
      expect(contrast(p.muted, p.panel), greaterThan(4.5));
    }
  });

  test('提醒只在内容变化时重排，完成撤销；旧通知不能完成新的重复任务', () async {
    final memo = Memo(
      title: '重复提醒',
      dueAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
      recurrence: 'daily',
    );
    await app.save(memo);
    await app.schedule();
    expect(scheduled.length, 1);
    final original = store.get(memo.id)!.packet;
    final calls = replacements;
    await app.schedule();
    expect(replacements, calls);
    final uri = Uri(
      scheme: 'xingji',
      host: 'complete',
      queryParameters: {
        'id': memo.id,
        'occurrence': memo.occurrence,
        'generation': original.operationId,
      },
    ).toString();
    await app.handleEvent(uri);
    final next = app.memos.firstWhere((m) => m.id == memo.id);
    expect(next.completions, 1);
    final archive = app.memos.singleWhere((m) => m.done);
    expect(archive.body, memo.body);
    expect(archive.dueAt, memo.dueAt);
    expect(archive.deleted, false);
    expect(archive.recurrence, 'none');
    await app.handleEvent(uri);
    expect(app.memos.firstWhere((m) => m.id == memo.id).completions, 1);
    expect(app.memos.where((m) => m.done), hasLength(1));
    expect(app.message, contains('过期'));
    await app.save(next.complete(stopSeries: true));
    await app.schedule(force: true);
    expect(scheduled, isEmpty);
  });

  test('到期不足送达窗口时保留补偿资格，超过窗口后只补报一次', () async {
    final memo = Memo(
      title: '离线到期',
      dueAt: DateTime.now().toUtc().subtract(const Duration(minutes: 1)),
    );
    final packet = crypto.encrypt(memo);
    final id = '${packet.operationId.replaceAll('-', '').substring(0, 12)}0';
    store.db.execute(
      'INSERT INTO reminders(id,record_id,generation,occurrence,fire_at,handled) VALUES (?,?,?,?,?,0)',
      [
        id,
        memo.id,
        packet.operationId,
        memo.occurrence,
        memo.dueAt!.millisecondsSinceEpoch,
      ],
    );
    await app.desktop.reconcile(
      [(memo: memo, packet: packet)],
      enabled: true,
      showTitles: false,
      quiet: false,
      force: true,
    );
    expect(shown, 0);
    expect(
      store.db.select('SELECT handled FROM reminders').single['handled'],
      0,
    );
    final old = memo.edit({
      'due_at_utc': DateTime.now()
          .toUtc()
          .subtract(const Duration(minutes: 6))
          .toIso8601String(),
    });
    await app.desktop.reconcile(
      [(memo: old, packet: packet)],
      enabled: true,
      showTitles: false,
      quiet: false,
      force: true,
    );
    expect(shown, 1);
    await app.desktop.reconcile(
      [(memo: old, packet: packet)],
      enabled: true,
      showTitles: false,
      quiet: false,
      force: true,
    );
    expect(shown, 1);
  });

  test('距离到期不足两秒仍提交排程，不能在同步时提前取消', () async {
    final memo = Memo(
      title: '临界点虚构事项',
      dueAt: DateTime.now().toUtc().add(const Duration(milliseconds: 1900)),
    );
    final packet = crypto.encrypt(memo);
    await app.desktop.reconcile(
      [(memo: memo, packet: packet)],
      enabled: true,
      showTitles: false,
      quiet: false,
      force: true,
    );
    expect(scheduled, hasLength(1));
    expect(shown, 0);
  });

  test('非 Android 主机上事项级闹铃字段不改变排程与夜间顺延', () async {
    final now = DateTime.now();
    final memo = Memo(
      title: '跨平台闹铃字段',
      dueAt: DateTime(now.year, now.month, now.day + 1, 23, 30).toUtc(),
      forceAlarm: true,
    );
    await app.save(memo);
    await app.desktop.reconcile(
      [(memo: memo, packet: store.get(memo.id)!.packet)],
      enabled: true,
      showTitles: false,
      quiet: true,
      force: true,
    );
    expect(scheduledItems, hasLength(1));
    final item = scheduledItems.single as Map;
    expect(item['alarm'], false);
    expect(item.containsKey('systemClock'), false);
    expect(item['forceAlarm'], false);
    expect(
      item['at'],
      DateTime(now.year, now.month, now.day + 2, 8).millisecondsSinceEpoch,
    );
    expect(store.getMeta('force_alarm_items'), 'false');
    expect(app.hasForceAlarmMemos, true);
    await app.toggleDone(memo);
    expect(app.hasForceAlarmMemos, false);
  });

  test('桌面端夜间勿扰默认关闭；Android 端默认开启闹钟与夜间勿扰且多偏移顺延去重', () async {
    expect(app.quiet, false);
    expect(app.desktop.alarmMode, false);

    DeviceServices.debugMobileOverride = true;
    addTearDown(() => DeviceServices.debugMobileOverride = null);
    expect(app.quiet, true);
    expect(app.desktop.alarmMode, true);

    final now = DateTime.now();
    final memo = Memo(
      title: '夜间多偏移事项',
      dueAt: DateTime(now.year, now.month, now.day + 1, 23, 30).toUtc(),
      reminderOffsets: const [0, 30],
    );
    final packet = crypto.encrypt(memo);
    await app.desktop.reconcile(
      [(memo: memo, packet: packet)],
      enabled: true,
      showTitles: false,
      quiet: app.quiet,
      force: true,
    );
    expect(scheduledItems, hasLength(1));
    final item = scheduledItems.single as Map;
    expect(item['alarm'], true);
    expect(
      item['at'],
      DateTime(now.year, now.month, now.day + 2, 8).millisecondsSinceEpoch,
    );
  });

  test('原生延后 10 分钟的提醒不会在同步时误报逾期通知', () async {
    final memo = Memo(
      title: '原生延后事项',
      dueAt: DateTime.now().toUtc().subtract(const Duration(minutes: 6)),
    );
    final packet = crypto.encrypt(memo);
    final id = '${packet.operationId.replaceAll('-', '').substring(0, 12)}0';
    messenger.setMockMethodCallHandler(DesktopService.channel, (call) async {
      switch (call.method) {
        case 'notificationState':
          return {
            'allowed': true,
            'exact': true,
            'scheduled': 1,
            'delivered': <String>[],
            'snoozed': [id],
          };
        case 'replaceSchedules':
          return null;
        case 'showNotification':
          shown++;
          return null;
        default:
          return null;
      }
    });
    await app.desktop.reconcile(
      [(memo: memo, packet: packet)],
      enabled: true,
      showTitles: false,
      quiet: false,
      force: true,
    );
    expect(shown, 0);
  });

  test('缓存不能掩盖同一操作 ID 的密文篡改', () async {
    final memo = Memo(title: '保留正常副本');
    await app.save(memo);
    await app.schedule();
    final packet = store.get(memo.id)!.packet;
    final bytes = base64Decode(packet.payload)..[0] ^= 1;
    final forged = {...packet.toJson(), 'payload': base64Encode(bytes)};
    store.db.execute('UPDATE records SET packet=? WHERE id=?', [
      jsonEncode(forged),
      memo.id,
    ]);
    app.sync.onChanged();
    // The forged row is never served from the cache, and is left untouched.
    expect(app.memos, isEmpty);
    expect(app.corruptedIds, {memo.id});
    expect(store.get(memo.id), isNotNull);
    expect(app.message, contains('无法认证'));
  });

  test('单条密文损坏只隔离该记录，其余事项与提醒照常加载', () async {
    final good1 = Memo(title: '正常一');
    final bad = Memo(title: '将被篡改');
    final good2 = Memo(
      title: '正常二',
      dueAt: DateTime.now().add(const Duration(days: 2)),
    );
    for (final m in [good1, bad, good2]) {
      await app.save(m);
    }
    final packet = store.get(bad.id)!.packet;
    final bytes = base64Decode(packet.payload)..[0] ^= 1;
    final forged = {...packet.toJson(), 'payload': base64Encode(bytes)};
    final forgedJson = jsonEncode(forged);
    store.db.execute('UPDATE records SET packet=? WHERE id=?', [
      forgedJson,
      bad.id,
    ]);
    app.sync.onChanged();
    expect(app.memos.map((m) => m.title).toSet(), {'正常一', '正常二'});
    expect(app.corruptedIds, {bad.id});
    expect(app.message, contains('1 条记录无法认证'));
    // Raw ciphertext is preserved so it can still be inspected or restored.
    expect(
      store.db.select('SELECT packet FROM records WHERE id=?', [bad.id]).single['packet'],
      forgedJson,
    );
    await app.schedule(force: true);
    expect(app.desktop.status, isNot(contains('密文认证失败')));
    expect(scheduledItems, isNotEmpty);
  });

  test('本地写入只增量刷新受影响的事项，永久删除后从列表移除', () async {
    final a = Memo(title: 'A');
    final b = Memo(title: 'B');
    await app.save(a);
    await app.save(b);
    await app.save(a.edit({'title': 'A2'}));
    expect(app.memos.map((m) => m.title).toSet(), {'A2', 'B'});
    expect(app.memos, hasLength(2));
    await app.delete(app.memos.firstWhere((m) => m.id == b.id));
    await app.purge(app.memos.firstWhere((m) => m.id == b.id));
    expect(app.memos.single.title, 'A2');
    expect(store.isPurged(b.id), true);
    expect(app.corruptedIds, isEmpty);
  });

  test('恢复码可接入已有远程资料库并重设主密码，错误恢复码不写入本地', () async {
    final origin = await VaultCrypto.initialize();
    final created = await origin.create('original-remote-passphrase');
    final sample = origin.encrypt(Memo(title: '来自远程的密文'));
    origin.lock();

    final joinStore = LocalStore(':memory:');
    final joinCrypto = await VaultCrypto.initialize();
    final joinApp = AppController(joinStore, joinCrypto, 'isolated-join-test');
    addTearDown(() async {
      DeviceServices.cancelSensitiveClipboardTimer();
      await joinApp.lock();
      joinApp.dispose();
      joinStore.close();
    });
    await joinApp.initialize();
    const offlineConfig = ConnectionConfig(remember: false);
    final remote = {'envelope': created.envelope, 'envelope_revision': 4};

    await expectLater(
      joinApp.join(
        offlineConfig,
        remote,
        'XJ1.invalid-recovery-code',
        false,
        recovery: true,
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('恢复码不正确'),
        ),
      ),
    );
    expect(joinApp.exists, false);
    expect(joinApp.unlocked, false);

    await joinApp.join(
      offlineConfig,
      remote,
      created.recoveryCode,
      false,
      recovery: true,
    );
    expect(joinApp.unlocked, true);
    expect(joinStore.envelopeRevision, 4);
    expect(joinApp.message, contains('已用恢复码接入资料库'));
    expect(joinCrypto.decrypt(sample).title, '来自远程的密文');

    // Let the initial unawaited background sync attempt settle before rotating the envelope.
    for (var i = 0; i < 50 && joinApp.sync.running; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(joinApp.sync.running, false);
    await joinApp.changePassword('reset-after-recovery-join');
    final verifier = await VaultCrypto.initialize();
    await verifier.unlock(joinStore.envelope!, 'reset-after-recovery-join');
    expect(verifier.decrypt(sample).title, '来自远程的密文');
    verifier.lock();
  });

  test('敏感剪贴板到期仅在内容未变时清理，不误删用户后续复制内容', () async {
    messenger.setMockMethodCallHandler(DesktopService.channel, null);
    String? systemClipboard;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        systemClipboard = (call.arguments as Map)['text'] as String?;
      } else if (call.method == 'Clipboard.getData') {
        return {'text': systemClipboard};
      }
      return null;
    });
    addTearDown(() {
      DeviceServices.cancelSensitiveClipboardTimer();
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await DeviceServices.copySensitive(
      'XJ1.secret-one',
      clearAfter: const Duration(milliseconds: 40),
    );
    expect(systemClipboard, 'XJ1.secret-one');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(systemClipboard, '');

    await DeviceServices.copySensitive(
      'XJ1.secret-two',
      clearAfter: const Duration(milliseconds: 40),
    );
    systemClipboard = '用户刚复制的普通链接';
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(systemClipboard, '用户刚复制的普通链接');
  });

  testWidgets('DesktopTitleBar 转发窗口三键、拖拽双击，并响应最大化与失焦状态同步', (tester) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(DesktopService.channel, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'initialize' => {
          'allowed': true,
          'hotkey': true,
          'activation': '',
          'maximized': false,
          'active': true,
        },
        _ => null,
      };
    });
    await tester.runAsync(() => app.desktop.initialize());
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      AnimatedBuilder(
        animation: app,
        builder: (context, _) => MaterialApp(
          theme: xingjiTheme(dark: app.darkMode),
          home: Scaffold(
            body: Column(
              children: [
                DesktopTitleBar(app: app),
                const Expanded(child: SizedBox.shrink()),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('最小化'), findsOneWidget);
    expect(find.byTooltip('最大化'), findsOneWidget);
    expect(find.byTooltip('关闭'), findsOneWidget);

    await tester.tap(find.byKey(const Key('window-minimize')));
    await tester.tap(find.byKey(const Key('window-maximize')));
    await tester.tap(find.byKey(const Key('window-close')));
    await tester.pump();
    expect(
      calls,
      containsAllInOrder([
        'windowMinimize',
        'windowToggleMaximize',
        'windowClose',
      ]),
    );

    // Drag on title bar drag area calls windowStartDrag.
    calls.clear();
    await tester.drag(
      find.byKey(const Key('desktop-title-drag-area')),
      const Offset(40, 0),
    );
    await tester.pump();
    expect(calls, contains('windowStartDrag'));

    // Simulate native windowState push (maximized + inactive).
    await messenger.handlePlatformMessage(
      DesktopService.channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('windowState', {'maximized': true, 'active': false}),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(app.desktop.windowMaximized, true);
    expect(app.desktop.windowActive, false);
    expect(find.byTooltip('还原'), findsOneWidget);
    final opacity = tester.widget<AnimatedOpacity>(
      find.descendant(
        of: find.byKey(const Key('desktop-title-bar')),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(opacity.opacity, closeTo(0.65, 0.01));

    // VaultGate on desktop uses DesktopTitleBar instead of duplicate AppBar.
    var locked = false;
    app.lock().then((_) => locked = true);
    for (var i = 0; i < 50 && !locked; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(locked, true);
    await tester.pumpWidget(
      MaterialApp(
        theme: xingjiTheme(),
        home: VaultGate(app: app),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('desktop-title-bar')), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
