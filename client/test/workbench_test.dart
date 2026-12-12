import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:procs/gateway.dart';
import 'package:procs/main.dart';

class Stub extends Gateway {
  Stub() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  final Json record = {
    'id': 'abcd',
    'seq': 1,
    'request': {'url': 'http://example.test/flow', 'method': 'GET'},
    'response': {'status': 200, 'body': '{"sample":true}'},
  };
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    switch (Uri.parse(path).path) {
      case '/procs/status':
        return {
          'port': 17891,
          'mode': 'Rule',
          'capture': {'mode': 'scope'},
        };
      case '/procs/filters':
        return <String, dynamic>{};
      case '/procs/history':
        return <Json>[
          {
            'id': 1,
            'target': 'example.test:80',
            'chain': ['DIRECT'],
            'flow': 'abcd',
            'process': 'client.exe',
            'rule': 'MATCH',
          },
        ];
      case '/procs/nodes':
        return {
          'SELECT': {
            'now': 'DIRECT',
            'all': ['DIRECT', 'Local'],
          },
          'DIRECT': {'type': 'Direct'},
        };
      case '/api/sessions':
        return [record];
      case '/api/sessions/abcd':
        return record;
      default:
        return <Json>[];
    }
  }
}

// These controls must never touch the host registry, VPN or HTTP client.
class NetworkStub extends Stub {
  final changes = <String>[];
  String mode = 'manual';
  bool startup = false, running = false, denied = false;
  int port = 17891;
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (path == '/procs/status') {
      return {
        'port': running ? port : 0,
        'preferredPort': port,
        'mode': 'rule',
        'system': mode == 'system',
        'tun': mode == 'tun',
        'startup': startup,
      };
    }
    if (method == 'POST') {
      final cmd = body as Json;
      changes.add(path);
      switch (path) {
        case '/procs/startup':
          startup = cmd['enabled'];
        case '/procs/port':
          port = cmd['port'];
        case '/procs/start':
          expect(cmd['port'], port);
          running = true;
        case '/procs/entry':
          if (denied) throw Exception('模拟权限不足');
          mode = cmd['mode'];
        default:
          fail('Unexpected control request');
      }
      return null;
    }
    return super.read(path, method: method, body: body);
  }
}

void main() {
  testWidgets('Simulated login startup, port, entry selection and rollback', (
    t,
  ) async {
    t.view.physicalSize = const Size(1320, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final api = NetworkStub();
    await t.pumpWidget(FlowLensApp(gateway: api));
    await t.pumpAndSettle();
    Future<void> click(String label) async {
      final target = find.text(label).last;
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
    }

    await click('设置');
    expect(api.changes, isEmpty);
    await click('开机自启');
    expect(api.startup, isTrue);
    await click('开机自启');
    expect(api.startup, isFalse);
    await click('HTTP / SOCKS 端口');
    await t.enterText(find.byType(TextFormField), '17998');
    await click('保存');
    expect(api.port, 17998);
    await click('手动代理');
    await click('系统代理');
    await click('取消');
    expect(api.running, isFalse);
    await click('手动代理');
    await click('系统代理');
    await click('启动并切换');
    expect(api.mode, 'system');
    api.denied = true;
    await click('系统代理');
    await click('虚拟网卡 TUN');
    expect(find.text('模拟权限不足'), findsOneWidget);
    expect(find.text('系统代理'), findsOneWidget);
    api.denied = false;
    await click('系统代理');
    await click('虚拟网卡 TUN');
    expect(find.text('TUN'), findsOneWidget);
    expect(find.text('系统代理'), findsNothing);
    await click('TUN');
    await click('仅本机端口');
    expect(find.text('手动代理'), findsOneWidget);
    expect(api.changes, [
      '/procs/startup',
      '/procs/startup',
      '/procs/port',
      '/procs/start',
      ...List.filled(4, '/procs/entry'),
    ]);
    await t.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);
  for (final width in [360.0, 760.0, 1100.0, 1440.0]) {
    testWidgets('Traffic, details and navigation $width', (t) async {
      t.view.physicalSize = Size(width, 860);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(FlowLensApp(gateway: Stub(), captureOnly: true));
      await t.pumpAndSettle();
      expect(find.text('example.test:80'), findsOneWidget);
      await t.tap(find.text('HTTP'));
      await t.pumpAndSettle();
      await t.tap(find.text('http://example.test/flow'));
      await t.pumpAndSettle();
      await t.tap(find.text('响应'));
      await t.pumpAndSettle();
      expect(find.textContaining('sample', findRichText: true), findsWidgets);
      if (width < 1100) {
        Navigator.of(t.element(find.text('响应'))).pop();
        await t.pumpAndSettle();
      }
      for (final i in [3, 4, 5, 8, 0]) {
        await t.tap(find.byTooltip('抓包工具'));
        await t.pumpAndSettle();
        await t.tap(find.text(pages[i]).last);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('Main window and network entry $width', (t) async {
      t.view.physicalSize = Size(width, 860);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(FlowLensApp(gateway: Stub()));
      await t.pumpAndSettle();
      expect(find.text('example.test:80'), findsNothing);
      await t.tap(find.text('手动代理'));
      await t.pumpAndSettle();
      expect(find.text('虚拟网卡 TUN'), findsOneWidget);
      await t.tap(find.text('仅本机端口'));
      await t.pumpAndSettle();
      for (final i in [1, 6, 7, 8, 2, 0]) {
        if (width < 750) {
          await t.tap(find.byIcon(Icons.menu).first);
          await t.pumpAndSettle();
        }
        final target = width < 750
            ? find.descendant(
                of: find.byType(Drawer),
                matching: find.text(pages[i]),
              )
            : find.text(pages[i]).first;
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
        expect(find.byType(Drawer).hitTestable(), findsNothing);
        expect(t.takeException(), isNull);
      }
      expect(find.text('example.test:80'), findsOneWidget);
      await t.tap(find.byTooltip('返回主窗口'));
      await t.pumpAndSettle();
      expect(find.text('example.test:80'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }
  test('reject non-TLS and unsafe device URLs', () {
    for (final url in [
      'http://10.0.0.2:443',
      'https://user@10.0.0.2:9000',
      'https://10.0.0.2:9000/a',
    ]) {
      expect(
        () => Gateway.paired(
          jsonEncode({'base': url, 'token': '1' * 64, 'sha256': '0' * 64}),
        ),
        throwsFormatException,
      );
    }
  });
}
