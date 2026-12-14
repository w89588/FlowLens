import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _ResidentMock extends Gateway {
  _ResidentMock() : super(Uri.parse('http://127.0.0.1:1'), 'fake');
  Json resident = {'hide': false, 'remember': false};
  List<Json> sent = [];
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (path == '/flowlens/status') {
      return {
        'resident': Json.of(resident),
        'mode': 'rule',
        'port': 0,
        'capture': {'mode': 'off'},
        'preferredPort': 17891,
      };
    }
    if (path == '/flowlens/resident' && method == 'POST') {
      final data = body as Json;
      sent.add(data);
      switch (data['action']) {
        case 'settings':
          resident.addAll(data);
        case 'retry':
        case 'freePort':
          resident.remove('message');
          resident.remove('recovery');
          resident.remove('portConflict');
        default:
          fail('unexpected resident operation');
      }
      return null;
    }
    if (method == 'POST') fail('unexpected control request');
    return <Json>[];
  }
}

Future<void> _setup(WidgetTester t, _ResidentMock api) async {
  t.view.physicalSize = const Size(1320, 935);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(FlowLensApp(gateway: api));
  await t.pumpAndSettle();
}

Future<void> _press(WidgetTester t, String title) async {
  final found = find.text(title).last;
  await t.ensureVisible(found);
  await t.pumpAndSettle();
  await t.tap(found);
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'Closing to tray and automatic proxy restoration are separate opt-ins',
    (t) async {
      final api = _ResidentMock();
      await _setup(t, api);
      await _press(t, '设置');
      expect(api.sent, isEmpty);
      await _press(t, '关闭窗口时最小化到托盘');
      expect(api.sent.single, {'action': 'settings', 'hide': true});
      await _press(t, '记住代理运行状态');
      await _press(t, '取消');
      expect(api.sent, hasLength(1));
      await _press(t, '记住代理运行状态');
      await _press(t, '允许恢复');
      expect(api.sent.last, {
        'action': 'settings',
        'remember': true,
        'confirm': true,
      });
      await _press(t, '记住代理运行状态');
      expect(api.sent.last['remember'], false);
      expect(api.resident['hide'], true);
      await t.pumpWidget(const SizedBox());
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'An unresolved proxy journal takes precedence over a port change',
    (t) async {
      final api = _ResidentMock();
      api.resident.addAll({
        'recovery': '模拟恢复失败',
        'portConflict': true,
        'message': '模拟占用',
      });
      await _setup(t, api);
      expect(find.text('模拟恢复失败'), findsOneWidget);
      expect(find.text('更换端口'), findsNothing);
      await _press(t, '重试');
      expect(api.sent.single, {'action': 'retry'});
      expect(find.text('模拟恢复失败'), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
    skip: !Platform.isWindows,
  );

  testWidgets('Port conflict only chooses a replacement after confirmation', (
    t,
  ) async {
    final api = _ResidentMock();
    api.resident.addAll({'message': 'TCP 端口无法监听', 'portConflict': true});
    await _setup(t, api);
    await _press(t, '更换端口');
    await _press(t, '取消');
    expect(api.sent, isEmpty);
    await _press(t, '更换端口');
    await _press(t, '换端口并启动');
    expect(api.sent.single, {'action': 'freePort', 'confirm': true});
    expect(find.text('更换端口'), findsNothing);
    await t.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);
}
