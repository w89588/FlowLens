import 'dart:convert';

import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';
import 'package:flowlens/mcp_config.dart';

const _origin = 'http://127.0.0.1:37124';
const _url = '$_origin/mcp';
final _token = 'a' * 64;

class _Engine extends Gateway {
  _Engine({bool remote = false, this.hasMcp = true})
    : super(Uri.parse(_origin), 'f' * 64, pin: remote ? 'paired' : '');

  final bool hasMcp;
  @override
  bool get supportsMcp => hasMcp && !remote;
  final changes = <bool>[];
  String mode = 'read';
  Json? pending;
  bool? decision;
  int revision = 1;
  bool enabled = true, fail = false;
  int reads = 0;
  String key = _token, url = _url;

  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (path == '/flowlens/status') {
      return <String, dynamic>{
        if (hasMcp) 'mcp': enabled,
        'port': 0,
        'mode': 'rule',
      };
    }
    if (path == '/flowlens/dashboard') return <String, dynamic>{'uptime': 0};
    if (path == '/flowlens/mcp/pending') {
      return {'request': pending};
    }
    if (path == '/flowlens/mcp/decision') {
      decision = (body as Json)['allow'];
      pending = null;
      return {};
    }
    if (path == '/flowlens/mcp/history') {
      return {
        'items': [
          {
            'Tool': 'set_capture_scope',
            'Write': true,
            'Started': 10000,
            'Mode': 'ask',
            'Status': '已拒绝',
            'Group': '流量会话',
            'Details': 'mode=all',
            'Duration': 56,
            'Decision': '',
          },
        ],
      };
    }
    if (path != '/flowlens/mcp' && path != '/flowlens/mcp/permissions') {
      throw StateError('Unexpected $path');
    }
    reads++;
    if (fail) throw Exception('private diagnostic $key');
    if (path == '/flowlens/mcp/permissions') {
      final update = body as Json;
      if (method != 'POST' || update['revision'] != '$revision' || !enabled) {
        throw StateError('stale revision');
      }
      mode = update['mode'];
      revision++;
    } else if (method == 'POST') {
      enabled = (body as Json)['enabled'];
      if (!enabled) mode = 'read';
      changes.add(enabled);
    }
    return <String, dynamic>{
      'enabled': enabled,
      if (enabled) ...{
        'url': url,
        'token': key,
        'revision': '$revision',
        'mode': mode,
        'groups': [
          for (final (id, title, tool) in [
            ('read', '查看与分析', 'get_status'),
            ('sessions', '流量会话', 'set_capture_scope'),
            ('breakpoints', '断点', 'save_breakpoint'),
            ('network', '发送与重放', 'send_request'),
          ])
            <String, dynamic>{
              'id': id,
              'title': title,
              'description': '工具权限说明',
              'tools': [tool],
            },
        ],
      },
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

  testWidgets('Android settings omit MCP while retaining HTTPS debugging', (
    t,
  ) async {
    final g = _Engine(hasMcp: false);
    await _show(t, g, workbench: true);
    await _tap(t, find.byKey(const ValueKey('nav-7')));
    await t.scrollUntilVisible(
      find.text('HTTPS 调试与证书'),
      400,
      scrollable: find
          .descendant(
            of: find.byType(ListView).last,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('HTTPS 调试与证书'), findsOneWidget);
    expect(find.textContaining('MCP'), findsNothing);
    expect(g.reads, 0);
    expect(g.changes, isEmpty);
    await t.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Settings can reopen MCP without replacing credentials', (
    t,
  ) async {
    final g = _Engine()..enabled = false;
    await _show(t, g, workbench: true);
    await _tap(t, find.byKey(const ValueKey('nav-7')));
    final settings = find.text('MCP 客户端配置');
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
    expect(find.textContaining('本机 MCP'), findsNothing);
    await _tap(t, settings);
    await _tap(t, find.text('本机 MCP'));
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

  testWidgets(
    'Narrow desktop preview, enable, select a client and revoke access',
    (t) async {
      final g = _Engine()..enabled = false;
      final copies = await _show(t, g, width: 320);
      expect(find.textContaining('<端口>'), findsOneWidget);
      expect(g.changes, isEmpty);
      await _tap(t, find.text('本机 MCP'));
      await _tap(t, find.text('Claude Code'));
      await _tap(t, find.text('VS Code').last);
      await _tap(t, find.text('复制完整配置'));
      expect(copies.single, McpClient.vsCode.render(_url, _token));
      await _tap(t, find.text('本机 MCP'));
      expect(g.changes, [true, false]);
      expect(find.text(_url), findsNothing);
      expect(find.byTooltip('显示令牌'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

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

  testWidgets(
    'Main window prompts for individual calls and dismisses stale requests',
    (t) async {
      final g = _Engine();
      await _show(t, g, workbench: true);
      for (final choice in ['拒绝', '仅允许本次', '撤销']) {
        g.decision = null;
        g.pending = {
          'ID': choice,
          'Group': '流量会话',
          'Tool': 'set_capture_scope',
          'Details': 'mode=all',
          'Until': DateTime.now().millisecondsSinceEpoch + 60000,
        };
        await t.pump(const Duration(seconds: 1));
        await t.pumpAndSettle();
        expect(find.textContaining('set_capture_scope'), findsOneWidget);
        expect(find.text('mode=all'), findsOneWidget);
        if (choice == '撤销') {
          g.pending = null;
          await t.pump(const Duration(seconds: 1));
          await t.pumpAndSettle();
        } else {
          await _tap(t, find.text(choice));
        }
        expect(g.decision, choice == '仅允许本次');
        expect(find.text('允许本次 MCP 写入？'), findsNothing);
      }
      await t.pumpWidget(const SizedBox());
    },
  );

  for (final width in [320.0, 1100.0]) {
    testWidgets('MCP grants are explicit and revocable at width $width', (
      t,
    ) async {
      final g = _Engine();
      final copies = await _show(t, g, width: width);
      expect(find.text('只读'), findsOneWidget);
      await _tap(t, find.text('管理权限'));
      await _tap(t, find.text('完全访问'));
      await _tap(t, find.text('取消'));
      expect(g.mode, 'read');
      for (final m in {'询问': 'ask', '完全访问': 'full', '只读': 'read'}.entries) {
        await _tap(t, find.text('管理权限'));
        await _tap(t, find.text(m.key).last);
        await _tap(t, find.text('保存权限'));
        expect(g.mode, m.value);
        expect(find.text(m.key), findsOneWidget);
      }
      await _tap(t, find.text('调用历史'));
      expect(find.textContaining('set_capture_scope'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'other');
      await t.pumpAndSettle();
      expect(find.textContaining('set_capture_scope'), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      await _tap(t, find.text('管理权限'));
      await _tap(t, find.text('完全访问'));
      g.revision++;
      await _tap(t, find.text('保存权限'));
      expect(find.textContaining('权限保存未确认'), findsOneWidget);
      expect(g.mode, 'read');
      expect(find.textContaining(g.key), findsNothing);
      expect(copies, isEmpty);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('Paired clients cannot request MCP credentials', (t) async {
    final g = _Engine(remote: true);
    await _show(t, g);
    expect(find.text('仅限本机使用'), findsOneWidget);
    expect(g.reads, 0);
  });
}
