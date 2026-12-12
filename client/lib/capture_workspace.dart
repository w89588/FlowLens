part of 'main.dart';

class _CaptureWorkspace {
  final marked = <String, Color>{};
  final selected = <String>{};
  bool multi = false;
  String group = '', order = 'newest';
  void reset() {
    multi = false;
    selected.clear();
    marked.clear();
  }
}

extension _CaptureToolbox on _Desk {
  Future<dynamic> _workspaceCall([Json? request]) => local!.read(
    '/procs/workspace',
    method: request == null ? 'GET' : 'POST',
    body: request,
  );

  Future<List<String>?> chooseRunningProcesses(List<String> initial) async {
    final choices = <String>{
      ...initial,
      for (final row in _sourceRows()) processName(row),
    }..remove('');
    if (!remote && Platform.isWindows) {
      try {
        final result = await _workspaceCall({'action': 'processes'});
        choices.addAll((result as List).cast<String>());
      } catch (_) {
        if (mounted) notify('进程列表暂不可用，仅显示流量中出现的应用');
      }
    }
    if (!mounted) return null;
    final names = choices.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final chosen = initial.map((s) => s.toLowerCase()).toSet();
    String query = '';
    return showDialog<List<String>>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) {
          final results = names
              .where((s) => s.toLowerCase().contains(query))
              .toList();
          return AlertDialog(
            insetPadding: const EdgeInsets.all(16),
            title: Text(!remote && Platform.isWindows ? '选择运行进程' : '选择已观察到的应用'),
            content: SizedBox(
              width: 520,
              height: 440,
              child: Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      hintText: '搜索进程或包名',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (s) =>
                        update(() => query = s.trim().toLowerCase()),
                  ),
                  space,
                  Expanded(
                    child: results.isEmpty
                        ? const Center(child: Text('暂无匹配的进程'))
                        : ListView.builder(
                            itemCount: results.length,
                            itemBuilder: (_, i) {
                              final name = results[i], key = name.toLowerCase();
                              return CheckboxListTile(
                                dense: true,
                                title: Text(name),
                                value: chosen.contains(key),
                                onChanged: (v) => update(() {
                                  if (v == true) {
                                    chosen.add(key);
                                  } else {
                                    chosen.remove(key);
                                  }
                                }),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, chosen.toList()),
                child: Text('选择 (${chosen.length})'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> projects() async {
    if (remote) return;
    try {
      final Json settings = await _workspaceCall();
      final activeFilters = CaptureFilter.fromJson(
        await local!.read('/procs/filters'),
      );
      if (!mounted) return;
      final list = (settings['projects'] as List).cast<Json>();
      final result = await showDialog<Json>(
        context: context,
        builder: (c) => AlertDialog(
          insetPadding: const EdgeInsets.all(16),
          title: const Text('项目与过滤方案'),
          content: SizedBox(
            width: 530,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '当前有 ${activeFilters.count} 条过滤条件。可将过滤方案单独保存，或同时保存手动创建的改写和 Mock 规则。',
                    style: compact,
                  ),
                  space,
                  if (list.isEmpty) const Text('还没有保存的方案。'),
                  for (final p in list) ...[
                    divider,
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(p['name']),
                      subtitle: Text(
                        '${p['filters']} 条过滤条件${p['withRules'] == true ? ' · ${p['rules']} 条规则' : ''}',
                      ),
                      onTap: () => Navigator.pop(c, <String, dynamic>{
                        ...p,
                        'action': 'apply',
                      }),
                      trailing: IconButton(
                        tooltip: '删除方案',
                        onPressed: () => Navigator.pop(c, <String, dynamic>{
                          ...p,
                          'action': 'delete',
                        }),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(c, <String, dynamic>{'action': 'save'}),
              child: const Text('保存当前方案'),
            ),
          ],
        ),
      );
      if (result == null || !mounted) return;
      final action = result['action'];
      String name = result['name'] ?? '';
      final cmd = <String, dynamic>{'action': action};
      if (action == 'save') {
        final v = await form('保存当前方案', {
          '方案名': '',
          '同时保存调试规则': page == 3,
        }, hint: '保存已应用的过滤条件。未包含搜索栏、临时应用筛选、插件和断点。');
        if (v == null || !mounted) return;
        name = v['方案名'].toString().trim();
        if (list.any((p) => p['name'] == name) &&
            !await confirm('覆盖同名方案？', '现有方案「$name」会被替换。', '覆盖')) {
          return;
        }
        cmd['withRules'] = v['同时保存调试规则'];
        cmd['filter'] = activeFilters.toJson();
      } else if (action == 'apply') {
        final rules = result['withRules'] == true;
        if (!await confirm(
          '应用「$name」？',
          rules
              ? '将替换本机过滤策略和手动改写、Mock 规则，启用状态一并恢复。原设置会自动备份。'
              : '将替换本机过滤策略，原设置会自动备份。',
          '应用',
        )) {
          return;
        }
      } else if (!await confirm('删除方案？', '删除「$name」，已应用的规则和过滤策略继续保留。', '删除')) {
        return;
      }
      if (!mounted || remote) return;
      await perform(() async {
        await _workspaceCall({...cmd, 'name': name});
        if (!mounted) return;
        if (action == 'apply') {
          update(() {
            syncFilter(null);
            search = '';
            filter.clear();
            app = '';
            workspace.selected.clear();
          });
        }
        notify(
          action == 'apply'
              ? '方案已应用'
              : action == 'save'
              ? '方案已保存'
              : '方案已删除',
        );
      });
    } catch (e) {
      if (mounted) notify('$e');
    }
  }

  String groupName(Json r) {
    switch (workspace.group) {
      case 'host':
        final target = destination(r);
        return Uri.tryParse(target.contains('://') ? target : '//$target')
                ?.host ??
            '未知域名';
      case 'process':
        return processName(r).isEmpty ? '未知进程' : processName(r);
      case 'status':
        return '${r['response']?['status'] ?? r['statusCode'] ?? r['status'] ?? r['rule'] ?? '未知'}';
      case 'mark':
        final color = workspace.marked[keyFor(r)];
        return color == null
            ? '未标色'
            : color == mint
            ? '绿色'
            : color == cyan
            ? '蓝色'
            : '红色';
    }
    return '';
  }

  List<Json> orderRows(List<Json> rows) {
    if (workspace.order == 'oldest') rows = rows.reversed.toList();
    if (workspace.order == 'duration' || workspace.order == 'size') {
      int metric(Json r) => workspace.order == 'duration'
          ? (r['duration'] ?? 0)
          : (r['response']?['size'] ?? r['totalSize'] ?? 0);
      rows.sort((a, b) => metric(b).compareTo(metric(a)));
    }
    if (workspace.group == '') return rows;
    final grouped = <String, List<Json>>{};
    for (final r in rows) {
      (grouped[groupName(r)] ??= []).add(r);
    }
    return [
      for (final g in grouped.entries) ...[
        <String, dynamic>{'_header': g.key, 'count': g.value.length},
        ...g.value,
      ],
    ];
  }

  Future<void> _compareSelection(List<Json> pair) async {
    final version = generation;
    final original = api;
    try {
      final details = await Future.wait([
        for (final r in pair) api.read('/api/sessions/${r['id']}'),
      ]);
      if (!mounted || version != generation || api != original) return;
      for (final item in details) {
        if (_visibleRow(keyFor(item)) == null || !_matchesRow(item)) {
          notify('所选请求已不在当前筛选范围');
          return;
        }
      }
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => _CompareRequests(details[0], details[1]),
        ),
      );
    } catch (e) {
      if (mounted) notify('$e');
    }
  }

  Widget captureBar(List<Json> data) {
    final picked = data
        .where((r) => workspace.selected.contains(keyFor(r)))
        .toList();
    const groups = {
      '': '不分组',
      'host': '域名分组',
      'process': '进程分组',
      'status': '状态分组',
      'mark': '标色分组',
    };
    const orders = {
      'newest': '最新在前',
      'oldest': '最早在前',
      'duration': '耗时最长',
      'size': '响应最大',
    };
    Widget menu(
      String title,
      IconData icon,
      Map<String, String> items,
      String current,
      ValueChanged<String> choose,
    ) => PopupMenuButton<String>(
      tooltip: title,
      initialValue: current,
      onSelected: choose,
      itemBuilder: (_) => [
        for (final e in items.entries)
          PopupMenuItem(value: e.key, child: Text(e.value)),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 15, color: muted),
            const SizedBox(width: 5),
            Text(items[current]!, style: compact),
          ],
        ),
      ),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          if (!workspace.multi) ...[
            if (!remote) ...[
              TextButton.icon(
                onPressed: working ? null : projects,
                icon: const Icon(Icons.folder_outlined, size: 16),
                label: const Text('项目方案'),
              ),
              TextButton.icon(
                onPressed: policy == null
                    ? null
                    : () => Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              _ArchivePage(gateway: local!, policy: policy!),
                        ),
                      ),
                icon: const Icon(Icons.history, size: 16),
                label: const Text('本地历史'),
              ),
            ],
            TextButton.icon(
              onPressed: data.isEmpty
                  ? null
                  : () => update(() => workspace.multi = true),
              icon: const Icon(Icons.checklist, size: 16),
              label: const Text('多选'),
            ),
            menu(
              '分组',
              Icons.segment,
              groups,
              workspace.group,
              (v) => update(() => workspace.group = v),
            ),
            menu(
              '排序',
              Icons.sort,
              orders,
              workspace.order,
              (v) => update(() => workspace.order = v),
            ),
          ] else ...[
            TextButton(
              onPressed: () => update(() {
                workspace.multi = false;
                workspace.selected.clear();
              }),
              child: Text('完成 (${picked.length})'),
            ),
            TextButton(
              onPressed: () => update(() {
                workspace.selected.clear();
                if (picked.length != data.length) {
                  workspace.selected.addAll(data.map(keyFor));
                }
              }),
              child: Text(picked.length == data.length ? '取消全选' : '全选'),
            ),
            if (view == 1 || view == 4) ...[
              TextButton(
                onPressed: picked.length == 2
                    ? () => _compareSelection(picked)
                    : null,
                child: const Text('对比两条请求'),
              ),
              if (!remote)
                TextButton(
                  onPressed: picked.isEmpty
                      ? null
                      : () => save(
                          true,
                          sessionIds: [for (final r in picked) r['id']],
                        ),
                  child: const Text('导出所选 HAR'),
                ),
            ],
            for (final color in <Color?>[mint, cyan, red, null])
              IconButton(
                tooltip: color == null
                    ? '取消标色'
                    : color == mint
                    ? '标为绿色'
                    : color == cyan
                    ? '标为蓝色'
                    : '标为红色',
                icon: Icon(
                  color == null ? Icons.format_color_reset : Icons.circle,
                  size: 18,
                  color: color,
                ),
                onPressed: picked.isEmpty
                    ? null
                    : () => update(() {
                        for (final r in picked) {
                          if (color == null) {
                            workspace.marked.remove(keyFor(r));
                          } else {
                            workspace.marked[keyFor(r)] = color;
                          }
                        }
                      }),
              ),
          ],
        ],
      ),
    );
  }

  void toggleRow(Json row) => update(() {
    workspace.multi = true;
    if (!workspace.selected.remove(keyFor(row))) {
      workspace.selected.add(keyFor(row));
    }
  });
}

dynamic _messageJson(dynamic source) {
  if (source is String) {
    try {
      return jsonDecode(source);
    } catch (_) {
      return source;
    }
  }
  if (source is Map && source['body'] is String) {
    return {...source, 'body': _messageJson(source['body'])};
  }
  return source;
}

Future<void> openCaptureJson(BuildContext context, dynamic source) =>
    Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => _JsonTree(value: _messageJson(source))),
    );

Future<void> _copyField(BuildContext context, String text) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('已复制'), duration: Duration(seconds: 1)),
      );
  }
}

class _JsonTree extends StatefulWidget {
  const _JsonTree({required this.value});
  final dynamic value;
  @override
  State<_JsonTree> createState() => _JsonTreeState();
}

class _JsonTreeState extends State<_JsonTree> {
  final expanded = <String>{''};
  String query = '';
  @override
  Widget build(BuildContext context) {
    final rows = <({String path, String label, int depth, dynamic value})>[];
    void visit(dynamic v, String key, String path, int depth) {
      final container = v is Map || v is List;
      final text = container ? path : '$path $v';
      if (query.isEmpty || text.toLowerCase().contains(query)) {
        rows.add((path: path, label: key, depth: depth, value: v));
      }
      if (!container ||
          query.isEmpty && !expanded.contains(path) ||
          depth >= 80) {
        return;
      }
      if (v is Map) {
        for (final entry in v.entries) {
          final escaped = entry.key
              .toString()
              .replaceAll('~', '~0')
              .replaceAll('/', '~1');
          visit(entry.value, entry.key.toString(), '$path/$escaped', depth + 1);
        }
      } else if (v is List) {
        for (var i = 0; i < v.length; i++) {
          visit(v[i], '[$i]', '$path/$i', depth + 1);
        }
      }
    }

    visit(widget.value, '根节点', '', 0);
    return Scaffold(
      appBar: AppBar(
        title: const Text('JSON 树'),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy_all_outlined),
            tooltip: '复制全部',
            onPressed: () => _copyField(context, pretty.convert(widget.value)),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: TextField(
                onChanged: (v) =>
                    setState(() => query = v.trim().toLowerCase()),
                decoration: InputDecoration(
                  hintText: '查找字段、路径或值',
                  prefixIcon: const Icon(Icons.search),
                  suffixText: '${rows.length} 项',
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: rows.length,
                itemBuilder: (_, i) {
                  final r = rows[i];
                  final v = r.value;
                  final branch = (v is List || v is Map) && r.depth < 80;
                  final open = expanded.contains(r.path);
                  final label = query.isEmpty ? r.label : r.path;
                  final shown = branch
                      ? '${v is List ? '数组' : '对象'} · ${v.length}'
                      : v is String
                      ? v
                      : jsonEncode(v);
                  return Padding(
                    padding: EdgeInsets.only(
                      left: query.isEmpty
                          ? (r.depth * 14).clamp(0, 84).toDouble()
                          : 0,
                    ),
                    child: ListTile(
                      dense: true,
                      minLeadingWidth: 18,
                      horizontalTitleGap: 8,
                      leading: Icon(
                        branch
                            ? (open ? Icons.expand_more : Icons.chevron_right)
                            : Icons.circle,
                        size: branch ? 18 : 6,
                        color: mint,
                      ),
                      title: Text(label, style: mono.copyWith(color: cyan)),
                      subtitle: branch
                          ? Text(shown, style: compact)
                          : SelectableText(shown, style: mono),
                      onTap: branch
                          ? () => setState(() {
                              if (!expanded.remove(r.path)) {
                                expanded.add(r.path);
                              }
                            })
                          : null,
                      trailing: PopupMenuButton<String>(
                        tooltip: '复制字段',
                        onSelected: (choice) => _copyField(
                          context,
                          choice == 'path'
                              ? r.path
                              : v is String
                              ? v
                              : pretty.convert(v),
                        ),
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'value', child: Text('复制值')),
                          PopupMenuItem(
                            value: 'path',
                            child: Text('复制 JSON Pointer'),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StreamMessages extends StatefulWidget {
  const _StreamMessages({super.key, required this.row});
  final Json row;
  @override
  State<_StreamMessages> createState() => _StreamMessagesState();
}

class _StreamMessagesState extends State<_StreamMessages> {
  List<Json>? paused;
  String query = '';
  @override
  Widget build(BuildContext context) {
    final incoming = (widget.row['messages'] as List).cast<Json>();
    final list = (paused ?? incoming).reversed
        .where(
          (r) =>
              query.isEmpty ||
              '${r['data']} ${r['eventType']}'.toLowerCase().contains(query),
        )
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(
                    hintText: '搜索流消息',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (v) =>
                      setState(() => query = v.trim().toLowerCase()),
                ),
              ),
              IconButton(
                icon: Icon(paused == null ? Icons.pause : Icons.play_arrow),
                tooltip: paused == null ? '暂停滚动' : '继续跟随',
                onPressed: () => setState(
                  () => paused = paused == null ? List.of(incoming) : null,
                ),
              ),
            ],
          ),
        ),
        Text(
          '${widget.row['status'] == 'open' ? '接收中' : '已结束'} · ${incoming.length} 条${paused != null ? ' · 已暂停显示' : ''}',
          style: compact,
        ),
        Expanded(
          child: ListView.builder(
            reverse: true,
            itemCount: list.length,
            itemBuilder: (_, i) {
              final r = list[i];
              final inbound = r['direction'] != 'outbound';
              final data = '${r['data'] ?? ''}';
              return Container(
                padding: const EdgeInsets.all(10),
                margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: panel,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${r['timestamp'] ?? ''}', style: compact),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${inbound ? '接收' : '发送'} · ${r['eventType'] ?? r['kind'] ?? 'WS'} · ${r['size'] ?? 0} B${r['binary'] == true ? ' · Base64' : ''}${r['truncated'] == true ? ' · 已截断' : ''}',
                            style: compact.copyWith(
                              color: inbound ? mint : cyan,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.account_tree_outlined,
                            size: 16,
                          ),
                          tooltip: '查看 JSON 树',
                          onPressed: () => openCaptureJson(context, data),
                        ),
                        IconButton(
                          icon: const Icon(Icons.copy, size: 16),
                          tooltip: '复制消息',
                          onPressed: () => _copyField(context, data),
                        ),
                      ],
                    ),
                    SelectableText(data, style: mono),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _CompareRequests extends StatelessWidget {
  const _CompareRequests(this.first, this.second);
  final Json first, second;
  Map<String, String> fields(Json row) {
    final result = <String, String>{};
    void visit(String path, dynamic value, int depth) {
      if (depth < 50 && value is Map && value.isNotEmpty) {
        for (final e in value.entries) {
          final key = e.key
              .toString()
              .replaceAll('~', '~0')
              .replaceAll('/', '~1');
          visit('$path/$key', e.value, depth + 1);
        }
      } else if (depth < 50 && value is List && value.isNotEmpty) {
        for (var i = 0; i < value.length; i++) {
          visit('$path/$i', value[i], depth + 1);
        }
      } else {
        result[path] = jsonEncode(value);
      }
    }

    for (final part in ['request', 'response']) {
      final content = row[part];
      if (content is Map) {
        final copy = Map.of(content)
          ..remove('id')
          ..remove('requestId')
          ..remove('timestamp');
        visit(part == 'request' ? '请求' : '响应', _messageJson(copy), 0);
      } else {
        visit('响应', content, 0);
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final a = fields(first), b = fields(second);
    final changed = {
      ...a.keys,
      ...b.keys,
    }.where((key) => a[key] != b[key]).toList();
    final int ta = first['duration'] ?? 0, tb = second['duration'] ?? 0;
    final delta = tb - ta;
    return Scaffold(
      appBar: AppBar(title: const Text('请求对比')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'A  ·  $ta ms  ·  ${first['request']['url']}',
                style: mono.copyWith(color: mint),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                'B  ·  $tb ms  ·  ${second['request']['url']}',
                style: mono.copyWith(color: cyan),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              space,
              Text(
                'B 相对 A  ${delta > 0 ? '+' : ''}$delta ms  ·  ${changed.length} 处内容差异',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              space,
              divider,
              Expanded(
                child: ListView.builder(
                  itemCount: changed.length,
                  itemBuilder: (_, i) {
                    final key = changed[i];
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        space,
                        Text(key, style: compact),
                        SelectableText(
                          'A   ${a[key] ?? '（缺失）'}',
                          style: mono.copyWith(color: mint),
                        ),
                        SelectableText(
                          'B   ${b[key] ?? '（缺失）'}',
                          style: mono.copyWith(color: cyan),
                        ),
                        space,
                        divider,
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ArchivePage extends StatefulWidget {
  const _ArchivePage({required this.gateway, required this.policy});
  final Gateway gateway;
  final CaptureFilter policy;
  @override
  State<_ArchivePage> createState() => _ArchivePageState();
}

class _ArchivePageState extends State<_ArchivePage> {
  bool busy = false, enabled = false;
  String issue = '';
  DateTimeRange? period;
  List<Json> rows = [];
  int page = 1, total = 0, size = 30;
  late CaptureFilter policy = widget.policy;
  Json get range => {
    if (period != null) ...{
      'from': period!.start.millisecondsSinceEpoch,
      'until': DateTime(
        period!.end.year,
        period!.end.month,
        period!.end.day + 1,
      ).millisecondsSinceEpoch,
    },
  };
  String date(DateTime dt) => dt.toIso8601String().substring(0, 10);
  String get label =>
      period == null ? '全部日期' : '${date(period!.start)} 至 ${date(period!.end)}';
  Future<Json> call([Json? req]) async => await widget.gateway.read(
    '/procs/workspace',
    method: req == null ? 'GET' : 'POST',
    body: req,
  );
  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload([Json? action]) async {
    if (!mounted || busy) return;
    setState(() {
      busy = true;
      issue = '';
    });
    try {
      if (action != null) await call(action);
      final prefs = await call();
      final latest = CaptureFilter.fromJson(
        await widget.gateway.read('/procs/filters'),
      );
      final data = await call({'action': 'list', ...range, 'page': page});
      if (!mounted) return;
      setState(() {
        enabled = prefs['enabled'] == true;
        issue = prefs['warning'] ?? '';
        total = data['total'];
        size = data['size'];
        policy = latest;
        rows = (data['rows'] as List)
            .cast<Json>()
            .where((r) => r['unavailable'] == true || policy.matches(r))
            .toList();
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          issue = '$e';
          rows = [];
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> confirm(String title, String description, String verb) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(description),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(verb),
            ),
          ],
        ),
      ) ??
      false;
  Future<void> chooseDates() async {
    final dates = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1970),
      lastDate: DateTime.now(),
      initialDateRange: period,
      helpText: '选择存档日期',
      cancelText: '取消',
      saveText: '应用',
      confirmText: '确定',
    );
    if (!mounted || dates == null) return;
    period = dates;
    page = 1;
    await reload();
  }

  Future<void> detail(Json item) async {
    try {
      final latest = CaptureFilter.fromJson(
        await widget.gateway.read('/procs/filters'),
      );
      final data = await call({'action': 'read', 'key': item['key']});
      if (!mounted) return;
      if (!latest.matches(data)) {
        await reload();
        return;
      }
      await openCaptureJson(context, {
        ...data,
        'request': _messageJson(data['request']),
        if (data['response'] != null)
          'response': _messageJson(data['response']),
      });
    } catch (e) {
      if (mounted) setState(() => issue = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = total == 0 ? 1 : (total / size).ceil();
    return Scaffold(
      appBar: AppBar(
        title: const Text('本地历史'),
        actions: [
          IconButton(
            onPressed: busy ? null : () => reload(),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              value: enabled,
              title: const Text('加密保存 HTTP 会话'),
              subtitle: const Text(
                '只保存开启后的会话。关闭后停止写入，已保存记录保留至手动清理。',
                style: compact,
              ),
              onChanged: busy
                  ? null
                  : (v) async {
                      if (v &&
                          !await confirm(
                            '开启本地存档？',
                            '保存后续抓包中的 HTTP 请求和响应，包括地址、请求头、正文预览，可能含登录凭据。存档由本机密钥加密。过滤策略只影响显示，不限制存档内容。',
                            '开启存档',
                          )) {
                        return;
                      }
                      await reload({'action': 'enable', 'enabled': v});
                    },
            ),
            Wrap(
              spacing: 6,
              children: [
                TextButton.icon(
                  onPressed: busy ? null : chooseDates,
                  icon: const Icon(Icons.date_range, size: 18),
                  label: Text(label),
                ),
                if (period != null)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () {
                            period = null;
                            page = 1;
                            reload();
                          },
                    child: const Text('全部日期'),
                  ),
                TextButton(
                  onPressed: busy || total == 0
                      ? null
                      : () async {
                          final request = <String, dynamic>{
                            'action': 'clean',
                            'until': DateTime.now().millisecondsSinceEpoch + 1,
                            ...range,
                          };
                          if (!await confirm(
                            '永久清理记录？',
                            '将删除$label内全部存档（当前 $total 条），包括过滤策略隐藏的记录，无法恢复。',
                            '清理',
                          )) {
                            return;
                          }
                          page = 1;
                          await reload(request);
                        },
                  child: const Text('清理所选日期', style: TextStyle(color: red)),
                ),
              ],
            ),
            if (issue.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(issue, style: const TextStyle(color: red)),
              ),
            if (busy) const LinearProgressIndicator(minHeight: 2),
            divider,
            Expanded(
              child: rows.isEmpty
                  ? Center(
                      child: Text(
                        busy
                            ? '读取本地存档…'
                            : total == 0
                            ? '没有历史记录'
                            : '本页没有符合过滤策略的会话',
                        style: compact,
                      ),
                    )
                  : ListView.builder(
                      itemCount: rows.length,
                      itemBuilder: (_, i) {
                        final r = rows[i];
                        final at = DateTime.fromMillisecondsSinceEpoch(r['at'])
                            .toString()
                            .substring(0, 19);
                        if (r['unavailable'] == true) {
                          return ListTile(
                            title: const Text('记录损坏或密钥不可用'),
                            subtitle: Text(at),
                          );
                        }
                        return ListTile(
                          leading: Text(
                            r['request']['method'],
                            style: const TextStyle(color: mint),
                          ),
                          title: Text(
                            r['request']['url'],
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '$at   ·   ${r['duration']} ms   ·   ${r['response']?['status'] ?? r['status']}',
                            style: compact,
                          ),
                          onTap: () => detail(r),
                        );
                      },
                    ),
            ),
            divider,
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  onPressed: page <= 1 || busy
                      ? null
                      : () {
                          page--;
                          reload();
                        },
                  icon: const Icon(Icons.chevron_left),
                  tooltip: '上一页',
                ),
                Flexible(
                  child: Text(
                    '$page / $pages 页 · 共 $total 条 · 本页显示 ${rows.length} 条',
                    style: compact,
                  ),
                ),
                IconButton(
                  onPressed: page >= pages || busy
                      ? null
                      : () {
                          page++;
                          reload();
                        },
                  icon: const Icon(Icons.chevron_right),
                  tooltip: '下一页',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
