import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

const _target = 'api.example.test:443';
const _otherPort = 'api.example.test:8443';
const _client = 'com.example.mobile';
const _bypass = '/api/tun/decrypt-bypass';

class _AndroidProbe extends Gateway {
  _AndroidProbe() : super(Uri.parse('http://127.0.0.1:1'), 'local');

  final writes = <String>[];
  bool failCA = false;
  final direct = <Json>[
    {
      'host': _target,
      'process': _client,
      'reason': 'cert_rejected',
      'since': '2026-12-11T10:00:00Z',
    },
  ];
  final diagnostics = <Json>[
    {
      'host': _target,
      'process': _client,
      'code': 'bypass',
      'reason': '命中自动直通名单，透传',
      'at': 1234567892000,
    },
    {
      'host': _target,
      'process': _client,
      'code': 'client_rejected',
      'reason': '客户端拒绝了代理证书',
      'at': 1234567891000,
    },
    {
      'host': _target,
      'process': 'com.example.debug',
      'code': 'decrypted',
      'reason': '已解密 HTTPS 请求',
      'at': 1234567890000,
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
          'capture': {'mode': 'scope'},
        };
      case '/flowlens/https':
        return {'enabled': false, 'mode': 'allow', 'allow': [], 'deny': []};
      case '/flowlens/ca':
        if (failCA) throw StateError('certificate store unavailable');
        return {
          'name': 'FlowLens Local Debug CA',
          'android': true,
          'trusted': true,
          'valid': true,
          'sha256': 'AB' * 32,
          'notAfter': '2060-01-01T00:00:00Z',
        };
      case '/flowlens/https/diagnostics':
        return diagnostics;
      case _bypass:
        return direct;
      case '$_bypass/api.example.test%3A443':
        direct.removeWhere((r) => r['host'] == _target);
        return direct;
      default:
        return <Json>[];
    }
  }
}

Future<void> _open(WidgetTester t, _AndroidProbe api, double width) async {
  t.view.physicalSize = Size(width, 920);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(FlowLensApp(gateway: api));
  await t.pumpAndSettle();
  if (width < 750) {
    await t.tap(find.byIcon(Icons.menu));
    await t.pumpAndSettle();
  }
  await t.tap(find.text('HTTPS 调试'));
  await t.pumpAndSettle();
  expect(find.text('手机已安装'), findsOneWidget);
  expect(find.text('安装根证书'), findsNothing);
  expect(api.writes, isEmpty);
}

void main() {
  for (final width in [320.0, 820.0, 1340.0]) {
    testWidgets('同一目标的客户端信任差异及单目标重试，宽度 $width', (t) async {
      final api = _AndroidProbe();
      await _open(t, api, width);
      expect(find.textContaining('近期有应用拒绝'), findsOneWidget);
      expect(find.textContaining('$_target 也曾成功解密'), findsOneWidget);
      expect(find.textContaining('自有应用的调试版本'), findsOneWidget);
      expect(find.textContaining('所有应用对该主机和端口'), findsOneWidget);
      await t.ensureVisible(find.text('重试'));
      await t.pumpAndSettle();
      expect(find.text(_client), findsWidgets);
      await t.tap(find.text('重试'));
      await t.pumpAndSettle();
      expect(api.writes, ['DELETE $_bypass/api.example.test%3A443']);
      expect(find.text('自动直通 · 0'), findsOneWidget);
      expect(find.textContaining('当前名单已空'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      await t.ensureVisible(find.text('最近诊断 · 3'));
      await t.pumpAndSettle();
      expect(find.text(_client), findsNWidgets(2));
      expect(find.text('com.example.debug'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('拒绝记录已过期时按名单提示，重试清除同目标各应用但保留其他端口', (t) async {
    final api = _AndroidProbe();
    api.diagnostics.removeAt(1);
    api.diagnostics.last['host'] = _otherPort;
    api.direct.add({...api.direct.first, 'process': 'com.example.second'});
    api.direct.add({
      ...api.direct.first,
      'host': _otherPort,
      'reason': 'not_http',
    });
    await _open(t, api, 820);
    expect(find.text('自动直通 · 3'), findsOneWidget);
    expect(find.text('com.example.second'), findsOneWidget);
    expect(find.textContaining('近期有应用拒绝'), findsOneWidget);
    expect(find.textContaining('也曾成功解密'), findsNothing);
    await t.ensureVisible(find.text('重试').first);
    await t.pumpAndSettle();
    await t.tap(find.text('重试').first);
    await t.pumpAndSettle();
    expect(api.writes, ['DELETE $_bypass/api.example.test%3A443']);
    expect(api.direct.single['host'], _otherPort);
    expect(find.textContaining('近期有应用拒绝'), findsNothing);
    expect(find.text('自动直通 · 1'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('证书检测失败后不再显示旧指纹或安装状态，刷新成功后恢复', (t) async {
    final api = _AndroidProbe();
    await _open(t, api, 820);
    api.failCA = true;
    await t.tap(find.text('刷新检测'));
    await t.pumpAndSettle();
    expect(find.text('手机已安装'), findsNothing);
    expect(find.text('SHA-256 指纹'), findsNothing);
    expect(find.text('导出公开证书'), findsNothing);
    expect(find.textContaining('无法读取根证书'), findsOneWidget);
    api.failCA = false;
    await t.tap(find.text('刷新检测'));
    await t.pumpAndSettle();
    expect(find.text('手机已安装'), findsOneWidget);
    expect(find.text('SHA-256 指纹'), findsOneWidget);
    expect(api.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('源站错误和历史直通记录不能推断客户端拒绝证书', (t) async {
    final api = _AndroidProbe();
    api.direct.first['reason'] = 'origin_rejected';
    api.diagnostics.removeAt(1);
    await _open(t, api, 820);
    expect(find.textContaining('近期有应用拒绝'), findsNothing);
    expect(find.textContaining('也曾成功解密'), findsNothing);
    expect(find.textContaining('自有应用的调试版本'), findsNothing);
    expect(find.textContaining('源站拒绝了代理连接'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
