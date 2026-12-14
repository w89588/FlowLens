import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _ReportMock extends Gateway {
  _ReportMock() : super(Uri.parse('http://127.0.0.1:1'), 'unused');
  bool cleared = false;
  String? exported;
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    expect(path, '/flowlens/report');
    if (method == 'POST') {
      expect((body as Json)['action'], 'clear');
      cleared = true;
    }
    return <String, dynamic>{
      'version': '0.8.0',
      'os': 'windows',
      'architecture': 'amd64',
      'running': true,
      'generatedAt': 1770000000000,
      'extra': 'do-not-export',
      'events': <Json>[
        if (!cleared) ...[
          {
            'action': '启动代理',
            'success': true,
            'at': 1770000000000,
            'error': 'do-not-export',
          },
          {'action': '更新订阅', 'success': false, 'at': 1770000000200},
        ],
      ],
    };
  }

  @override
  Future<String> saveDownload(String name, Uint8List out) async {
    expect(name, endsWith('.json'));
    exported = utf8.decode(out);
    return name;
  }
}

void main() {
  testWidgets('脱敏报告导出仅含白名单字段，清空前需确认', (t) async {
    final api = _ReportMock();
    addTearDown(api.close);
    await t.pumpWidget(MaterialApp(home: DiagnosticReportPage(gateway: api)));
    await t.pumpAndSettle();
    Future<void> tap(String name) async {
      await t.tap(find.text(name));
      await t.pumpAndSettle();
    }

    expect(find.text('启动代理'), findsOneWidget);
    await tap('仅失败');
    expect(find.text('启动代理'), findsNothing);
    expect(find.text('更新订阅'), findsOneWidget);
    await tap('导出报告');
    expect(api.exported, isNull);
    await tap('保存 JSON');
    expect(api.exported, isNot(contains('do-not-export')));
    expect(jsonDecode(api.exported!)['events'], hasLength(2));
    await tap('清空日志');
    expect(api.cleared, false);
    await tap('清空');
    expect(api.cleared, true);
    expect(find.text('更新订阅'), findsNothing);
  });
}
