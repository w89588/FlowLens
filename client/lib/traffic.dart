part of 'main.dart';

class _DetailActions extends StatelessWidget {
  const _DetailActions({required this.compact, required this.children});
  final bool compact;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => compact
      ? SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: children),
        )
      : Wrap(children: children);
}

String routeDisposition(Json route) {
  final error = route['error']?.toString().trim() ?? '';
  final chain = (route['chain'] as List?) ?? const [];
  final exit = chain.firstOrNull;
  if (error == 'REJECT' ||
      error == 'REJECT-DROP' ||
      exit == 'REJECT' ||
      exit == 'REJECT-DROP') {
    return '拒绝';
  }
  if (error == '已阻止代理回环') return '已阻止';
  if (error.isNotEmpty) return '失败';
  if (exit == null &&
      (route['tls'] == '客户端拒绝了代理证书' || route['tls'] == '客户端 TLS 握手失败')) {
    return '握手失败';
  }
  if (exit == 'DIRECT') return '直连';
  // Interception emits a preliminary group name before the outbound dial.
  if (route['capture'] == true &&
      route['flow'] == null &&
      chain.length == 1 &&
      exit == route['policy']) {
    return '待确认';
  }
  return exit == null ? '待确认' : '代理';
}

final _androidUid = RegExp(r'^UID [0-9]+$', caseSensitive: false);

String _processLabel(String value) =>
    _androidUid.hasMatch(value) ? '$value · 包名未知' : value;

extension _Traffic on _Desk {
  String keyFor(Json r) =>
      view == 0 ? '${r['id']}:${r['flow'] ?? ''}' : '${r['id']}';
  String _owner(Json row, Json? route) {
    final name = route?['process'];
    return name is String && name.isNotEmpty ? name : row['processName'] ?? '';
  }

  String processName(Json row) =>
      _owner(row, view == 0 ? row : _linkedRoute(row));

  // A hidden route cannot donate its process to a row, or bypass an app
  // exclusion by falling back to the request's own process name.
  bool _matchesPolicy(Json row, CaptureFilter filters) {
    final route = view == 0
        ? row
        : row['request'] is Map
        ? routeByFlow[row['id']]
        : null;
    final owner = _owner(row, route);
    if (!filters.matches(row, process: owner)) return false;
    if (view == 0 ||
        route == null ||
        owner == row['processName'] ||
        filters.values('apps').isEmpty &&
            filters.values('excludeApps').isEmpty) {
      return true;
    }
    return filters.matchesLinkedRoute(row, route, process: owner) ||
        filters.matches(row);
  }

  String destination(Json r) => view == 0
      ? CaptureEndpoint(r).primary
      : r['request']?['url'] ?? r['url'] ?? r['target'] ?? '';
  String chain(Json r) => ((r['chain'] as List?) ?? []).reversed
      .whereType<String>()
      .map(_nodeDisplayName)
      .join(' → ');

  Json? _linkedRoute(Json row) {
    final filters = policy;
    if (filters == null) return null;
    if (view == 0) return filters.matches(row) ? row : null;
    if (row['request'] == null) return null;
    final route = routeByFlow[row['id']];
    return route != null &&
            filters.matchesLinkedRoute(row, route, process: _owner(row, route))
        ? route
        : null;
  }

  /// Keep the quick filters when switching protocols, including linked flows.
  Future<void> pickView(int index, {String? linked}) async {
    final query = filter.value;
    final process = app;
    update(() {
      view = index;
      resetView();
      filter.value = query;
      search = query.text;
      app = process;
    });
    final key = generation;
    await refresh(force: true);
    if (linked == null || !mounted || generation != key || view != index) {
      return;
    }
    final row = _visibleRow(linked);
    if (row == null) {
      notify('关联请求不在当前结果中');
    } else {
      await pickRow(row);
    }
  }

  Iterable<Json> _sourceRows() sync* {
    final seen = <int>{};
    for (final row in rows) {
      if (view == 0 && !seen.add(row['id'])) continue;
      if (view == 4 && !stars.contains(row['id'])) continue;
      yield row;
    }
  }

  bool _matchesRow(Json r, {bool checkApp = true}) {
    final filters = policy;
    if (filters == null ||
        !_matchesPolicy(r, filters) ||
        view == 4 && !stars.contains(r['id']) ||
        checkApp && app.isNotEmpty && app != processName(r)) {
      return false;
    }
    if (search.isEmpty) return true;
    final route = _linkedRoute(r);
    if (search.startsWith('节点=')) {
      final name = search.substring(3);
      return name.isNotEmpty && route != null && _routeExit(route) == name;
    }
    final text = [
      processName(r),
      destination(r),
      r['request']?['method'],
      r['method'],
      r['response']?['status'],
      r['statusCode'],
      r['status'],
      r['kind'],
      route?['rule'],
      r['error'],
      route?['tls'],
      if (route?['tls'] == _tlsBypass) _tlsLabel(route),
      if (route != null) ...[
        route['host'],
        route['ip'],
        route['target'],
        if (view != 0) CaptureEndpoint(route).primary,
        chain(route),
        routeDisposition(route),
      ],
    ].whereType<Object>().join(' ');
    return text.toLowerCase().contains(search.toLowerCase());
  }

  Json? _visibleRow(String key) {
    for (final row in _sourceRows()) {
      if (keyFor(row) == key && _matchesRow(row)) return row;
    }
    return null;
  }

  void _dropDetail() {
    feed.resetDetail();
    workspace.clearPayload();
    if (viewID.isEmpty && detail.isEmpty) return;
    viewID = '';
    detail = {};
    requestTab = 0;
    detailsVersion.value++;
  }

  // Called inside setState after every refresh. An unreadable policy locks
  // the window instead of briefly falling back to an unfiltered list.
  void syncFilter(CaptureFilter? next) {
    final changed = next?.signature != policy?.signature;
    policy = next;
    // A row menu can open a route dialog without selecting the row. For
    // HTTP, a snapshot can also replace the route without changing status.
    if (routeDialogOpen || changed && viewID.isEmpty) detailsVersion.value++;
    if (changed ||
        next == null ||
        viewID.isNotEmpty &&
            (_visibleRow(viewID) == null ||
                detail.isNotEmpty &&
                    (keyFor(detail) != viewID || !_matchesRow(detail)))) {
      _dropDetail();
    }
  }

  void _selectApp(String name) => update(() {
    app = name;
    _dropDetail();
  });

  void _search(String text) => update(() {
    search = text;
    _dropDetail();
  });

  Future<void> _applyPolicy(CaptureFilter next) async {
    await perform(() async {
      await local!.post('/flowlens/filters', next.toJson());
      if (!mounted) return;
      update(() {
        syncFilter(next);
        _dropDetail();
      });
    });
  }

  Future<void> _editPolicy() async {
    final current = policy ?? CaptureFilter.fromJson(const {});
    final source = _sourceRows().toList();
    final next = await showDialog<CaptureFilter>(
      context: context,
      builder: (c) => _CapturePolicyEditor(
        policy: current,
        chooseProcesses: chooseRunningProcesses,
        total: source.length,
        preview: (draft) =>
            source.where((r) => _matchesPolicy(r, draft)).length,
      ),
    );
    if (next != null && mounted) await _applyPolicy(next);
  }

  Future<void> _clearFilters() async {
    if (policy?.active == true) {
      await _applyPolicy(CaptureFilter.fromJson(const {}));
      if (!mounted || policy?.active != false) return;
    }
    update(() {
      app = '';
      filter.clear();
      search = '';
      _dropDetail();
    });
  }

  Future<void> _exportResults() async {
    if (policy == null) return;
    final narrow =
        policy!.active || app.isNotEmpty || search.isNotEmpty || view == 4;
    if (narrow && view != 1 && view != 4) {
      notify('请切换到 HTTP 或已标记，导出当前匹配的会话');
      return;
    }
    final ids = narrow
        ? _sourceRows()
              .where((r) => _matchesRow(r))
              .map((r) => r['id'])
              .whereType<String>()
              .toList()
        : null;
    if (ids != null && ids.isEmpty) {
      notify('没有符合过滤条件的会话');
      return;
    }
    await save(true, sessionIds: ids);
  }

  // Keep the list and detail side by side on smaller desktop windows.
  // The application list can collapse independently into the filter menu.
  bool get _inlineDetails => contentWidth >= 850;

  Widget traffic() {
    final width = contentWidth;
    final compactTools = mobile || width < 620;
    final showApplications = width >= 1100 && !workspace.largePanel;
    final counts = <String, int>{};
    final data = <Json>[];
    final active =
        policy?.active == true || app.isNotEmpty || search.isNotEmpty;
    var total = 0;
    var available = 0;
    for (final r in _sourceRows()) {
      total++;
      if (!_matchesRow(r, checkApp: false)) continue;
      available++;
      final name = processName(r);
      if (name.isNotEmpty) counts[name] = (counts[name] ?? 0) + 1;
      if (app.isNotEmpty && app != name) continue;
      data.add(r);
    }
    final ordered = orderRows(data);
    final names = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    Widget processRow(String name, int total) {
      final on = app == name;
      return ListTile(
        dense: true,
        selected: on,
        selectedColor: context.fl.primary,
        selectedTileColor: context.fl.accentFill,
        contentPadding: const EdgeInsets.symmetric(horizontal: 13),
        minLeadingWidth: 12,
        horizontalTitleGap: 8,
        leading: Icon(
          name.isEmpty ? Icons.apps : Icons.terminal_rounded,
          size: 17,
        ),
        title: Tooltip(
          message: _processLabel(name),
          child: Text(
            name.isEmpty ? '所有应用' : _processLabel(name),
            style: const TextStyle(fontSize: 12),
            maxLines: _androidUid.hasMatch(name) ? 2 : 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        trailing: Text('$total', style: context.fl.compact),
        onTap: () => _selectApp(name),
      );
    }

    Future<void> action(String v) async {
      if (v == 'compose') return compose();
      if (v == 'save') return _exportResults();
      if (v == 'clear') {
        if (await confirm(
          '清空会话',
          '清除本次记录的所有请求、连接历史和标记，包括未显示的记录。保留过滤策略。',
          '清空',
        )) {
          update(() {
            stars.clear();
            workspace.reset();
            _dropDetail();
            rows = [];
            generation++;
          });
          await command('/flowlens/clear');
        }
        return;
      }
      if (!await confirm(
        '导入 HAR',
        '将文件内容添加到本机会话，不会发送网络请求。最多 20 MiB，只选择可信来源的文件。',
        '选择文件',
      )) {
        return;
      }
      await perform(() async {
        final result = await api.importArchive();
        if (result == null || !mounted) return;
        await pickView(1);
        notify('已导入 ${result["imported"]} 条会话');
      });
    }

    final rules = policy;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: filter,
                  onChanged: _search,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search, size: 20),
                    hintText: compactTools ? '搜索流量' : '搜索应用、域名、路径、状态码或节点',
                    hintStyle: TextStyle(fontSize: 13, color: context.fl.muted),
                    suffixIcon: search.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除搜索',
                            onPressed: () {
                              filter.clear();
                              _search('');
                            },
                            icon: const Icon(Icons.clear, size: 17),
                          ),
                  ),
                ),
              ),
              gap,
              TextButton.icon(
                onPressed: working ? null : _editPolicy,
                icon: const Icon(Icons.tune, size: 19),
                label: Text(
                  rules?.active == true ? '过滤 · ${rules!.count}' : '过滤',
                ),
                style: TextButton.styleFrom(
                  foregroundColor: rules?.active == true
                      ? context.fl.primary
                      : context.fl.text,
                  backgroundColor: rules?.active == true
                      ? context.fl.accentFill
                      : context.fl.surface,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                ),
              ),
              if (!compactTools)
                IconButton(
                  tooltip: '构造请求',
                  onPressed: () => compose(),
                  icon: Icon(
                    Icons.add_circle_outline,
                    color: context.fl.primary,
                  ),
                ),
              if (compactTools || !remote)
                PopupMenuButton<String>(
                  tooltip: compactTools ? '更多操作' : 'HAR 文件',
                  icon: Icon(
                    compactTools
                        ? Icons.more_vert
                        : Icons.import_export_rounded,
                    size: 22,
                  ),
                  onSelected: action,
                  itemBuilder: (_) => [
                    if (compactTools)
                      const PopupMenuItem(
                        value: 'compose',
                        child: Text('构造请求'),
                      ),
                    if (!remote) ...[
                      PopupMenuItem(
                        value: 'save',
                        enabled: rules != null,
                        child: Text(
                          active || view == 4 ? '导出匹配的 HTTP 会话' : '导出脱敏 HAR',
                        ),
                      ),
                      const PopupMenuItem(value: 'load', child: Text('导入 HAR')),
                      if (compactTools)
                        const PopupMenuItem(
                          value: 'clear',
                          child: Text('清空会话'),
                        ),
                    ],
                  ],
                ),
              if (!remote && !compactTools)
                IconButton(
                  tooltip: '清空会话',
                  onPressed: () => action('clear'),
                  icon: const Icon(Icons.delete_sweep_outlined, size: 22),
                ),
            ],
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: width < 760 && !mobile
              ? TextButtonTheme(
                  data: TextButtonThemeData(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                  ),
                  child: captureBar(data),
                )
              : captureBar(data),
        ),
        if (active && rules != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        if (app.isNotEmpty)
                          _FilterTag(
                            '应用 · ${_processLabel(app)}',
                            context.fl.secondary,
                          ),
                        if (search.startsWith('节点='))
                          _FilterTag('同一出口', context.fl.secondary)
                        else if (search.isNotEmpty)
                          _FilterTag('搜索中', context.fl.secondary),
                        for (final pair in CaptureFilter.labels.entries) ...[
                          if (rules.values(pair.key).isNotEmpty)
                            _FilterTag(
                              '${pair.value} · ${rules.values(pair.key).join('、')}',
                              context.fl.primary,
                            ),
                          if (rules
                              .values(CaptureFilter.exclude(pair.key))
                              .isNotEmpty)
                            _FilterTag(
                              '排除${pair.value} · ${rules.values(CaptureFilter.exclude(pair.key)).join('、')}',
                              context.fl.danger,
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
                TextButton(
                  onPressed: working ? null : _clearFilters,
                  child: const Text('清空过滤'),
                ),
              ],
            ),
          ),
        Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < views.length; i++)
                      InkWell(
                        onTap: () => pickView(i),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 11),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: i == view
                                    ? context.fl.primary
                                    : Colors.transparent,
                                width: 2,
                              ),
                            ),
                          ),
                          child: Text(
                            views[i],
                            style: TextStyle(
                              fontSize: 13,
                              color: i == view
                                  ? context.fl.primary
                                  : context.fl.muted,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (_inlineDetails)
              IconButton(
                tooltip: workspace.largePanel ? '还原详情宽度' : '放大详情',
                onPressed: () =>
                    update(() => workspace.largePanel = !workspace.largePanel),
                icon: Icon(
                  workspace.largePanel
                      ? Icons.close_fullscreen
                      : Icons.open_in_full,
                  size: 18,
                ),
              ),
            if (!showApplications)
              PopupMenuButton<String>(
                tooltip: '筛选应用',
                icon: Icon(
                  Icons.filter_alt_outlined,
                  color: app.isEmpty ? context.fl.muted : context.fl.primary,
                ),
                onSelected: _selectApp,
                itemBuilder: (_) => [
                  const PopupMenuItem(value: '', child: Text('所有应用')),
                  for (final n in names)
                    PopupMenuItem(value: n, child: Text(_processLabel(n))),
                ],
              ),
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Text(
                rules == null
                    ? '暂未加载'
                    : active
                    ? '${data.length} / $total 条'
                    : '${data.length} 条',
                style: context.fl.compact,
              ),
            ),
          ],
        ),
        divider,
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showApplications) ...[
                SizedBox(
                  width: 185,
                  child: Material(
                    color: context.fl.nav,
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              Text('应用', style: context.fl.compact),
                              const Spacer(),
                              Text(
                                '${names.length}',
                                style: context.fl.compact,
                              ),
                            ],
                          ),
                        ),
                        processRow('', available),
                        Expanded(
                          child: ListView.builder(
                            itemCount: names.length,
                            itemBuilder: (_, i) =>
                                processRow(names[i], counts[names[i]]!),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                edge,
              ],
              Expanded(
                child: Column(
                  children: [
                    Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      color: context.fl.surface,
                      child: Row(
                        children: [
                          SizedBox(
                            width: 73,
                            child: Text(
                              view == 0 ? '分流' : '方法',
                              style: context.fl.compact,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              mobile ? '目标地址与应用' : '目标地址',
                              style: context.fl.compact,
                            ),
                          ),
                          if (!mobile || view != 0)
                            Text(
                              view == 0 ? '进程' : '结果',
                              style: context.fl.compact,
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: rules == null
                          ? empty(
                              Icons.filter_alt_off_outlined,
                              '过滤策略未加载',
                              '为避免显示未筛选的记录，已暂停展示。请重试或重新设置过滤策略。',
                              action: TextButton(
                                onPressed: () => refresh(force: true),
                                child: const Text('重新加载'),
                              ),
                            )
                          : data.isEmpty && active
                          ? empty(
                              Icons.filter_alt_outlined,
                              '没有匹配的流量',
                              '不同条件需要同时满足。缺少所需字段的记录会隐藏，例如没有 HTTP 状态码的连接。',
                              action: TextButton(
                                onPressed: _editPolicy,
                                child: const Text('调整过滤策略'),
                              ),
                            )
                          : data.isEmpty
                          ? empty(
                              Icons.graphic_eq_rounded,
                              !running
                                  ? '开始一次网络调试'
                                  : view == 4
                                  ? stars.isEmpty
                                        ? '还没有标记'
                                        : '标记的会话已过期'
                                  : '等待请求',
                              !running
                                  ? '启动本机代理后，将测试应用指向代理端口。'
                                  : capture == 'off'
                                  ? '当前只记录连接。选择抓包范围后，重新发起请求。'
                                  : view == 4
                                  ? stars.isEmpty
                                        ? '在 HTTP 请求详情里点击星标。'
                                        : '星标只关联本次内核中的会话。长期保留请使用收藏夹。'
                                  : '新建立的连接会在这里显示。',
                              action: remote || running && capture != 'off'
                                  ? null
                                  : TextButton.icon(
                                      onPressed: !running
                                          ? () => command('/flowlens/start', {
                                              'port': port,
                                            })
                                          : captureMode,
                                      icon: Icon(
                                        running
                                            ? Icons.filter_alt_outlined
                                            : Icons.play_arrow,
                                      ),
                                      label: Text(
                                        running ? '设置抓包范围' : '启动本机代理',
                                      ),
                                    ),
                            )
                          : ListView.builder(
                              itemCount: ordered.length,
                              itemBuilder: (_, i) {
                                final r = ordered[i];
                                if (r.containsKey('_header')) {
                                  return Container(
                                    color: context.fl.nav,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 8,
                                    ),
                                    child: Text(
                                      '${r['_header']}  ·  ${r['count']}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: context.fl.compact.copyWith(
                                        color: context.fl.primary,
                                      ),
                                    ),
                                  );
                                }
                                return trafficRow(r);
                              },
                            ),
                    ),
                  ],
                ),
              ),
              if (_inlineDetails) ...[
                edge,
                SizedBox(
                  width: workspace.largePanel
                      ? width * .57
                      : (width * .34).clamp(350, 680).toDouble(),
                  child: Material(color: context.fl.nav, child: detailPane()),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget trafficRow(Json r) {
    final route = _linkedRoute(r);
    final endpoint = route == null ? null : CaptureEndpoint(route);
    final String target = view == 0 && endpoint != null
        ? endpoint.primary
        : destination(r);
    final compact = mobile;
    final tls = _tlsLabel(route);
    final rawName = _owner(r, route);
    final name = _processLabel(rawName);
    final String method = view == 0
        ? routeDisposition(r)
        : r['request']?['method'] ?? r['method'] ?? r['kind'] ?? 'WS';
    final String code = view == 0
        ? name
        : '${r['response']?['status'] ?? r['statusCode'] ?? r['status'] ?? ''}';
    final sub = [
      if (!compact) tls,
      if (view == 0) ...[
        ...?endpoint?.secondary,
        if (endpoint?.ipOnly == true) '未获取域名',
        r['protocol']?.toString().toUpperCase(),
        chain(r),
      ] else ...[
        '${r['duration'] ?? 0} ms',
        if (!compact) name,
        r['messageCount']?.toString(),
      ],
    ].whereType<String>().where((v) => v.isNotEmpty).join('  ·  ');
    final bad =
        method == '拒绝' ||
        method == '握手失败' ||
        (int.tryParse(code) ?? 0) >= 400 ||
        r['error'] != null;
    final color = bad
        ? context.fl.danger
        : method == 'GET' || method == '直连'
        ? context.fl.primary
        : context.fl.secondary;
    final tint = workspace.marked[keyFor(r)];
    final hasRoute = view == 0 || view == 1 || view == 4;
    return GestureDetector(
      onSecondaryTapUp: hasRoute && !workspace.multi
          ? (v) => showRouteMenu(r, v.globalPosition)
          : null,
      child: Material(
        color: keyFor(r) == viewID
            ? context.fl.accentFill
            : tint?.withValues(alpha: .12) ?? context.fl.canvas,
        child: InkWell(
          onLongPress: () => toggleRow(r),
          onTap: () => workspace.multi ? toggleRow(r) : pickRow(r),
          child: Container(
            constraints: const BoxConstraints(minHeight: 68),
            padding: EdgeInsets.symmetric(
              horizontal: 14,
              vertical: compact ? 9 : 4,
            ),
            decoration: BoxDecoration(
              border: Border(
                left: tint == null
                    ? BorderSide.none
                    : BorderSide(color: tint, width: 4),
                bottom: BorderSide(color: context.fl.border),
              ),
            ),
            child: Row(
              children: [
                if (workspace.multi)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Icon(
                      workspace.selected.contains(keyFor(r))
                          ? Icons.check_box
                          : Icons.check_box_outline_blank,
                      size: 18,
                      color: context.fl.primary,
                    ),
                  ),
                SizedBox(
                  width: 73,
                  child: Text(
                    method.toUpperCase(),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Tooltip(
                        message: target,
                        triggerMode: TooltipTriggerMode.manual,
                        child: Text(
                          target,
                          style: TextStyle(
                            fontSize: 13,
                            color: context.fl.text,
                          ),
                          maxLines: compact && view == 0 ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(height: 4),
                      if (sub.isNotEmpty)
                        Tooltip(
                          message: sub,
                          triggerMode: TooltipTriggerMode.manual,
                          child: Text(
                            sub,
                            style: context.fl.compact,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      if (compact && name.isNotEmpty)
                        Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.fl.compact,
                        ),
                      if (compact && tls is String && tls.isNotEmpty)
                        Text(
                          tls,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.fl.compact.copyWith(
                            color: bad
                                ? context.fl.danger
                                : context.fl.secondary,
                          ),
                        ),
                    ],
                  ),
                ),
                if (stars.contains(r['id']))
                  Icon(Icons.star, size: 15, color: context.fl.warning),
                if (!remote && workspace.favorites.containsKey(r['id']))
                  Icon(Icons.bookmark, size: 15, color: context.fl.primary),
                if (!compact || view != 0) ...[
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: compact ? 65 : 110),
                    child: Tooltip(
                      message: code,
                      triggerMode: TooltipTriggerMode.manual,
                      child: Text(
                        code,
                        maxLines: view == 0 && _androidUid.hasMatch(rawName)
                            ? 2
                            : 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.fl.compact.copyWith(
                          color: bad ? context.fl.danger : context.fl.muted,
                        ),
                      ),
                    ),
                  ),
                ],
                if (compact && hasRoute && !workspace.multi)
                  Builder(
                    builder: (c) => IconButton(
                      tooltip: '路由操作',
                      icon: const Icon(Icons.more_vert, size: 18),
                      onPressed: () => showRouteMenu(
                        r,
                        (c.findRenderObject() as RenderBox).localToGlobal(
                          Offset.zero,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> pickRow(Json r) async {
    final id = keyFor(r), key = generation;
    if (_visibleRow(id) == null) return;
    FocusScope.of(context).unfocus();
    update(() {
      feed.resetDetail();
      workspace.clearPayload();
      viewID = id;
      detail = {};
      requestTab = 0;
    });
    try {
      final Json item = view == 0
          ? r
          : await api.read('${paths[view]}/${r['id']}');
      if (!mounted || generation != key || viewID != id) return;
      // A pushed delta can finish loading a newer detail before the first read.
      final current = detail.isEmpty ? item : detail;
      if (keyFor(current) != id ||
          _visibleRow(id) == null ||
          !_matchesRow(current)) {
        update(_dropDetail);
        return;
      }
      if (detail.isEmpty) update(() => detail = item);
      if (!_inlineDetails) {
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (c) => SafeArea(
            top: false,
            child: FractionallySizedBox(
              heightFactor: .9,
              child: ValueListenableBuilder<int>(
                valueListenable: detailsVersion,
                builder: (c, _, _) {
                  if (viewID != id || detail.isEmpty) {
                    final route = ModalRoute.of(c);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (route?.isActive == true) {
                        route!.navigator?.removeRoute(route);
                      }
                    });
                    return const SizedBox.shrink();
                  }
                  return StatefulBuilder(
                    builder: (c, change) => detailPane(rebuildSheet: change),
                  );
                },
              ),
            ),
          ),
        );
        if (mounted && !_inlineDetails && generation == key && viewID == id) {
          update(_dropDetail);
        }
      }
    } catch (e) {
      notify('$e');
    }
  }

  Widget detailPane({StateSetter? rebuildSheet}) {
    if (detail.isEmpty || _visibleRow(viewID) == null || !_matchesRow(detail)) {
      return empty(Icons.subject_rounded, '查看详情', '选择一条连接或请求，查看分流结果与报文。');
    }
    final r = detail;
    final isHttp = r['request'] != null;
    final route = _linkedRoute(r);
    final endpoint = route == null ? null : CaptureEndpoint(route);
    final advice = _tlsAdvice(r, route, remote: remote);
    final routeSummary = [
      if (endpoint != null) ...[
        if (view != 0 && endpoint.host != _targetHost(r, route!))
          endpoint.primary,
        ...endpoint.secondary,
        if (endpoint.ipOnly && view == 0) '未获取域名',
      ],
      route?['rule'],
      if (route != null) chain(route),
    ].whereType<String>().where((v) => v.isNotEmpty).join('  ·  ');
    final id = r['id'];
    final selectedKey = viewID;
    final selection = feed.selection;
    bool stillVisible() =>
        mounted &&
        selection == feed.selection &&
        viewID == selectedKey &&
        detail.isNotEmpty &&
        _visibleRow(selectedKey) != null &&
        _matchesRow(detail);
    final tabs = isHttp ? ['请求', '响应', '分流'] : ['详情'];
    dynamic content = r;
    if (isHttp) {
      content = requestTab == 0
          ? r['request']
          : requestTab == 1
          ? r['response']
          : route;
    }
    String payload(dynamic v) {
      if (v is! Map) return v == null ? '暂无数据' : pretty.convert(v);
      final copy = Map.of(v);
      final body = copy.remove('body');
      String result = pretty.convert(copy);
      if (body != null) {
        String value = body.toString();
        try {
          value = pretty.convert(jsonDecode(value));
        } catch (_) {}
        result += '\n\n$value';
      }
      return result;
    }

    final stream = !isHttp && r['messages'] is List;
    final smallHeight = MediaQuery.sizeOf(context).height < 630;
    final text = stream ? '' : workspace.formatPayload(content, payload);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            12,
            smallHeight ? 0 : 12,
            6,
            smallHeight ? 0 : 6,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  destination(r),
                  style: mono.copyWith(color: context.fl.text),
                  maxLines: smallHeight ? 1 : 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (view == 0 || isHttp)
                IconButton(
                  tooltip: '路由与时序',
                  onPressed: () => showRouteDetails(r),
                  icon: const Icon(Icons.route_outlined, size: 18),
                ),
              if (!stream)
                IconButton(
                  tooltip: '查看 JSON 树',
                  onPressed: () => openCaptureJson(
                    context,
                    content,
                    revision: detailsVersion,
                    visible: stillVisible,
                  ),
                  icon: const Icon(Icons.account_tree_outlined, size: 18),
                ),
              if (isHttp)
                IconButton(
                  tooltip: '标记',
                  onPressed: () async {
                    if (sharedMarks) {
                      await markSessions({
                        'ids': [id],
                        'starred': !stars.contains(id),
                      });
                      if (mounted && viewID == id) rebuildSheet?.call(() {});
                      return;
                    }
                    update(() {
                      if (!stars.remove(id)) stars.add(id);
                      if (view == 4 && !stars.contains(id)) _dropDetail();
                    });
                    rebuildSheet?.call(() {});
                  },
                  icon: Icon(
                    stars.contains(id) ? Icons.star : Icons.star_border,
                    color: context.fl.warning,
                    size: 20,
                  ),
                ),
              IconButton(
                tooltip: '复制',
                onPressed: () => copyText(stream ? payload(content) : text),
                icon: const Icon(Icons.copy, size: 18),
              ),
            ],
          ),
        ),
        if (routeSummary.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              routeSummary,
              style: context.fl.compact.copyWith(color: context.fl.primary),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        if (route?['tls'] != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(
              'TLS · ${_tlsLabel(route)}',
              style: context.fl.compact.copyWith(
                color: advice == null || route?['tls'] == _tlsBypass
                    ? context.fl.secondary
                    : context.fl.danger,
              ),
              maxLines: smallHeight ? 1 : 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        if (r['error'] != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              r['error'],
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: context.fl.danger),
            ),
          ),
        if (isHttp)
          Wrap(
            children: [
              for (int i = 0; i < tabs.length; i++)
                TextButton(
                  onPressed: () {
                    update(() => requestTab = i);
                    rebuildSheet?.call(() {});
                  },
                  child: Text(
                    tabs[i],
                    style: TextStyle(
                      color: requestTab == i
                          ? context.fl.primary
                          : context.fl.muted,
                    ),
                  ),
                ),
            ],
          ),
        divider,
        Expanded(
          child: stream
              ? _CaptureAccess(
                  signal: detailsVersion,
                  visible: stillVisible,
                  child: _StreamMessages(
                    key: ValueKey(id),
                    row: r,
                    paused: feed.detailPaused,
                    onPause: setStreamPaused,
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (advice != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(advice, style: context.fl.compact),
                        ),
                      SelectableText(
                        text,
                        style: mono.copyWith(color: context.fl.secondary),
                      ),
                    ],
                  ),
                ),
        ),
        divider,
        if (isHttp)
          _DetailActions(
            compact: smallHeight,
            children: [
              TextButton.icon(
                onPressed: () => _openCapturePreview(
                  context,
                  r,
                  gateway: remote ? null : local,
                  revision: detailsVersion,
                  latest: () => stillVisible() ? detail : null,
                ),
                icon: const Icon(Icons.vertical_split_outlined, size: 18),
                label: Text(rebuildSheet == null ? '并排查看' : '报文预览'),
              ),
              if (!remote)
                TextButton.icon(
                  onPressed: () async {
                    await _saveFavorite(r);
                    if (mounted && viewID == id) rebuildSheet?.call(() {});
                  },
                  icon: Icon(
                    workspace.favorites.containsKey(id)
                        ? Icons.bookmark
                        : Icons.bookmark_border,
                    size: 18,
                  ),
                  label: Text(
                    workspace.favorites[id] ?? '收藏到分组',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              TextButton.icon(
                onPressed: () => compose(id),
                icon: const Icon(Icons.replay, size: 18),
                label: const Text('编辑重发'),
              ),
              if (!remote)
                TextButton(
                  onPressed: () => _openRequests(create: true),
                  child: const Text('存为模板'),
                ),
              TextButton(
                onPressed: () => copyCurl(id),
                child: const Text('复制 cURL'),
              ),
              TextButton(
                onPressed: () => breakRule(destination(r)),
                child: const Text('设断点'),
              ),
            ],
          )
        else if (r['flow'] != null)
          TextButton(
            onPressed: () async {
              if (rebuildSheet != null) Navigator.pop(context);
              await pickView(1, linked: r['flow']);
            },
            child: const Text('查看关联请求'),
          ),
      ],
    );
  }

  void copyText(String s) {
    Clipboard.setData(ClipboardData(text: s));
    notify('已复制');
  }

  Future<void> copyCurl(String id) async {
    if (!await confirm('复制 cURL', '命令可能包含当前会话的请求头和正文，请妥善保管。', '复制')) return;
    if (viewID != id || _visibleRow(id) == null) return;
    await perform(() async {
      final seed = await api.read('/api/sessions/$id/compose');
      if (viewID != id || _visibleRow(id) == null) return;
      String quote(dynamic v) => "'${v.toString().replaceAll("'", "'\\''")}'";
      final cmd = [
        'curl',
        '-X',
        quote(seed['method']),
        quote(seed['url']),
        for (final h in seed['headers'] ?? [])
          '-H ${quote('${h[0]}: ${h[1]}')}',
        if (seed['body'] != null) '--data-raw ${quote(seed['body'])}',
      ];
      copyText(cmd.join(' '));
    });
  }
}
