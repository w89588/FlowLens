import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _Probe extends Gateway {
  _Probe() : super(Uri.parse('http://127.0.0.1:1'), 'local');
  final List<String> writes = [];
  bool trusted = false;
  Json settings = {'enabled': false, 'allow': [], 'deny': [], 'mode': 'allow'};
  List<Json> direct = [
    {
      'host': 'app.example.test:443',
      'since': '2026-12-11T10:00:00Z',
      'reason': 'cert_rejected',
    },
    {
      'host': 'other.example.test:443',
      'since': '2026-12-11T10:00:00Z',
      'reason': 'origin_rejected',
    },
  ];
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (method != 'GET') writes.add('$method $path');
    switch (path) {
      case '/flowlens/status':
        return {
          'port': 17891,
          'capture': {'mode': 'all'},
          'https': settings,
        };
      case '/flowlens/https':
        if (method == 'POST') settings = body as Json;
        return settings;
      case '/flowlens/ca':
        return {
          'name': 'FlowLens Local Debug CA',
          'trusted': trusted,
          'oldCount': 3,
          'valid': true,
          'sha256': 'AB' * 32,
          'notAfter': '2060-01-01T00:00:00Z',
        };
      case '/flowlens/ca/install':
        expect(body, {'sha256': 'AB' * 32});
        trusted = true;
        return null;
      case '/flowlens/https/diagnostics':
        return <Json>[
          {
            'host': 'example.test:443',
            'at': 1234567890000,
            'reason': '上游证书校验失败',
            'code': 'origin_cert',
          },
        ];
      case '/api/tun/decrypt-bypass':
        if (method == 'DELETE') direct = [];
        return direct;
      case '/api/tun/decrypt-bypass/app.example.test%3A443':
        direct = direct.skip(1).toList();
        return direct;
      case '/api/server-certs':
        return <Json>[
          {
            'id': 'c' * 64,
            'hosts': ['local.example.test'],
            'issuer': 'Test CA',
            'notAfter': '2060-01-01T00:00:00Z',
          },
        ];
      default:
        return <Json>[];
    }
  }
}

Future<_Probe> _openPage(WidgetTester t, double width) async {
  t.view.physicalSize = Size(width, 860);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final api = _Probe();
  await t.pumpWidget(FlowLensApp(gateway: api));
  await t.pumpAndSettle();
  if (width < 750) {
    await t.tap(find.byIcon(Icons.menu));
    await t.pumpAndSettle();
  }
  await t.tap(find.text('HTTPS 调试'));
  await t.pumpAndSettle();
  expect(api.writes, isEmpty);
  expect(find.text('本机未信任'), findsOneWidget);
  expect(find.textContaining('3 张同名证书'), findsOneWidget);
  return api;
}

Future<void> tapText(WidgetTester t, String text) async {
  final button = find.text(text).last;
  await t.ensureVisible(button);
  await t.pumpAndSettle();
  await t.tap(button);
  await t.pumpAndSettle();
}

void main() {
  for (final width in [360.0, 760.0, 1440.0]) {
    testWidgets('HTTPS scopes require opt-in, width $width', (t) async {
      final api = await _openPage(t, width);
      await tapText(t, 'HTTPS 解密');
      await tapText(t, '下一步');
      expect(find.text('启用该范围至少需要一个域名。'), findsOneWidget);
      await t.enterText(
        find.byType(TextField),
        'api.example.test, *.example.test',
      );
      await tapText(t, '黑名单除外');
      await t.enterText(find.byType(TextField), 'private.example.test');
      await tapText(t, '下一步');
      await tapText(t, '取消');
      expect(api.writes, isEmpty);
      await tapText(t, '解密范围');
      await t.enterText(
        find.byType(TextField),
        'api.example.test, *.example.test',
      );
      await tapText(t, '黑名单除外');
      await t.enterText(find.byType(TextField), 'private.example.test');
      await tapText(t, '保存范围');
      expect(api.settings, {
        'enabled': false,
        'mode': 'deny',
        'deny': ['private.example.test'],
        'allow': ['api.example.test', '*.example.test'],
      });
      await tapText(t, 'HTTPS 解密');
      await tapText(t, '已获授权，启用');
      expect(api.settings['enabled'], true);
      await tapText(t, '解密范围');
      await tapText(t, '全部域名');
      await tapText(t, '下一步');
      await tapText(t, '已获授权，启用');
      expect(api.settings['mode'], 'all');
      await tapText(t, 'HTTPS 解密');
      expect(api.settings['enabled'], false);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'CA, bypass and advanced certificate management use local actions',
    (t) async {
      final api = await _openPage(t, 1440);
      await tapText(t, '安装根证书');
      await tapText(t, '取消');
      expect(api.writes, isEmpty);
      await tapText(t, '安装根证书');
      await tapText(t, '确认安装');
      expect(api.trusted, true);
      expect(find.text('本机已信任'), findsOneWidget);
      await t.tap(find.text('重试').first);
      await t.pumpAndSettle();
      expect(api.direct.length, 1);
      await tapText(t, '清空名单');
      await tapText(t, '清空名单');
      expect(api.direct, isEmpty);
      expect(find.text('上游证书校验失败'), findsOneWidget);
      await tapText(t, '服务端证书 · 1');
      await t.ensureVisible(find.byTooltip('移除服务端证书'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('移除服务端证书'));
      await t.pumpAndSettle();
      await tapText(t, '确认移除');
      expect(api.writes.last, 'DELETE /api/server-certs?id=${'c' * 64}');
      await t.pumpWidget(const SizedBox());
    },
  );

  test('paired clients cannot invoke certificate operations', () async {
    final remote = Gateway(
      Uri.parse('https://127.0.0.1:1'),
      'test',
      pin: 'test',
    );
    addTearDown(remote.close);
    await expectLater(remote.caStatus(), throwsStateError);
    await expectLater(remote.installCA({}), throwsStateError);
    await expectLater(
      remote.importServerCert(() async => true),
      throwsStateError,
    );
    await expectLater(remote.save(har: false), throwsStateError);
  });
}
