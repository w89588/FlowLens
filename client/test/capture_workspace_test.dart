import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _WorkspaceGateway extends Gateway {
  _WorkspaceGateway() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  final commands = <Json>[];
  bool enabled = false;
  Json filter = {};
  Json archive = {'mode': 'all', 'filter': {}, 'days': 0, 'maxMiB': 0};
  String? group;
  int overflow = 0;
  final reads = <String>[];
  Json request = {}, response = {}, image = {};
  final sends = <Json>[], templates = <Json>[], environments = <Json>[];
  bool compare = false;
  Future<Json> Function(Json)? onQuery, onClean;
  Json message(String id) => {
    'id': id,
    'seq': id == 'one' ? 2 : 1,
    'duration': id == 'one' ? 40 : 85,
    'request': {
      'method': 'GET',
      'url': 'https://$id.test/status',
      'body': '{"fixture":"$id"}',
      ...request,
    },
    'response': {
      'status': 200,
      'size': 200,
      ...response,
      if (compare) ...{
        'body':
            '{"item":"$id","access_token":"private-$id","nested":{"password":"hidden-$id"}}',
        'headers': {
          'Set-Cookie': 'danger-$id',
          'Content-Type': 'application/json',
        },
      },
    },
  };
  Json get stream => {
    'id': 's1',
    'url': 'https://one.test/events',
    'status': 'open',
    'kind': 'sse',
    'messageCount': 1,
    'messages': <Json>[
      {
        'data': 'test event',
        'direction': 'inbound',
        'timestamp': '2026-01-01',
        'size': 10,
      },
    ],
  };
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    reads.add(path);
    switch (Uri.parse(path).path) {
      case '/flowlens/status':
        return {
          'port': 17891,
          'mode': 'rule',
          'capture': {'mode': 'all'},
        };
      case '/flowlens/filters':
        if (method == 'POST') filter = body as Json;
        return filter;
      case '/flowlens/history':
        return <Json>[
          {
            'id': 1,
            'target': 'one.test:443',
            'flow': 'one',
            'process': 'browser.exe',
          },
        ];
      case '/api/sessions':
        return <Json>[message('one'), message('two')];
      case '/api/compose':
        sends.add(body as Json);
        return {'flowId': sends.length == 1 ? 'one' : 'two'};
      case '/api/sessions/one':
        return message('one');
      case '/api/sessions/one/body':
        return image;
      case '/api/sessions/two':
        return message('two');
      case '/api/stream-sessions':
        return <Json>[stream];
      case '/api/stream-sessions/s1':
        return stream;
      case '/flowlens/workspace':
        final r = body as Json?;
        if (r != null) commands.add(r);
        if (r?['action'] == 'request-save') {
          templates.add({...r!['template'], 'id': 'saved'});
        }
        if (r?['action'] == 'env-save') {
          environments.add({...r!['environment'], 'id': 'env'});
        }
        if ([
          'collections',
          'request-save',
          'env-save',
        ].contains(r?['action'])) {
          return <String, dynamic>{
            'requests': templates,
            'environments': environments,
          };
        }
        if (r?['action'] == 'request-preview') {
          return <String, dynamic>{
            'url': 'https://unit.test/v2/items',
            'method': 'GET',
          };
        }
        if (r?['action'] == 'enable') enabled = r!['enabled'];
        if (r?['action'] == 'policy') archive = r!['policy'];
        if (r?['action'] == 'favorite') {
          group = r!['group'] == '' ? null : r['group'];
        }
        if (r?['action'] == 'favorites' || r?['action'] == 'favorite') {
          return <String, dynamic>{
            'pins': {if (group != null) 'one': group},
            'groups': {?group: 1},
          };
        }
        if (r?['action'] == 'processes') return ['browser.exe'];
        if (r?['action'] == 'clean' && onClean != null) return onClean!(r!);
        if (r?['action'] == 'list') {
          if (onQuery != null) return onQuery!(r!);
          return <String, dynamic>{
            'rows': <Json>[
              {
                ...message('one'),
                'key': 'archive',
                'at': 1700000000000,
                if (group != null) 'group': group,
              },
            ],
            'total': 1,
            'size': 30,
          };
        }
        if (r?['action'] == 'read') return message('one');
        return <String, dynamic>{
          'projects': <Json>[],
          'enabled': enabled,
          'warning': '',
          'policy': archive,
          'storage': {'count': 1, 'overflow': overflow, 'capacity': 2048},
        };
      default:
        return <Json>[];
    }
  }
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target.first);
  await t.pumpAndSettle();
  await t.tap(target.first);
  await t.pumpAndSettle();
}

Future<void> _press(WidgetTester t, String label) => _tap(t, find.text(label));
Future<_WorkspaceGateway> _open(
  WidgetTester t,
  double width, [
  _WorkspaceGateway? fixture,
]) async {
  t.view.physicalSize = Size(width, 860);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  final api = fixture ?? _WorkspaceGateway();
  addTearDown(api.close);
  await t.pumpWidget(FlowLensApp(gateway: api, captureOnly: true));
  await t.pumpAndSettle();
  return api;
}

void main() {
  testWidgets('多选、标色、域名分组、耗时对比与 JSON 搜索', (t) async {
    await _open(t, 1400);
    await _press(t, 'HTTP');
    await _press(t, '不分组');
    await _press(t, '域名分组');
    expect(find.text('one.test  ·  1'), findsOneWidget);
    await _press(t, '多选');
    await _press(t, '全选');
    await _tap(t, find.byTooltip('标为蓝色'));
    await _press(t, '对比两条请求');
    expect(find.textContaining('+45 ms'), findsOneWidget);
    expect(find.text('请求/body/fixture'), findsOneWidget);
    await t.enterText(find.byType(TextField).last, 'fixture');
    await t.pumpAndSettle();
    expect(find.text('请求/url'), findsNothing);
    expect(find.text('请求/body/fixture'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await _press(t, '完成 (2)');
    await _press(t, 'https://one.test/status');
    await _tap(t, find.byTooltip('查看 JSON 树'));
    await t.enterText(find.byType(TextField).last, 'fixture');
    await t.pumpAndSettle();
    expect(find.text('/body/fixture'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('小屏工作台开启本机存档需要明确同意并可查看流式消息', (t) async {
    final api = await _open(t, 360);
    await _press(t, '本地历史');
    await _tap(t, find.byType(Switch));
    expect(api.enabled, false);
    await _press(t, '开启存档');
    expect(api.enabled, true);
    await _press(t, 'https://one.test/status');
    expect(find.text('JSON 树'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    await _press(t, '流式');
    await _press(t, 'https://one.test/events');
    expect(find.text('test event'), findsOneWidget);
    await _tap(t, find.byTooltip('暂停滚动'));
    expect(find.textContaining('已暂停显示'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('选择进程并保存项目方案', (t) async {
    final api = await _open(t, 1300);
    await _press(t, '过滤');
    await _tap(t, find.byTooltip('选择包含进程'));
    await _tap(t, find.widgetWithText(CheckboxListTile, 'browser.exe'));
    await _press(t, '选择 (1)');
    await _press(t, '应用过滤');
    expect(api.filter['apps'], ['browser.exe']);
    await _press(t, '项目方案');
    await _press(t, '保存当前方案');
    await t.enterText(find.byType(TextFormField).last, 'fixture');
    await _press(t, '保存');
    expect(api.commands.last['action'], 'save');
    expect(api.commands.last['filter']['apps'], ['browser.exe']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('保存策略复制为独立快照，改动显示条件不改变存档，降低上限需要确认', (t) async {
    final api = await _open(
      t,
      1300,
      _WorkspaceGateway()
        ..filter = {
          'hosts': ['one.test'],
        }
        ..overflow = 3,
    );
    await _press(t, 'HTTP');
    await _press(t, '本地历史');
    await _tap(t, find.textContaining('溢出 3'));
    expect(find.textContaining('队列溢出'), findsOneWidget);
    await _press(t, '关闭');
    await _press(t, '保存策略');
    await _press(t, '仅匹配条件');
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, '保存策略'))
          .onPressed,
      isNull,
    );
    await _press(t, '复制显示条件');
    await _press(t, '编辑保存条件');
    await t.enterText(
      find.byKey(const ValueKey('capture-filter-excludePaths')),
      '/internal',
    );
    await _press(t, '使用条件');
    await t.enterText(find.byType(TextFormField).last, '30');
    await _tap(t, find.widgetWithText(FilledButton, '保存策略'));
    expect(api.archive['mode'], 'all');
    await _press(t, '确认应用');
    expect(api.archive['mode'], 'matched');
    expect(api.archive['days'], 30);
    expect(api.archive['filter']['hosts'], ['one.test']);
    expect(api.archive['filter']['excludePaths'], ['/internal']);
    expect(api.enabled, false);
    expect(api.filter, {
      'hosts': ['one.test'],
    });
    api.filter = {
      'hosts': ['two.test'],
    };
    await _tap(t, find.byTooltip('刷新'));
    expect(find.text('https://one.test/status'), findsNothing);
    expect(api.archive['filter']['hosts'], ['one.test']);
    expect(api.commands.where((v) => v['action'] == 'policy').length, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('小屏存档收藏与搜索，搜索结果不会显示整段日期清理按钮', (t) async {
    final api = await _open(t, 360);
    await _press(t, '本地历史');
    await _tap(t, find.byTooltip('收藏到分组'));
    await t.enterText(find.byType(TextFormField).last, '测试接口');
    await _press(t, '保存收藏');
    expect(api.group, '测试接口');
    expect(
      api.commands.firstWhere((v) => v['action'] == 'favorite')['key'],
      'archive',
    );
    await t.enterText(find.byType(TextField).last, 'one.test');
    await _tap(t, find.byTooltip('搜索存档'));
    expect(api.commands.last['search'], 'one.test');
    expect(find.text('清理所选日期'), findsNothing);
    await t.pageBack();
    await t.pumpAndSettle();
    await _press(t, '收藏夹');
    expect(api.commands.last['favorites'], true);
    await _press(t, '全部分组 ▾');
    await _press(t, '测试接口');
    expect(api.commands.last['group'], '测试接口');
    await _tap(t, find.byTooltip('管理收藏'));
    await _press(t, '取消收藏');
    expect(api.group, isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('桌面分栏预览编码表单与静态 HTML，统计只按接口聚合', (t) async {
    final api = await _open(
      t,
      1400,
      _WorkspaceGateway()
        ..request = {
          'body': 'name=one+two&name=%E4%B8%AD%E6%96%87',
          'headers': {
            'content-type': 'application/x-www-form-urlencoded;charset=utf-8',
          },
        }
        ..response = {
          'headers': {'Content-Type': 'text/html'},
          'status': 500,
          'body': '<p>仅本地文本</p><script>unsafeCall()</script><img src="https://not-requested.test/a">',
        },
    );
    await _press(t, 'HTTP');
    await _press(t, '接口统计');
    expect(find.textContaining('P95 40 ms'), findsOneWidget);
    expect(find.textContaining('失败 1 次'), findsNWidgets(2));
    await _press(t, '关闭');
    await _press(t, 'https://one.test/status');
    await _press(t, '并排查看');
    expect(
      find.textContaining('name  =  one two\nname  =  中文'),
      findsOneWidget,
    );
    expect(find.text('仅本地文本'), findsOneWidget);
    expect(find.textContaining('unsafeCall'), findsNothing);
    expect(api.reads.any((s) => s.contains('not-requested')), false);
    await _tap(t, find.text('原文').last);
    expect(find.textContaining('unsafeCall'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('移动端 XML 文本与图片按需读取，手机路由菜单保留长按多选', (t) async {
    final api = await _open(
      t,
      360,
      _WorkspaceGateway()
        ..request = {
          'body': '<r><name>fixture</name></r>',
          'headers': {'Content-Type': 'application/xml'},
        }
        ..response = {
          'headers': {'Content-Type': 'image/png'},
        }
        ..image = {'base64': 'aW52YWxpZA=='},
    );
    await _press(t, 'HTTP');
    await _tap(t, find.byTooltip('路由操作'));
    expect(find.text('路由与时序'), findsOneWidget);
    await t.tapAt(const Offset(5, 5));
    await t.pumpAndSettle();
    await t.longPress(find.text('https://one.test/status'));
    await t.pumpAndSettle();
    await _press(t, '完成 (1)');
    await _press(t, 'https://one.test/status');
    await _press(t, '报文预览');
    expect(find.textContaining('<r>\n  <name>fixture'), findsOneWidget);
    await _press(t, '响应');
    expect(api.reads.any((s) => s.contains('/body?')), false);
    await _press(t, '加载图片预览');
    expect(api.reads.where((s) => s.contains('/body?')), [
      '/api/sessions/one/body?source=response',
    ]);
    expect(find.textContaining('无法预览'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('图片预览仅从当前内核按需读取，收藏显示当前分组', (t) async {
    final api = await _open(
      t,
      1400,
      _WorkspaceGateway()
        ..response = {
          'headers': {'Content-Type': 'image/png'},
        }
        ..image = {
          'base64': 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        },
    );
    await _press(t, 'HTTP');
    await _press(t, 'https://one.test/status');
    await _press(t, '收藏到分组');
    await _press(t, '保存收藏');
    expect(
      api.commands.firstWhere((v) => v['action'] == 'favorite')['id'],
      'one',
    );
    expect(find.text('常用'), findsOneWidget);
    await _press(t, '并排查看');
    await _press(t, '加载图片预览');
    expect(find.byType(Image), findsOneWidget);
    expect(
      t.widget<Image>(find.byType(Image)).image,
      isNot(isA<NetworkImage>()),
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('历史检索先过滤再分页，清理确认仍显示全部存档数量', (t) async {
    final api = _WorkspaceGateway();
    api.filter = {
      'excludeHosts': ['blocked.test'],
    };
    api.onQuery = (q) async {
      final start = q['cursor'] == '';
      return <String, dynamic>{
        'rows': <Json>[
          for (int i = 0; i < (start ? 30 : 1); i++)
            {
              ...api.message(start ? 'blocked' : 'visible'),
              'key': 'k$i',
              'at': 1734567890000 - i,
            },
        ],
        'total': 31,
        'size': 30,
        'more': start,
        'remaining': start ? 1 : 0,
        'anchor': 'anchor',
        'cursor': start ? 'next' : 'end',
      };
    };
    await _open(t, 1400, api);
    await _press(t, '本地历史');
    expect(find.text('https://blocked.test/status'), findsNothing);
    expect(find.text('https://visible.test/status'), findsOneWidget);
    expect(find.textContaining('共 1 条'), findsOneWidget);
    expect(api.commands.where((q) => q['action'] == 'list'), hasLength(2));
    await _press(t, '清理所选日期');
    expect(find.textContaining('当前 31 条'), findsOneWidget);
    await _press(t, '取消');
    expect(api.commands.where((q) => q['action'] == 'clean'), isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('检索过程中变更排除条件不得展示前次结果', (t) async {
    final api = _WorkspaceGateway();
    api.onQuery = (q) async {
      api.filter = {
        'excludeHosts': ['blocked.test'],
      };
      return <String, dynamic>{
        'rows': <Json>[
          {...api.message('blocked'), 'key': 'k', 'at': 1734567890000},
        ],
        'total': 1,
        'size': 30,
        'more': false,
        'remaining': 0,
        'anchor': 'anchor',
        'cursor': 'done',
      };
    };
    await _open(t, 1400, api);
    await _press(t, '本地历史');
    expect(find.text('https://blocked.test/status'), findsNothing);
    expect(find.textContaining('检索期间显示策略已变更'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('稀疏查找按游标拼页，滚动写入不影响前后翻页基准', (t) async {
    final api = await _open(t, 1300);
    await _press(t, '本地历史');
    api.onQuery = (q) async {
      expect(q['progressive'], true);
      final cursor = q['cursor'];
      if (cursor != '') expect(q['anchor'], 'top');
      if (cursor == 'early') expect(q['limit'], 29);
      final ids = switch (cursor) {
        '' => ['hit-0'],
        'early' => [for (int i = 1; i < 30; i++) 'hit-$i'],
        _ => ['last'],
      };
      return <String, dynamic>{
        'anchor': 'top',
        'cursor': cursor == ''
            ? 'early'
            : cursor == 'early'
            ? 'older'
            : 'done',
        'total': 300,
        'remaining': cursor == 'older' ? 0 : 80,
        'more': cursor != 'older',
        'size': 30,
        'estimate': true,
        'rows': <Json>[
          for (final id in ids)
            {...api.message(id), 'key': id, 'at': 1700000000000},
        ],
      };
    };
    await t.enterText(find.byType(TextField).last, 'hit');
    await _tap(t, find.byTooltip('搜索存档'));
    expect(find.text('https://hit-0.test/status'), findsOneWidget);
    expect(find.textContaining('已匹配 30 条'), findsOneWidget);
    await _tap(t, find.byTooltip('下一页'));
    expect(find.text('https://last.test/status'), findsOneWidget);
    expect(find.textContaining('共 31 条'), findsOneWidget);
    await _tap(t, find.byTooltip('上一页'));
    expect(find.text('https://hit-0.test/status'), findsOneWidget);
    expect(api.commands.last['anchor'], 'top');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('手机端可停止检索与分批清理，不继续请求下一批', (t) async {
    final api = await _open(t, 360);
    await _press(t, '本地历史');
    final query = Completer<Json>();
    api.onQuery = (q) => query.future;
    await t.enterText(find.byType(TextField).last, 'rare');
    await t.tap(find.byTooltip('搜索存档'));
    await t.pump();
    await t.tap(find.text('停止搜索'));
    await t.pump();
    query.complete({
      'more': true,
      'cursor': 'a',
      'anchor': 'c',
      'rows': <Json>[],
    });
    await t.pumpAndSettle();
    expect(find.textContaining('已停止检索'), findsOneWidget);
    expect(api.commands.where((q) => q['search'] == 'rare').length, 1);
    api.onQuery = null;
    await _tap(t, find.byTooltip('清除搜索'));
    final clean = Completer<Json>();
    api.onClean = (q) => clean.future;
    await _press(t, '清理所选日期');
    await t.tap(find.text('清理'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('停止清理'));
    await t.pump();
    clean.complete({
      'total': 24,
      'remaining': 300,
      'more': true,
      'anchor': 'stamp',
    });
    await t.pumpAndSettle();
    expect(api.commands.where((q) => q['action'] == 'clean').length, 1);
    expect(find.textContaining('已停止清理'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('本机集合从捕获仅提取站点与方法，保存不触发重发', (t) async {
    final api = await _open(
      t,
      1400,
      _WorkspaceGateway()
        ..request = {
          'url': 'https://private:pw@one.test/login/secret?access_token=private#auth',
          'body': 'private-body',
          'headers': {'Authorization': 'private', 'Cookie': 'cookie'},
        },
    );
    await _press(t, 'HTTP');
    await _tap(t, find.textContaining('one.test/login'));
    await _press(t, '请求集合');
    await _press(t, '从当前请求创建');
    await t.enterText(find.byKey(const ValueKey('book-name')), '测试站点');
    await _press(t, '保存模板');
    expect(api.sends, isEmpty);
    expect(api.templates.single, {
      'name': '测试站点',
      'url': 'https://one.test/',
      'method': 'GET',
      'group': '默认分组',
      'id': 'saved',
    });
    expect(api.commands.toString(), isNot(contains('private')));
    await t.pumpWidget(const SizedBox());
  });
  for (final width in [320.0, 360.0]) {
    testWidgets('小屏 $width 新建环境、预览取消、逐次确认及响应差异脱敏', (t) async {
      final api = await _open(
        t,
        width,
        _WorkspaceGateway()
          ..compare = true
          ..templates.add({
            'id': 'req',
            'group': '测试',
            'name': '列表',
            'url': '{{baseUrl}}/{{version}}/items',
            'method': 'GET',
          }),
      );
      await _press(t, '请求集合');
      await _tap(t, find.byTooltip('新建环境'));
      await t.enterText(find.byKey(const ValueKey('book-name')), '测试环境');
      await t.enterText(
        find.byKey(const ValueKey('book-baseUrl')),
        'https://unit.test',
      );
      await t.enterText(find.byKey(const ValueKey('book-version')), 'v2');
      await _press(t, '保存环境');
      expect(api.environments.single['baseUrl'], 'https://unit.test');
      expect(api.sends, isEmpty);
      await _press(t, '预览');
      expect(api.commands.last['environmentID'], 'env');
      expect(find.text('GET  https://unit.test/v2/items'), findsOneWidget);
      await _press(t, '取消');
      expect(api.sends, isEmpty);
      for (final i in [1, 2]) {
        await _press(t, '预览');
        await _press(t, '发送一次');
        expect(api.sends.length, i);
        expect(api.sends.last, {
          'url': 'https://unit.test/v2/items',
          'method': 'GET',
          'headers': [],
          'body': '',
          'viaPipeline': true,
        });
      }
      await _press(t, '比较最近两次响应');
      expect(find.text('响应对比'), findsOneWidget);
      expect(find.text('响应/body/item'), findsOneWidget);
      expect(find.textContaining('private-'), findsNothing);
      expect(find.textContaining('danger-'), findsNothing);
      expect(find.textContaining('hidden-'), findsNothing);
      expect(api.sends.length, 2);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('320 宽详情直接创建模板，返回后只比较选中的响应', (t) async {
    final api = await _open(t, 320, _WorkspaceGateway()..compare = true);
    await _press(t, 'HTTP');
    await _press(t, 'https://one.test/status');
    await _press(t, '存为模板');
    expect(find.textContaining('仅提取方法和站点'), findsOneWidget);
    await _press(t, '取消');
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tapAt(const Offset(8, 8));
    await t.pumpAndSettle();
    await _press(t, '多选');
    await _press(t, '全选');
    await _press(t, '只比较响应');
    expect(find.text('响应/body/item'), findsOneWidget);
    expect(find.textContaining('private-'), findsNothing);
    expect(api.sends, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
}
