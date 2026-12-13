import 'dart:convert';

import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:procs/gateway.dart';
import 'package:procs/main.dart';
import 'package:procs/mcp_config.dart';

const _origin = 'http://127.0.0.1:37124';
const _url = '$_origin/mcp';
final _token = 'a' * 64;

class _Engine extends Gateway {
  _Engine({bool remote = false})
    : super(Uri.parse(_origin), 'f' * 64, pin: remote ? 'paired' : '');

  final changes = <bool>[];
  bool enabled = true, fail = false;
  int reads = 0;
  String key = _token, url = _url;

  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (path == '/procs/status') {
      return <String, dynamic>{'mcp': enabled, 'port': 0, 'mode': 'rule'};
    }
    if (path == '/procs/dashboard') return <String, dynamic>{'uptime': 0};
    if (path != '/procs/mcp') throw StateError('Unexpected $path');
    reads++;
    if (fail) throw Exception('private diagnostic $key');
    if (method == 'POST') {
      enabled = (body as Json)['enabled'];
      changes.add(enabled);
    }
    return <String, dynamic>{
      'enabled': enabled,
      if (enabled) ...{'url': url, 'token': key},
    };
  }
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<List<String>> _show(
  WidgetTester t,
  _Engine g, {
  double width = 1100,
  bool workbench = false,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, 840);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(g.close);
  final copies = <String>[];
  final messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      copies.add(call.arguments['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  await t.pumpWidget(
    workbench
        ? FlowLensApp(gateway: g)
        : MaterialApp(home: McpConfigPage(gateway: g)),
  );
  await t.pumpAndSettle();
  return copies;
}

void main() {
  test('Every client uses the runtime URL and independent Bearer header', () {
    for (final client in McpClient.values) {
      final text = client.render(_url, _token);
      if (client == McpClient.codex) {
        expect(
          text,
          '[mcp_servers.flowlens]\nurl = "$_url"\n'
          'http_headers = { Authorization = "Bearer $_token" }',
        );
        continue;
      }
      if (client == McpClient.deepSeek) {
        expect(
          text,
          contains('transport: streamable-http\n        url: "$_url"'),
        );
        expect(
          text,
          contains('headers:\n          Authorization: "Bearer $_token"'),
        );
        continue;
      }
      final json = jsonDecode(text);
      final Json server = switch (client) {
        McpClient.vsCode => json['servers']['flowlens'],
        McpClient.openCode => json['mcp']['servers']['flowlens'],
        McpClient.openCodeV1 => json['mcp']['flowlens'],
        McpClient.generic => json,
        _ => json['mcpServers']['flowlens'],
      };
      final field = switch (client) {
        McpClient.cherry => 'baseUrl',
        McpClient.windsurf || McpClient.antigravity => 'serverUrl',
        _ => 'url',
      };
      expect(server[field], _url, reason: client.label);
      expect(server['headers'], {'Authorization': 'Bearer $_token'});
      expect(server.containsKey('command'), isFalse);
    }
  });

  testWidgets('Settings can reopen MCP without replacing credentials', (
    t,
  ) async {
    final g = _Engine()..enabled = false;
    await _show(t, g, workbench: true);
    await _tap(t, find.byKey(const ValueKey('nav-7')));
    final settings = find.text('本机 MCP · 只读');
    await t.scrollUntilVisible(
      settings,
      400,
      scrollable: find
          .descendant(
            of: find.byType(ListView).last,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await _tap(t, settings);
    expect(find.byType(McpConfigPage), findsOneWidget);
    expect(g.changes, [true]);
    await t.pageBack();
    await t.pumpAndSettle();
    await _tap(t, find.text('MCP 客户端配置'));
    expect(find.text(_url), findsOneWidget);
    expect(g.changes, [true]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Desktop templates, masking, and current credentials on copy', (
    t,
  ) async {
    final g = _Engine();
    final copies = await _show(t, g);
    for (final client in McpClient.values) {
      await _tap(t, find.text(client.label));
      expect(find.text(client.hint), findsOneWidget);
      expect(find.textContaining(_token), findsNothing);
      await _tap(t, find.text('复制完整配置'));
      expect(copies.last, client.render(_url, _token));
      expect(copies.last, isNot(contains(g.token)));
    }
    await _tap(t, find.byTooltip('显示令牌'));
    expect(find.textContaining(_token), findsOneWidget);
    await _tap(t, find.text('Codex'));
    expect(find.textContaining(_token), findsNothing);
    g.key = 'b' * 64;
    await _tap(t, find.text('复制完整配置'));
    expect(copies.last, McpClient.codex.render(_url, g.key));
    for (final label in ['复制地址', '复制令牌', '复制请求头']) {
      await _tap(t, find.text(label));
    }
    expect(copies.sublist(copies.length - 3), [
      _url,
      g.key,
      'Authorization: Bearer ${g.key}',
    ]);
    expect(g.changes, isEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets('Phone preview, enable, select a client and revoke access', (
    t,
  ) async {
    final g = _Engine()..enabled = false;
    final copies = await _show(t, g, width: 320);
    expect(find.textContaining('<端口>'), findsOneWidget);
    expect(g.changes, isEmpty);
    await _tap(t, find.text('本机 MCP · 只读'));
    await _tap(t, find.text('Claude Code'));
    await _tap(t, find.text('VS Code').last);
    await _tap(t, find.text('复制完整配置'));
    expect(copies.single, McpClient.vsCode.render(_url, _token));
    await _tap(t, find.text('本机 MCP · 只读'));
    expect(g.changes, [true, false]);
    expect(find.text(_url), findsNothing);
    expect(find.byTooltip('显示令牌'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Never copy stale credentials, a management key or foreign URL', (
    t,
  ) async {
    final g = _Engine();
    final copies = await _show(t, g);
    for (final invalidate in [
      () => g.enabled = false,
      () => g.key = g.token,
      () => g.url = 'http://example.com/mcp',
      () => g.fail = true,
    ]) {
      g
        ..enabled = true
        ..key = _token
        ..url = _url;
      await _tap(t, find.byTooltip('重新读取'));
      expect(find.text(_url), findsOneWidget);
      invalidate();
      await _tap(t, find.text('复制完整配置'));
      expect(copies, isEmpty);
      expect(find.text(_url), findsNothing);
      expect(find.textContaining(_token), findsNothing);
    }
    expect(find.textContaining('无法确认本机 MCP 状态'), findsOneWidget);
  });

  testWidgets('Paired clients cannot request MCP credentials', (t) async {
    final g = _Engine(remote: true);
    await _show(t, g);
    expect(find.text('仅限本机使用'), findsOneWidget);
    expect(g.reads, 0);
  });
}
