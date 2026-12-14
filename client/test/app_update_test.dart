import 'package:flutter/services.dart' show MethodCall;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _UpdateMock extends Gateway {
  @override
  bool get manualUpdates => false;

  _UpdateMock({bool paired = false})
    : super(
        Uri.parse('http://127.0.0.1:1'),
        'fixture',
        pin: paired ? 'paired' : '',
      );
  final calls = <Json>[];
  final Json status = {
    'stage': 'idle',
    'target': 'windows-x64',
    'current': '0.8.0',
  };
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    expect(path, '/flowlens/app-update');
    if (method == 'POST') {
      final request = body as Json;
      calls.add(request);
      switch (request['action']) {
        case 'export':
          return <String, dynamic>{'hapName': status['name']};
        case 'auto-on':
          status['automatic'] = true;
        case 'auto-off':
          status['automatic'] = false;
        case 'check':
          status.addAll({
            'stage': 'available',
            'viaGH': request['viaGH'],
            'version': '0.9.0',
            'name': 'FlowLens-0.9.0-windows-x64-setup.exe',
            'size': 10240,
            'sha256': 'ab' * 32,
          });
        case 'download':
          status.addAll({'stage': 'ready', 'signed': false});
      }
    }
    return Json.of(status);
  }
}

const _apk = 'FlowLens-0.15.1-android-arm64-test.apk';
final _digest = 'ab' * 32;

class _AndroidUpdateMock extends _UpdateMock {
  _AndroidUpdateMock(String stage) {
    status.addAll({
      'target': 'android-arm64',
      'current': '0.15.0',
      'version': '0.15.1',
      'stage': stage,
      'automatic': true,
      'viaGH': false,
      'name': _apk,
      'sha256': _digest,
      'size': 10240,
      'received': stage == 'ready' ? 10240 : 0,
      if (stage == 'ready') 'apkCount': 1,
      if (stage == 'ready') 'apkBytes': 10240,
    });
  }

  final native = <MethodCall>[];
  String? installName = _apk;
  int reads = 0;
  Iterable<Json> get installs => calls.where((c) => c['action'] == 'install');

  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (path == '/flowlens/status') {
      return <String, dynamic>{'appUpdate': status['version'], 'port': 0};
    }
    if (path == '/flowlens/dashboard') return <String, dynamic>{'uptime': 0};
    expectSync(path, '/flowlens/app-update');
    if (method == 'GET') {
      reads++;
    } else {
      final request = body as Json;
      calls.add(request);
      switch (request['action']) {
        case 'download':
          status.addAll({'stage': 'downloading', 'received': 1024});
        case 'cancel':
          // Cancellation can race the worker finishing the queued download.
          // The core may still return the last "downloading" status.
          break;
        case 'clear-apks':
          status.remove('apkCount');
          status.remove('apkBytes');
          if (status['stage'] == 'ready') status['stage'] = 'available';
        case 'export':
        case 'install':
          if (installName == null) {
            status.addAll({'stage': 'available', 'message': '安装包校验失败，请重新下载'});
            break;
          }
          return <String, dynamic>{'apkName': installName};
        default:
          fail('Unexpected Android update action: ${request['action']}');
      }
    }
    return Json.of(status);
  }
}

Future<_AndroidUpdateMock> _openAndroid(
  WidgetTester t, {
  String stage = 'available',
  bool fromDashboard = false,
}) async {
  final api = _AndroidUpdateMock(stage);
  addTearDown(api.close);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  expect(Gateway.platform.name, 'dev.flowlens/core');
  messenger.setMockMethodCallHandler(Gateway.platform, (call) async {
    if (call.method == 'windowTheme') return null;
    api.native.add(call);
    if (call.method == 'saveUpdate') return '已另存到 下载/$_apk';
    return '请在系统安装器中确认。';
  });
  addTearDown(() => messenger.setMockMethodCallHandler(Gateway.platform, null));
  if (fromDashboard) {
    await t.pumpWidget(FlowLensApp(gateway: api));
    await t.pumpAndSettle();
    await _press(t, '查看更新');
  } else {
    await _open(t, api);
  }
  return api;
}

Future<_AndroidUpdateMock> _downloadAndroid(WidgetTester t) async {
  final api = await _openAndroid(t);
  expect(find.textContaining('这是测试签名版本'), findsOneWidget);
  await _press(t, '下载并安装');
  expect(api.calls, isEmpty);
  expect(api.native, isEmpty);
  final dialog = find.byType(AlertDialog);
  expect(
    find.descendant(of: dialog, matching: find.textContaining(RegExp('校验|验证'))),
    findsWidgets,
  );
  expect(
    find.descendant(
      of: dialog,
      matching: find.textContaining(RegExp('系统安装|安装器|安装提示')),
    ),
    findsWidgets,
  );
  await _press(t, '确认下载');
  expect(api.calls.single['action'], 'download');
  expect(api.calls.single['sha256'], _digest);
  expect(api.calls.single['confirmed'], isTrue);
  expect(api.native, isEmpty);
  return api;
}

Future<void> _pollUpdate(WidgetTester t, {int seconds = 1}) async {
  await t.pump(Duration(seconds: seconds));
  await t.pumpAndSettle();
}

void _expectSingleAndroidPrompt(_AndroidUpdateMock api) {
  expect(api.installs, hasLength(1));
  expect(api.installs.single['sha256'], _digest);
  expect(api.installs.single['confirmed'], isTrue);
  expect(api.native, hasLength(1));
  expect(api.native.single.method, 'installUpdate');
  expect(api.native.single.arguments, {'apkName': _apk});
}

Future<void> _open(WidgetTester t, _UpdateMock api) async {
  t.view.physicalSize = const Size(360, 780);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(MaterialApp(home: AppUpdatePage(gateway: api)));
  await t.pumpAndSettle();
}

Future<void> _press(WidgetTester t, String label) async {
  final button = find.text(label).last;
  await t.ensureVisible(button);
  await t.pumpAndSettle();
  await t.tap(button);
  await t.pumpAndSettle();
}

void main() {
  group('Android update installation', () {
    testWidgets(
      'exports a verified APK by name without running the installer',
      (t) async {
        final api = await _openAndroid(t, stage: 'ready');
        expect(find.textContaining('安装包保存在应用内'), findsOneWidget);
        await _press(t, '另存到下载目录');
        await _press(t, '取消');
        expect(api.calls, isEmpty);
        await _press(t, '另存到下载目录');
        await _press(t, '确认另存');
        expect(api.calls.single['action'], 'export');
        expect(api.calls.single['sha256'], _digest);
        expect(api.native.single.method, 'saveUpdate');
        expect(api.native.single.arguments, {
          'apkName': _apk,
          'sha256': _digest,
        });
        expect(find.text('已另存到 下载/$_apk'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
      },
    );

    for (final name in <String?>[null, 'FlowLens-0.15.2-android-arm64.apk']) {
      testWidgets('rejects stale or failed Android export ($name)', (t) async {
        final api = await _openAndroid(t, stage: 'ready');
        api.installName = name;
        await _press(t, '另存到下载目录');
        await _press(t, '确认另存');
        expect(api.calls.single['action'], 'export');
        expect(api.native, isEmpty);
        expect(find.textContaining('已另存到'), findsNothing);
        await t.pumpWidget(const SizedBox());
      });
    }

    testWidgets(
      'only explicit cleanup clears the private APK and restores download',
      (t) async {
        final api = await _openAndroid(t, stage: 'ready');
        await _press(t, '删除安装包');
        await _press(t, '取消');
        expect(api.calls, isEmpty);
        await _press(t, '删除安装包');
        await _press(t, '确认删除');
        expect(api.calls.single, {
          'action': 'clear-apks',
          'confirmed': true,
          'viaGH': false,
          'sha256': _digest,
        });
        expect(find.text('删除安装包'), findsNothing);
        expect(find.text('打开系统安装器'), findsNothing);
        expect(find.text('下载并安装'), findsOneWidget);
        expect(api.native, isEmpty);
        await t.pumpWidget(const SizedBox());
      },
    );

    testWidgets('verified user download prompts once without a second dialog', (
      t,
    ) async {
      final api = await _downloadAndroid(t);
      final reads = api.reads;
      await _pollUpdate(t);
      expect(api.reads, greaterThan(reads));
      expect(api.installs, isEmpty);
      api.status.addAll({'stage': 'ready', 'received': 10240});
      await _pollUpdate(t);
      _expectSingleAndroidPrompt(api);
      expect(find.byType(AlertDialog), findsNothing);
      await _pollUpdate(t, seconds: 31);
      _expectSingleAndroidPrompt(api);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('returning to the dashboard preserves the one-time prompt', (
      t,
    ) async {
      final api = await _openAndroid(t, fromDashboard: true);
      await _press(t, '下载并安装');
      await _press(t, '确认下载');
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.byType(AppUpdatePage), findsNothing);
      api.status['stage'] = 'ready';
      await _pollUpdate(t, seconds: 2);
      _expectSingleAndroidPrompt(api);
      await _press(t, '查看更新');
      await _pollUpdate(t, seconds: 2);
      _expectSingleAndroidPrompt(api);
      await t.pumpWidget(const SizedBox());
    });

    for (final stage in ['idle', 'ready']) {
      testWidgets(
        'initial $stage and background status checks do not install',
        (t) async {
          final api = await _openAndroid(t, stage: stage);
          if (stage == 'idle') {
            api.status['stage'] = 'available';
            await _pollUpdate(t, seconds: 31);
            expect(find.text('下载并安装'), findsOneWidget);
          }
          api.status['stage'] = 'ready';
          await _pollUpdate(t, seconds: 31);
          expect(api.calls, isEmpty);
          expect(api.native, isEmpty);
          await t.pumpWidget(const SizedBox());
        },
      );
    }

    for (final reason in ['cancel', 'different checksum', 'failed download']) {
      testWidgets('$reason revokes the pending prompt', (t) async {
        final api = await _downloadAndroid(t);
        switch (reason) {
          case 'cancel':
            await _press(t, '取消下载');
            expect(api.calls.last['action'], 'cancel');
            api.status['stage'] = 'ready';
          case 'different checksum':
            api.status.addAll({'stage': 'ready', 'sha256': 'cd' * 32});
          case 'failed download':
            api.status.addAll({'stage': 'available', 'message': '下载不完整，请重试'});
        }
        await _pollUpdate(t);
        // A later check can observe a ready package with the original hash.
        // It must not inherit authorization from a cancelled or failed attempt.
        api.status.addAll({'stage': 'ready', 'sha256': _digest, 'message': ''});
        await _pollUpdate(t, seconds: 31);
        expect(api.installs, isEmpty);
        expect(api.native, isEmpty);
        await t.pumpWidget(const SizedBox());
      });
    }

    testWidgets('dismissing the confirmation does not start a download', (
      t,
    ) async {
      final api = await _openAndroid(t);
      await _press(t, '下载并安装');
      await _press(t, '取消');
      api.status['stage'] = 'ready';
      await _pollUpdate(t);
      await _pollUpdate(t, seconds: 31);
      expect(api.calls, isEmpty);
      expect(api.native, isEmpty);
      await t.pumpWidget(const SizedBox());
    });

    for (final name in <String?>[null, 'FlowLens-0.15.1-android-arm64.apk']) {
      final reason = name == null
          ? 'failed package verification'
          : 'mismatched file name';
      testWidgets('$reason prevents native installation', (t) async {
        final api = await _downloadAndroid(t);
        api.installName = name;
        api.status['stage'] = 'ready';
        await _pollUpdate(t);
        await _pollUpdate(t, seconds: 31);
        expect(api.installs, hasLength(1));
        expect(api.native, isEmpty);
        await t.pumpWidget(const SizedBox());
      });
    }

    testWidgets('completion in the background waits for resume', (t) async {
      final api = await _downloadAndroid(t);
      final state = t.binding.handleAppLifecycleStateChanged;
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.hidden);
      state(AppLifecycleState.paused);
      try {
        api.status['stage'] = 'ready';
        await t.pump(const Duration(seconds: 3));
        expect(api.native, isEmpty);
      } finally {
        state(AppLifecycleState.hidden);
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.resumed);
      }
      await t.pump();
      await _pollUpdate(t, seconds: 2);
      _expectSingleAndroidPrompt(api);
      await t.pumpWidget(const SizedBox());
    });
  });

  testWidgets(
    'HarmonyOS rechecks HAP before export and never calls the installer',
    (t) async {
      const file = 'FlowLens-1.0.0-harmonyos-arm64-unsigned.hap';
      final api = _UpdateMock();
      addTearDown(api.close);
      api.status.addAll({
        'stage': 'ready',
        'target': 'harmonyos-arm64',
        'name': file,
        'sha256': _digest,
      });
      final native = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(Gateway.platform, (call) async {
        native.add(call);
        return '已保存';
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(Gateway.platform, null),
      );
      await _open(t, api);
      expect(find.text('打开系统安装器'), findsNothing);
      expect(find.text('打开下载目录'), findsNothing);
      await _press(t, '导出 HAP');
      expect(api.calls, isEmpty);
      await _press(t, '选择位置');
      expect(api.calls.single['action'], 'export');
      expect(api.calls.single['sha256'], _digest);
      expect(native.single.method, 'saveUpdate');
      expect(native.single.arguments, {'hapName': file});
    },
  );
  testWidgets('Automatic check is public and never starts installation', (
    t,
  ) async {
    final api = _UpdateMock();
    await _open(t, api);
    await _press(t, '自动检查 GitHub Release');
    expect(api.calls.single, {
      'action': 'auto-on',
      'viaGH': false,
      'confirmed': true,
    });
    await _press(t, '自动检查 GitHub Release');
    expect(api.calls.last['action'], 'auto-off');
    expect(api.calls.length, 2);
    api.close();
  });
  testWidgets('No silent gh request or installation of unsigned builds', (
    t,
  ) async {
    final api = _UpdateMock();
    await _open(t, api);
    expect(api.calls, isEmpty);
    await _press(t, '使用本机 gh');
    await _press(t, '取消');
    expect(api.calls, isEmpty);
    await _press(t, '使用本机 gh');
    await _press(t, '使用 gh 检查');
    expect(api.calls.single, {
      'action': 'check',
      'viaGH': true,
      'confirmed': true,
    });
    await _press(t, '下载并校验');
    await _press(t, '确认下载');
    expect(api.calls.last['sha256'], 'ab' * 32);
    expect(find.text('打开系统安装器'), findsNothing);
    expect(find.text('打开下载目录'), findsOneWidget);
    await _press(t, '打开下载目录');
    await _press(t, '取消');
    expect(api.calls.length, 2);
    expect(t.takeException(), isNull);
  });

  testWidgets('A signed package still requires explicit user confirmation', (
    t,
  ) async {
    final api = _UpdateMock();
    api.status.addAll({
      'signed': true,
      'stage': 'ready',
      'name': 'FlowLens-0.9.0-windows-x64-setup.exe',
      'sha256': 'ab' * 32,
    });
    await _open(t, api);
    await _press(t, '打开系统安装器');
    await _press(t, '取消');
    expect(api.calls, isEmpty);
    await _press(t, '打开系统安装器');
    await _press(t, '继续安装');
    expect(api.calls.single['action'], 'install');
    expect(api.calls.single['confirmed'], isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets('Paired devices cannot manage updates', (t) async {
    final api = _UpdateMock(paired: true);
    await _open(t, api);
    expect(find.text('仅可在本机检查和安装更新。'), findsOneWidget);
    expect(find.text('使用本机 gh'), findsNothing);
    expect(api.calls, isEmpty);
  });
}
