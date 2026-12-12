part of 'main.dart';

extension _DebugTools on _Desk {
  Future<void> compose([String? id]) async {
    try {
      final Json seed = id == null
          ? {'url': 'https://', 'method': 'GET', 'headers': []}
          : await api.read('/api/sessions/$id/compose');
      if (!mounted) return;
      if (id != null && (viewID != id || _visibleRow(id) == null)) return;
      if (seed['bodyBinary'] == true || seed['bodyTooLarge'] == true) {
        notify('无法安全重发二进制或已截断的请求体');
        return;
      }
      final spec = {
        'method': seed['method'],
        'url': seed['url'],
        'headers': seed['headers'] ?? [],
        'body': seed['body'] ?? '',
        'viaPipeline': true,
      };
      final v = await form(
        id == null ? '构造请求' : '编辑后重发',
        {'请求 JSON': pretty.convert(spec)},
        long: {'请求 JSON'},
        action: '发送',
        hint: '请求头使用 [名称, 值] 数组。发送将访问目标服务，可能产生实际业务操作。',
      );
      if (v == null) return;
      if (id != null && (viewID != id || _visibleRow(id) == null)) return;
      final Json req = jsonDecode(v['请求 JSON']);
      if (id != null) req['fromId'] = id;
      await perform(() async {
        await api.post('/api/compose', req);
        if (!mounted) return;
        // The detail sheet listens for selection changes and dismisses itself.
        // Popping the navigator here could close the capture window instead.
        if (id != null && viewID == id) update(_dropDetail);
        pickView(1);
        notify('请求已发出');
      });
    } catch (e) {
      notify('$e');
    }
  }

  Future<void> breakRule([String url = '', Json? old]) async {
    final v = await form('断点条件', {
      'URL': url,
      '请求前': old?['onRequest'] ?? true,
      '响应后': old?['onResponse'] ?? false,
    }, hint: '可填写部分 URL 或用 * 匹配。暂停中的流量会显示在断点页。');
    if (v == null) return;
    final b = {
      'url': v['URL'].trim(),
      'onRequest': v['请求前'],
      'onResponse': v['响应后'],
      'enabled': true,
    };
    await perform(() async {
      if (old == null) {
        await api.post('/api/breakpoints/rules', b);
      } else {
        await api.read(
          '/api/breakpoints/rules/${old['id']}',
          method: 'PUT',
          body: b,
        );
      }
      notify('断点已保存');
    });
  }

  Future<void> rule([Json? old]) async {
    final sample =
        old ??
        {
          'name': '本地 Mock',
          'enabled': true,
          'logicOperator': 'AND',
          'priority': 0,
          'conditions': [
            {
              'type': 'url_path',
              'operator': 'contains',
              'value': '/api/example',
            },
          ],
          'actions': [
            {
              'type': 'auto_respond',
              'parameters': {
                'response': {
                  'status': 200,
                  'body': '{"ok":true}',
                  'contentType': 'application/json',
                },
              },
            },
          ],
        };
    final v = await form(
      '调试规则',
      {'规则 JSON': pretty.convert(sample)},
      long: {'规则 JSON'},
      hint: '使用 Sniffy 规则格式。条件支持 URL、路径、方法和请求头。动作包括 auto_respond、block、modify_headers 和 modify_status。',
    );
    if (v == null) return;
    await perform(() async {
      final Json data = jsonDecode(v['规则 JSON']);
      if (old == null) {
        await api.post('/api/intercept/rules', data);
      } else {
        await api.read(
          '/api/intercept/rules/${old['id']}',
          method: 'PUT',
          body: data,
        );
      }
    });
  }

  Future<void> plugin([Json? old]) async {
    try {
      final String src = old == null
          ? 'function onRequest(flow) {\n  // 仅处理授权调试的目标\n}\n'
          : (await api.read('/api/plugins/${old['id']}/source'))['source'];
      if (!mounted) return;
      final v = await form(
        old?['name'] ?? '新建插件',
        {
          if (old == null) ...{'插件 ID': '', '名称': ''},
          'JavaScript': src,
        },
        long: {'JavaScript'},
        hint: '插件 ID 使用小写字母、数字、下划线或短横线。已开启的插件保存后立即生效。只运行可信脚本。',
      );
      if (v == null) return;
      await perform(() async {
        if (old == null) {
          await api.post('/api/plugins', {
            'manifest': {
              'id': v['插件 ID'].trim(),
              'name': v['名称'],
              'version': '1.0.0',
              'enabled': false,
            },
            'source': v['JavaScript'],
          });
        } else {
          await api.read(
            '/api/plugins/${old['id']}/source',
            method: 'PUT',
            body: {'source': v['JavaScript']},
          );
        }
      });
    } catch (e) {
      notify('$e');
    }
  }

  Future<void> editPaused(Json b) async {
    final v = await form(
      '编辑后放行',
      {'当前报文': pretty.convert(b), '修改内容': '{}'},
      long: {'当前报文', '修改内容'},
      action: '应用并放行',
      hint: '上方为参考快照，修改内容使用 JSON，例如 {"request":{"body":"test"}}。留空对象原样放行。',
    );
    if (v == null) return;
    await perform(() async {
      await api.post(
        '/api/breakpoints/${b['id']}/resume',
        jsonDecode(v['修改内容']),
      );
    });
  }

  Widget tools() {
    final prefix = [
      '',
      '',
      '',
      '/api/intercept/rules',
      '/api/breakpoints/rules',
      '/api/plugins',
    ][page];
    return pageBody([
      if (page == 3 && !remote)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: working ? null : projects,
            icon: const Icon(Icons.folder_outlined, size: 18),
            label: const Text('项目与过滤方案'),
          ),
        ),
      if (page == 4) ...[
        heading('等待处理  ·  ${paused.length}'),
        for (final b in paused)
          box([
            SelectableText(b['request']?['url'] ?? b['id'], style: mono),
            space,
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: () =>
                      command('/api/breakpoints/${b['id']}/resume'),
                  child: const Text('放行'),
                ),
                TextButton(
                  onPressed: () => editPaused(b),
                  child: const Text('编辑后放行'),
                ),
                TextButton(
                  onPressed: () => command('/api/breakpoints/${b['id']}/abort'),
                  child: Text('阻断', style: TextStyle(color: context.fl.danger)),
                ),
              ],
            ),
          ]),
      ],
      Row(
        children: [
          heading(
            page == 3
                ? '改写与 Mock'
                : page == 4
                ? '断点条件'
                : 'JavaScript 插件',
          ),
          const Spacer(),
          FilledButton.icon(
            onPressed: () => page == 3
                ? rule()
                : page == 4
                ? breakRule()
                : plugin(),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('新建'),
          ),
        ],
      ),
      if (capture == 'off')
        Padding(
          padding: EdgeInsets.only(bottom: 14),
          child: Text('抓包已关闭。调试规则只对进入调试引擎的请求生效。', style: context.fl.compact),
        ),
      if (items.isEmpty) box([Text('暂无配置', style: context.fl.compact)]),
      for (final row in items)
        box([
          Row(
            children: [
              Expanded(
                child: Text(
                  row['name'] ?? row['url'] ?? row['id'],
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              Switch(
                value: row['enabled'] == true,
                onChanged: (b) async {
                  if (page == 5 &&
                      b &&
                      !await confirm('启用插件', '允许此脚本读取和修改调试范围内的请求与响应。', '启用')) {
                    return;
                  }
                  if (page == 5) {
                    await command(
                      '$prefix/${row['id']}/${b ? "enable" : "disable"}',
                    );
                  } else {
                    await command('$prefix/${row['id']}/toggle', {
                      'enabled': b,
                    });
                  }
                },
              ),
            ],
          ),
          Text(
            page == 4
                ? '${row['onRequest'] == true ? '请求前  ' : ''}${row['onResponse'] == true ? '响应后' : ''}'
                : page == 3
                ? '${(row['conditions'] as List?)?.length ?? 0} 个条件   ·   ${(row['actions'] as List?)?.length ?? 0} 个动作'
                : row['description'] ?? row['id'],
            style: context.fl.compact,
          ),
          Wrap(
            children: [
              TextButton(
                onPressed: () => page == 3
                    ? rule(row)
                    : page == 4
                    ? breakRule(row['url'], row)
                    : plugin(row),
                child: const Text('编辑'),
              ),
              if (page == 5)
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: const Text('插件详情与日志'),
                      content: SingleChildScrollView(
                        child: SelectableText(pretty.convert(row), style: mono),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(c),
                          child: const Text('关闭'),
                        ),
                      ],
                    ),
                  ),
                  child: const Text('详情与日志'),
                ),
              TextButton(
                onPressed: () async {
                  if (await confirm(
                    '删除配置',
                    '确定删除 ${row['name'] ?? row['url']}？',
                    '删除',
                  )) {
                    await perform(() async {
                      await api.read('$prefix/${row['id']}', method: 'DELETE');
                    });
                  }
                },
                child: Text('删除', style: TextStyle(color: context.fl.danger)),
              ),
            ],
          ),
        ]),
    ]);
  }
}
