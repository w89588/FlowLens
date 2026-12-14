part of 'main.dart';

class _CaptureWorkspace {
  int? markRevision;
  final favorites = <String, String>{};
  final marked = <String, Color>{};
  final selected = <String>{};
  bool multi = false, largePanel = false;
  String group = '', order = 'newest';
  Object? _lastContent;
  String? _lastPayload;
  String formatPayload(Object? content, String Function(dynamic) format) {
    if (_lastPayload == null || !identical(content, _lastContent)) {
      _lastPayload = format(content);
      _lastContent = content;
    }
    return _lastPayload!;
  }

  void clearPayload() {
    _lastContent = null;
    _lastPayload = null;
  }

  void reset() {
    markRevision = null;
    clearPayload();
    multi = false;
    selected.clear();
    marked.clear();
  }
}

extension _CaptureToolbox on _Desk {
  bool get sharedMarks =>
      !remote && (view == 1 || view == 4) && status['markRevision'] is int;

  void syncMarks(Json snapshot) {
    final entries = snapshot['rows'] as Json;
    workspace.markRevision = snapshot['revision'];
    stars.clear();
    workspace.marked.clear();
    for (final item in entries.entries) {
      if (item.value['starred'] == true) stars.add(item.key);
      final color = switch (item.value['color']) {
        'green' => context.fl.primary,
        'blue' => context.fl.secondary,
        'red' => context.fl.danger,
        _ => null,
      };
      if (color != null) workspace.marked[item.key] = color;
    }
    if (view == 4 && !stars.contains(viewID)) _dropDetail();
  }

  Future<void> markSessions(Json request) => perform(() async {
    final g = api;
    final Json snapshot = await g.post('/flowlens/session-marks', request);
    if (!mounted || g != api || !sharedMarks) return;
    update(() => syncMarks(snapshot));
  });

  Future<void> loadFavorites() async {
    if (!mounted || remote || local == null) return;
    try {
      final data = await _workspaceCall({'action': 'favorites'});
      if (mounted && !remote && data is Json && data['pins'] is Map) {
        update(
          () => workspace.favorites
            ..clear()
            ..addAll(Map<String, String>.from(data['pins'])),
        );
      }
    } catch (_) {
      // Older cores only support in-memory stars.
    }
  }

  Future<void> _historyPage({bool favorites = false}) async {
    if (policy == null || remote) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _ArchivePage(
          gateway: local!,
          policy: policy!,
          favorites: favorites,
          chooseProcesses: chooseRunningProcesses,
          sample: [
            for (final r in _sourceRows())
              if (r['request'] != null && _matchesRow(r))
                {...r, 'processName': processName(r)},
          ],
        ),
      ),
    );
    if (mounted) await loadFavorites();
  }

  Future<void> _saveFavorite(Json item) async {
    if (remote || policy == null || !_matchesRow(item)) return;
    final id = item['id'] as String;
    final name = await _chooseCaptureGroup(
      context,
      workspace.favorites[id],
      workspace.favorites.values,
    );
    if (!mounted ||
        name == null ||
        remote ||
        viewID != id ||
        _visibleRow(id) == null) {
      return;
    }
    try {
      await _workspaceCall({'action': 'favorite', 'id': id, 'group': name});
      await loadFavorites();
      if (mounted) notify(name.isEmpty ? '已取消收藏' : '已收藏至「$name」');
    } catch (e) {
      if (mounted) notify(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<dynamic> _workspaceCall([Json? request]) => local!.read(
    '/flowlens/workspace',
    method: request == null ? 'GET' : 'POST',
    body: request,
  );

  Future<List<String>?> chooseRunningProcesses(List<String> initial) async {
    final choices = <String>{
      ...initial,
      for (final row in _sourceRows())
        if (_matchesRow(row)) processName(row),
    }..remove('');
    if (!remote && Gateway.desktop) {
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
            title: Text(!remote && Gateway.desktop ? '选择运行进程' : '选择已观察到的应用'),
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
                                title: Text(_processLabel(name)),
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
        await local!.read('/flowlens/filters'),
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
                    style: context.fl.compact,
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
        if (view == 0) {
          final host = CaptureEndpoint(r).host;
          return host.isEmpty ? '未知域名' : host;
        }
        final target = destination(r);
        return Uri.tryParse(target.contains('://') ? target : '//$target')
                ?.host ??
            '未知域名';
      case 'process':
        final name = processName(r);
        return name.isEmpty ? '未知进程' : _processLabel(name);
      case 'status':
        return '${r['response']?['status'] ?? r['statusCode'] ?? r['status'] ?? r['rule'] ?? '未知'}';
      case 'mark':
        final color = workspace.marked[keyFor(r)];
        return color == null
            ? '未标色'
            : color == context.fl.primary
            ? '绿色'
            : color == context.fl.secondary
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

  Future<void> _compareSelection(
    List<Json> pair, {
    bool responsesOnly = false,
  }) async {
    if (responsesOnly && remote) return;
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
        if (responsesOnly &&
            (item['response'] == null || item['status'] == 'pending')) {
          notify('请选中两条已收到完整响应的会话');
          return;
        }
      }
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => responsesOnly
              ? _CompareRequests(
                  _safeResponse(details[0]),
                  _safeResponse(details[1]),
                  responsesOnly: true,
                )
              : _CompareRequests(details[0], details[1]),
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
            Icon(icon, size: 15, color: context.fl.muted),
            const SizedBox(width: 5),
            Text(items[current]!, style: context.fl.compact),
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
                onPressed: policy == null ? null : () => _historyPage(),
                icon: const Icon(Icons.history, size: 16),
                label: const Text('本地历史'),
              ),
              TextButton.icon(
                onPressed: working || policy == null ? null : _openRequests,
                icon: const Icon(Icons.inventory_2_outlined, size: 16),
                label: const Text('请求集合'),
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
            if (!remote)
              TextButton.icon(
                onPressed: policy == null
                    ? null
                    : () => _historyPage(favorites: true),
                icon: const Icon(Icons.bookmarks_outlined, size: 16),
                label: const Text('收藏夹'),
              ),
            if (view == 1 || view == 4)
              TextButton.icon(
                onPressed: data.isEmpty
                    ? null
                    : () => _showEndpointStats(context, data),
                icon: const Icon(Icons.bar_chart, size: 16),
                label: const Text('接口统计'),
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
                  onPressed: picked.length == 2
                      ? () => _compareSelection(picked, responsesOnly: true)
                      : null,
                  child: const Text('只比较响应'),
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
            for (final color in <Color?>[
              context.fl.primary,
              context.fl.secondary,
              context.fl.danger,
              null,
            ])
              IconButton(
                tooltip: color == null
                    ? '取消标色'
                    : color == context.fl.primary
                    ? '标为绿色'
                    : color == context.fl.secondary
                    ? '标为蓝色'
                    : '标为红色',
                icon: Icon(
                  color == null ? Icons.format_color_reset : Icons.circle,
                  size: 18,
                  color: color,
                ),
                onPressed: picked.isEmpty
                    ? null
                    : sharedMarks
                    ? () => markSessions({
                        'ids': [for (final r in picked) r['id']],
                        'color': color == null
                            ? 'none'
                            : color == context.fl.primary
                            ? 'green'
                            : color == context.fl.secondary
                            ? 'blue'
                            : 'red',
                      })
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

// A pushed JSON tree outlives the widget that opened it. Carry the same
// visibility gate into the nested page, including trees opened from previews.
class _CaptureAccess extends InheritedWidget {
  const _CaptureAccess({
    required this.signal,
    required this.visible,
    required super.child,
  });
  final ValueNotifier<int> signal;
  final bool Function() visible;
  @override
  bool updateShouldNotify(_CaptureAccess old) =>
      old.signal != signal || old.visible != visible;
}

Future<void> openCaptureJson(
  BuildContext context,
  dynamic source, {
  ValueNotifier<int>? revision,
  bool Function()? visible,
}) {
  final access = context.getInheritedWidgetOfExactType<_CaptureAccess>();
  final signal = revision ?? access?.signal;
  final allowed = visible ?? access?.visible;
  final tree = _JsonTree(value: _messageJson(source));
  return Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) {
        if (signal == null || allowed == null) return tree;
        return ValueListenableBuilder<int>(
          valueListenable: signal,
          child: tree,
          builder: (c, _, child) {
            if (allowed()) return child!;
            final route = ModalRoute.of(c);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (route?.isActive == true) route!.navigator?.removeRoute(route);
            });
            return const SizedBox.shrink();
          },
        );
      },
    ),
  );
}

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
                        color: context.fl.primary,
                      ),
                      title: Text(
                        label,
                        style: mono.copyWith(color: context.fl.secondary),
                      ),
                      subtitle: branch
                          ? Text(shown, style: context.fl.compact)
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
  const _StreamMessages({
    super.key,
    required this.row,
    required this.paused,
    required this.onPause,
  });
  final Json row;
  final bool paused;
  final ValueChanged<bool> onPause;
  @override
  State<_StreamMessages> createState() => _StreamMessagesState();
}

class _StreamMessagesState extends State<_StreamMessages> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final incoming = (widget.row['messages'] as List).cast<Json>();
    final count = widget.row['messageCount'] as int? ?? incoming.length;
    final list = incoming.reversed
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
                icon: Icon(widget.paused ? Icons.play_arrow : Icons.pause),
                tooltip: widget.paused ? '继续跟随' : '暂停滚动',
                onPressed: () => widget.onPause(!widget.paused),
              ),
            ],
          ),
        ),
        Text(
          '${widget.paused
              ? '已暂停显示'
              : widget.row['status'] == 'open'
              ? '接收中'
              : '已结束'} · 累计 $count 条'
          '${count > incoming.length ? ' · 保留最近 ${incoming.length} 条' : ''}'
          '${query.isNotEmpty ? ' · 匹配 ${list.length} 条' : ''}',
          style: context.fl.compact,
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
                  color: context.fl.surface,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${r['timestamp'] ?? ''}', style: context.fl.compact),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${inbound ? '接收' : '发送'} · ${r['eventType'] ?? r['kind'] ?? 'WS'} · ${r['size'] ?? 0} B${r['binary'] == true ? ' · Base64' : ''}${r['truncated'] == true ? ' · 已截断' : ''}',
                            style: context.fl.compact.copyWith(
                              color: inbound
                                  ? context.fl.primary
                                  : context.fl.secondary,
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

class _CompareRequests extends StatefulWidget {
  const _CompareRequests(this.first, this.second, {this.responsesOnly = false});
  final Json first, second;
  final bool responsesOnly;
  @override
  State<_CompareRequests> createState() => _CompareRequestsState();
}

class _CompareRequestsState extends State<_CompareRequests> {
  late final a = fields(widget.first), b = fields(widget.second);
  late final differences = {
    ...a.keys,
    ...b.keys,
  }.where((k) => a[k] != b[k]).toList();
  String scope = '', query = '';
  bool truncated = false;
  Map<String, String> fields(Json row) {
    final result = <String, String>{};
    void visit(String path, dynamic value, int depth) {
      if (result.length >= 10000) {
        truncated = true;
        return;
      }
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

    for (final part in [if (!widget.responsesOnly) 'request', 'response']) {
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
    final first = widget.first, second = widget.second;
    final split = MediaQuery.sizeOf(context).width >= 720;
    final changed = differences
        .where(
          (k) =>
              k.startsWith(scope) &&
              (query.isEmpty ||
                  k.toLowerCase().contains(query) ||
                  a[k]?.toLowerCase().contains(query) == true ||
                  b[k]?.toLowerCase().contains(query) == true),
        )
        .toList();
    final int ta = first['duration'] ?? 0, tb = second['duration'] ?? 0;
    final delta = tb - ta;
    final size =
        (second['response']?['size'] ?? 0) - (first['response']?['size'] ?? 0);
    return Scaffold(
      appBar: AppBar(title: Text(widget.responsesOnly ? '响应对比' : '请求对比')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'A  ·  $ta ms  ·  ${first['request']['url']}',
                style: mono.copyWith(color: context.fl.primary),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                'B  ·  $tb ms  ·  ${second['request']['url']}',
                style: mono.copyWith(color: context.fl.secondary),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              space,
              Text(
                'B 相对 A  ${delta > 0 ? '+' : ''}$delta ms  ·  响应 ${size > 0 ? '+' : ''}$size B  ·  ${changed.length} / ${differences.length} 处差异',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (truncated)
                Text(
                  '仅对比每条会话前 10000 个字段',
                  style: TextStyle(color: context.fl.danger),
                ),
              if (widget.responsesOnly)
                Text(
                  '比较状态、大小、常用内容头和 JSON 预览。忽略敏感字段、非 JSON 和超大正文。',
                  style: context.fl.compact,
                ),
              space,
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: const InputDecoration(
                        hintText: '搜索字段或值',
                        prefixIcon: Icon(Icons.search),
                      ),
                      onChanged: (s) =>
                          setState(() => query = s.trim().toLowerCase()),
                    ),
                  ),
                  if (!widget.responsesOnly) gap,
                  if (!widget.responsesOnly)
                    DropdownButton<String>(
                      value: scope,
                      onChanged: (s) => setState(() => scope = s!),
                      items: [
                        for (final v in const ['', '请求', '响应'])
                          DropdownMenuItem(
                            value: v,
                            child: Text(v.isEmpty ? '全部差异' : v),
                          ),
                      ],
                    ),
                ],
              ),
              space,
              divider,
              Expanded(
                child: changed.isEmpty
                    ? Center(child: Text('没有匹配的差异', style: context.fl.compact))
                    : ListView.builder(
                        itemCount: changed.length,
                        itemBuilder: (_, i) {
                          final key = changed[i];
                          final left = SelectableText(
                            'A   ${a[key] ?? '（缺失）'}',
                            style: mono.copyWith(color: context.fl.primary),
                          );
                          final right = SelectableText(
                            'B   ${b[key] ?? '（缺失）'}',
                            style: mono.copyWith(color: context.fl.secondary),
                          );
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              space,
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(key, style: context.fl.compact),
                                  ),
                                  if (widget.responsesOnly)
                                    Text(
                                      !a.containsKey(key)
                                          ? '新增'
                                          : !b.containsKey(key)
                                          ? '删除'
                                          : '变化',
                                      style: context.fl.compact.copyWith(
                                        color: !a.containsKey(key)
                                            ? context.fl.primary
                                            : !b.containsKey(key)
                                            ? context.fl.danger
                                            : context.fl.secondary,
                                      ),
                                    ),
                                  IconButton(
                                    tooltip: '复制此项差异',
                                    icon: const Icon(Icons.copy, size: 16),
                                    onPressed: () => _copyField(
                                      context,
                                      '$key\nA   ${a[key] ?? '（缺失）'}\nB   ${b[key] ?? '（缺失）'}',
                                    ),
                                  ),
                                ],
                              ),
                              if (split)
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(child: left),
                                    gap,
                                    Expanded(child: right),
                                  ],
                                )
                              else ...[
                                left,
                                right,
                              ],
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
