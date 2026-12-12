part of 'main.dart';

extension _BoardActions on _MihomoState {
  Map<String, String> get _nodeLabels => {
    for (final n in proxies) n['name']: n['type'] ?? '',
  };
  Future<void> autoGroups() async {
    if (proxies.isEmpty) {
      widget.notify('请先导入或手动添加节点。动态提供方可在策略组内按名称筛选。');
      return;
    }
    final created = await showDialog<List<Json>>(
      context: context,
      builder: (_) => _AutoGroups(
        nodes: _nodeLabels,
        delays: Map.of(widget.delays),
        groups: groups,
        names: {...targets, for (final p in providers) p['name']},
      ),
    );
    if (created == null || created.isEmpty || !mounted) return;
    mutate(() => draft.edit(_miGroups, [...groups, ...created]));
  }

  Future<void> openBoard() async {
    if (groups.isEmpty) {
      widget.notify('请先新增策略组，或通过自动分组生成。');
      return;
    }
    final updated = await Navigator.of(context).push<List<Json>>(
      MaterialPageRoute(
        builder: (_) => _StrategyBoard(
          groups: groups,
          nodes: _nodeLabels,
          delays: Map.of(widget.delays),
        ),
      ),
    );
    if (!mounted || updated == null) return;
    mutate(() => draft.edit(_miGroups, updated));
  }
}

class _AutoGroups extends StatefulWidget {
  const _AutoGroups({
    required this.nodes,
    required this.delays,
    required this.groups,
    required this.names,
  });
  final Map<String, String> nodes;
  final Map<String, int> delays;
  final List<Json> groups;
  final Set<String> names;
  @override
  State<_AutoGroups> createState() => _AutoGroupState();
}

class _AutoGroupState extends State<_AutoGroups> {
  _NodeDimension dimension = _NodeDimension.region;
  String strategy = 'select';
  final disabled = <String>{};
  Map<String, List<String>> get categories {
    final buckets = <String, List<String>>{};
    for (final pair in widget.nodes.entries) {
      final bucket = dimension.bucket(
        pair.key,
        pair.value,
        widget.delays[pair.key],
      );
      (buckets[bucket] ??= []).add(pair.key);
    }
    return buckets;
  }

  List<Json> proposals(Map<String, List<String>> buckets) {
    final names = widget.names.toSet();
    final rows = <Json>[];
    for (final e in buckets.entries) {
      if (disabled.contains(e.key)) continue;
      final base = '${dimension.label} · ${e.key}';
      if (widget.groups.any(
        (g) =>
            (g['name'] == base || g['name'].toString().startsWith('$base ')) &&
            g['type'] == strategy &&
            _strings(g['proxies']).join('\x00') == e.value.join('\x00'),
      )) {
        continue;
      }
      String name = base;
      for (int i = 2; names.contains(name); i++) {
        name = '$base $i';
      }
      names.add(name);
      rows.add({
        'type': strategy,
        'name': name,
        'proxies': e.value,
        'use': <String>[],
        if (strategy != 'select') ...{
          'url': _defaultTestUrl,
          'interval': 300,
          'lazy': true,
        },
        if (strategy == 'url-test') 'tolerance': 50,
      });
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final buckets = categories;
    final rows = proposals(buckets);
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(14),
      title: const Text('自动分组'),
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '按当前配置的节点生成固定成员列表。不会修改已有组、引用动态提供方或自动发起测速。',
              style: context.fl.compact,
            ),
            space,
            Wrap(
              spacing: 5,
              children: [
                for (final key in _NodeDimension.values)
                  ChoiceChip(
                    selected: dimension == key,
                    label: Text(key.label),
                    onSelected: (_) => setState(() {
                      dimension = key;
                      disabled.clear();
                    }),
                  ),
              ],
            ),
            Text(switch (dimension) {
              _NodeDimension.region => '根据节点名称中的地区关键词进行归类。',
              _NodeDimension.protocol => '将使用相同协议的节点放在一组。',
              _ => '使用最近的测速记录。尚未测速的节点单独列出。',
            }, style: context.fl.compact),
            space,
            _dropdown(
              '新组策略',
              strategy,
              _miTypes,
              (v) => setState(() => strategy = v),
            ),
            if (strategy != 'select')
              Text('应用后内核将按需检测节点，可在编辑策略组时更改检测地址。', style: context.fl.compact),
            for (final e in buckets.entries)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: !disabled.contains(e.key),
                title: Text('${e.key} · ${e.value.length}'),
                subtitle: Text(
                  e.value.take(3).map(_nodeDisplayName).join(' · '),
                  overflow: TextOverflow.ellipsis,
                  style: context.fl.compact,
                  maxLines: 1,
                ),
                onChanged: (yes) => setState(() {
                  if (yes == true) {
                    disabled.remove(e.key);
                  } else {
                    disabled.add(e.key);
                  }
                }),
              ),
            if (rows.isEmpty)
              Text('没有新的分组。请选中类别或检查是否已有相同的组。', style: context.fl.compact),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: rows.isEmpty ? null : () => Navigator.pop(context, rows),
          child: Text('生成 ${rows.length} 个组'),
        ),
      ],
    );
  }
}

class _StrategyBoard extends StatefulWidget {
  const _StrategyBoard({
    required this.nodes,
    required this.groups,
    required this.delays,
  });
  final Map<String, String> nodes;
  final Map<String, int> delays;
  final List<Json> groups;
  @override
  State<_StrategyBoard> createState() => _StrategyBoardState();
}

class _StrategyBoardState extends State<_StrategyBoard> {
  late final groups = widget.groups.toList();
  late final byName = <String, int>{
    for (var i = 0; i < groups.length; i++) groups[i]['name']: i,
  };
  late final options = <String, String>{
    for (final g in groups)
      g['name']: '策略组 · ${_miTypes[g['type']] ?? g['type']}',
    'DIRECT': '内置 · 直连',
    'REJECT': '内置 · 拒绝',
    for (final entry in widget.nodes.entries)
      entry.key: _nodeTypes[entry.value] ?? entry.value,
  };
  String search = '';
  String? selected;
  bool edited = false;
  void tell(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
      );
  }

  void replace(int index, List<String> list) {
    setState(() {
      groups[index] = {...groups[index], 'proxies': list};
      edited = true;
    });
  }

  void add(int index, String source) {
    final target = groups[index];
    final items = _strings(target['proxies']);
    if (items.contains(source)) {
      tell('所选成员已在此组。');
      return;
    }
    if (_wouldCycle(groups, target['name'], [source])) {
      tell('会形成循环引用，请选择其他组。');
      return;
    }
    replace(index, [...items, source]);
  }

  void remove(int index, int member) {
    final target = groups[index];
    final items = _strings(target['proxies']).toList()..removeAt(member);
    if (items.isEmpty &&
        !_autoGroup(target) &&
        _strings(target['use']).isEmpty) {
      tell('请先添加替代成员，再移除最后一项。');
      return;
    }
    replace(index, items);
  }

  void relationships() {
    final roots = byName.keys.toSet();
    for (final g in groups) {
      roots.removeAll(_strings(g['proxies']));
    }
    final rows = <(String, int, String)>[];
    final visited = <String>{};
    void walk(String parent, int depth) {
      final group = groups[byName[parent]!];
      final nested = _strings(group['proxies'])
          .where(byName.containsKey)
          .toList();
      final leafCount = _strings(group['proxies']).length - nested.length;
      final detail =
          '$leafCount 个直接成员 · ${_strings(group['use']).length} 个来源${_autoGroup(group) ? ' · 自动收集' : ''}';
      final expand = visited.add(parent);
      rows.add((parent, depth, expand ? detail : '复用已列出的组'));
      if (!expand || depth >= 20) return;
      for (final name in nested) {
        walk(name, depth + 1);
      }
    }

    for (final root in [...roots, ...byName.keys]) {
      if (!visited.contains(root)) walk(root, 0);
    }
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.all(14),
        title: const Text('嵌套关系'),
        content: SizedBox(
          width: 520,
          height: 350,
          child: ListView.builder(
            itemCount: rows.length,
            itemBuilder: (_, i) {
              final (name, level, info) = rows[i];
              return Padding(
                padding: EdgeInsets.only(left: level.clamp(0, 4) * 14.0),
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  horizontalTitleGap: 6,
                  minLeadingWidth: 18,
                  leading: Icon(
                    level == 0
                        ? Icons.account_tree_outlined
                        : Icons.subdirectory_arrow_right,
                    color: level == 0 ? context.fl.primary : context.fl.muted,
                    size: 18,
                  ),
                  title: Text(_nodeDisplayName(name)),
                  subtitle: Text(info, style: context.fl.compact),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget palette(bool compactMode) {
    final entries = options.entries
        .where((v) => '${v.key} ${v.value}'.toLowerCase().contains(search))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          onChanged: (s) => setState(() => search = s.trim().toLowerCase()),
          decoration: const InputDecoration(
            hintText: '查找节点、协议或策略组',
            prefixIcon: Icon(Icons.search, size: 18),
            isDense: true,
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: entries.length,
            itemBuilder: (_, i) {
              final source = entries[i], delay = widget.delays[source.key];
              final tile = ListTile(
                key: ValueKey(
                  _nodeDisplayName(source.key) == source.key
                      ? 'member:${source.key}'
                      : 'member-hidden:$i',
                ),
                visualDensity: VisualDensity.compact,
                contentPadding: EdgeInsets.zero,
                minLeadingWidth: 20,
                horizontalTitleGap: 6,
                leading: Icon(
                  byName.containsKey(source.key)
                      ? Icons.account_tree_outlined
                      : Icons.dns_outlined,
                  size: 18,
                ),
                title: Text(
                  _nodeDisplayName(source.key),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14),
                ),
                subtitle: Text(
                  '${source.value}${delay == null
                      ? ''
                      : delay < 0
                      ? ' · 超时'
                      : ' · $delay ms'}',
                  style: context.fl.compact,
                ),
                selected: selected == source.key,
                selectedColor: context.fl.primary,
                trailing: Icon(
                  selected == source.key
                      ? Icons.check_circle
                      : Icons.drag_indicator,
                  size: 18,
                ),
                onTap: () => setState(
                  () => selected = selected == source.key ? null : source.key,
                ),
              );
              final badge = Material(
                color: context.fl.accentFill,
                borderRadius: BorderRadius.circular(9),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      _nodeDisplayName(source.key),
                      style: TextStyle(color: context.fl.primary),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              );
              return compactMode
                  ? LongPressDraggable<String>(
                      data: source.key,
                      feedback: badge,
                      child: tile,
                    )
                  : Draggable<String>(
                      data: source.key,
                      feedback: badge,
                      child: tile,
                    );
            },
          ),
        ),
      ],
    );
  }

  Widget groupCard(int index) {
    final group = groups[index];
    final String name = group['name'];
    final items = _strings(group['proxies']);
    final nested = items.where(byName.containsKey).length;
    return DragTarget<String>(
      key: ValueKey(
        _nodeDisplayName(name) == name
            ? 'target:$name'
            : 'target-hidden:$index',
      ),
      onAcceptWithDetails: (data) => add(index, data.data),
      builder: (c, hover, rejected) => Container(
        margin: const EdgeInsets.only(bottom: 9),
        decoration: BoxDecoration(
          color: hover.isEmpty ? context.fl.surface : context.fl.accentFill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: hover.isEmpty ? context.fl.border : context.fl.primary,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 12),
            title: Text(
              _nodeDisplayName(name),
              style: TextStyle(
                color: context.fl.primary,
                fontWeight: FontWeight.w600,
                fontSize: 15,
              ),
            ),
            subtitle: Text(
              '${_miTypes[group['type']] ?? group['type']} · ${items.length} 成员 · $nested 嵌套${_autoGroup(group) ? ' · 自动收集' : ''}\n${items.isEmpty ? '拖入或点选成员' : items.take(4).map(_nodeDisplayName).join(' › ')}',
              style: context.fl.compact,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: selected == null
                ? const Icon(Icons.expand_more)
                : IconButton(
                    tooltip: '加入 ${_nodeDisplayName(name)}',
                    onPressed: () => add(index, selected!),
                    icon: Icon(
                      Icons.add_circle_outline,
                      color: context.fl.primary,
                    ),
                  ),
            children: [
              if (_strings(group['use']).isNotEmpty)
                Text(
                  '来源 · ${_strings(group['use']).map(_nodeDisplayName).join('、')}',
                  style: context.fl.compact,
                ),
              if (items.isEmpty)
                Padding(
                  padding: EdgeInsets.all(14),
                  child: Text('暂无手动成员。', style: context.fl.compact),
                )
              else
                SizedBox(
                  height: items.length.clamp(1, 5) * 54.0,
                  child: ReorderableListView.builder(
                    itemCount: items.length,
                    buildDefaultDragHandles: false,
                    onReorderItem: (a, b) {
                      final moved = items.toList();
                      moved.insert(b, moved.removeAt(a));
                      replace(index, moved);
                    },
                    itemBuilder: (_, i) => ListTile(
                      key: ValueKey('$index:$i'),
                      dense: true,
                      leading: ReorderableDragStartListener(
                        index: i,
                        child: const Icon(Icons.drag_indicator, size: 18),
                      ),
                      title: Text(
                        _nodeDisplayName(items[i]),
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: byName.containsKey(items[i])
                          ? Text('嵌套组', style: context.fl.compact)
                          : null,
                      trailing: IconButton(
                        tooltip: '移除 ${_nodeDisplayName(items[i])}',
                        icon: const Icon(Icons.close, size: 17),
                        onPressed: () => remove(index, i),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('编排策略组'),
      actions: [
        IconButton(
          tooltip: '查看嵌套关系',
          onPressed: relationships,
          icon: const Icon(Icons.account_tree_outlined),
        ),
      ],
    ),
    body: SafeArea(
      child: LayoutBuilder(
        builder: (c, size) {
          final small = size.maxWidth < 720;
          final targets = ListView.builder(
            itemCount: groups.length,
            itemBuilder: (_, i) => groupCard(i),
          );
          return Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  selected == null
                      ? (small
                            ? '长按拖入目标组，或先点选成员再点 +。'
                            : '把左侧成员拖入右侧策略组。展开组后可拖动排序。')
                      : '已选 ${_nodeDisplayName(selected!)} · 点击目标组旁的 + 加入',
                  style: context.fl.compact,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                space,
                Expanded(
                  child: small
                      ? Column(
                          children: [
                            Expanded(flex: 4, child: palette(true)),
                            divider,
                            space,
                            Expanded(flex: 6, child: targets),
                          ],
                        )
                      : Row(
                          children: [
                            SizedBox(width: 285, child: palette(false)),
                            const SizedBox(width: 20),
                            Expanded(child: targets),
                          ],
                        ),
                ),
                space,
                FilledButton(
                  onPressed: edited
                      ? () => Navigator.pop(context, groups)
                      : null,
                  child: const Text('保存编排到草稿'),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}
