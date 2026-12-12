import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:procs/gateway.dart';
import 'package:procs/main.dart';

class _UpdateMock extends Gateway {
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
    expect(path, '/procs/app-update');
    if (method == 'POST') {
      final request = body as Json;
      calls.add(request);
      switch (request['action']) {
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
