part of 'main.dart';

class TopologyPage extends StatefulWidget {
  const TopologyPage({super.key, required this.gateway, this.frame});
  final Gateway gateway;
  final SectionFrame? frame;
  @override
  State<TopologyPage> createState() => _TopologyPageState();
}

class _TopologyPageState extends State<TopologyPage>
    with WidgetsBindingObserver {
  Timer? polling;
  bool paused = false, visible = true, busy = false, failed = false;
  _TopoLive? live;
  int focus = 0;
  List<int>? trace;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!widget.gateway.remote) fetch();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    polling?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    visible = state == AppLifecycleState.resumed;
    if (visible && !paused) {
      fetch();
    } else {
      polling?.cancel();
    }
  }

  void schedule() {
    polling?.cancel();
    if (!paused && visible && !widget.gateway.remote) {
      polling = Timer(const Duration(seconds: 2), () {
        if (!mounted) return;
        if (ModalRoute.of(context)?.isCurrent == false) {
          schedule();
        } else {
          fetch();
        }
      });
    }
  }

  Future<void> fetch() async {
    if (!mounted || busy || !visible || widget.gateway.remote) return;
    polling?.cancel();
    busy = true;
    try {
      final revision = live?.data['revision'];
      final Json data = await widget.gateway.read(
        '/flowlens/topology${revision == null ? '' : '?graph=$revision'}',
      );
      if (!mounted ||
          widget.gateway.remote ||
          !visible ||
          (paused && live != null)) {
        return;
      }
      final graph = data['nodes'] == null && revision == data['revision']
          ? live!.graph
          : _TopoGraph(_maps(data['nodes']));
      if (graph.nodes.isEmpty || data['revision'] == null) {
        throw const FormatException();
      }
      final result = _TopoLive(graph, data);
      setState(() {
        if (revision != data['revision']) {
          focus = result.initial;
          trace = null;
        }
        live = result;
        failed = false;
      });
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      busy = false;
      if (mounted) schedule();
    }
  }

  void pick(int group, List<int>? route) {
    setState(() {
      focus = group;
      trace = route;
    });
  }

  Future<void> browse(_TopoLive snap, bool paths) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (c) => FractionallySizedBox(
        heightFactor: .8,
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
          child: _TopoBrowser(
            live: snap,
            focus: focus,
            initialPaths: paths,
            current: trace?.join('.'),
            onChoose: (id, path) {
              Navigator.pop(c);
              if (snap.graph == live?.graph) pick(id, path);
            },
          ),
        ),
      ),
    );
  }

  Widget dashboard(_TopoLive snap) => LayoutBuilder(
    builder: (context, bounds) {
      final wide = bounds.maxWidth >= 896;
      final tight = bounds.maxHeight < 350;
      final data = snap.data;
      final mode = _miModes[data['mode'].toString().toLowerCase()] ?? '未知模式';
      final at = DateTime.fromMillisecondsSinceEpoch(data['at'])
          .toLocal()
          .toString()
          .substring(11, 19);
      final status = paused
          ? '已暂停'
          : failed
          ? '更新失败，保留上次数据'
          : '每 2 秒刷新';
      Widget metric(String text, String value, Color color) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text, style: context.fl.compact),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w600,
                  fontSize: 19,
                ),
              ),
            ),
          ],
        ),
      );
      return Column(
        children: [
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: wide ? 24 : 14,
              vertical: 12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!tight)
                  Row(
                    children: [
                      metric('活跃连接', '${data['active']}', context.fl.text),
                      metric(
                        '实时上传',
                        data['ready'] == true
                            ? '${_topoBytes(data['up'])}/s'
                            : '—',
                        context.fl.primary,
                      ),
                      metric(
                        '实时下载',
                        data['ready'] == true
                            ? '${_topoBytes(data['down'])}/s'
                            : '—',
                        context.fl.secondary,
                      ),
                      if (wide)
                        metric(
                          '活跃连接累计流量',
                          _topoBytes(data['upload'] + data['download']),
                          context.fl.text,
                        ),
                    ],
                  ),
                if (!tight) const SizedBox(height: 7),
                Text(
                  '$mode  ·  $at  ·  $status',
                  style: context.fl.compact.copyWith(
                    color: failed ? context.fl.danger : context.fl.muted,
                  ),
                ),
                if (data['limited'] == true)
                  Text(
                    '规模超过显示上限，部分节点、路径或统计已省略。',
                    style: TextStyle(color: context.fl.warning, fontSize: 12),
                  ),
                if (!wide)
                  Wrap(
                    children: [
                      TextButton.icon(
                        onPressed: () => browse(snap, false),
                        icon: const Icon(Icons.account_tree_outlined, size: 17),
                        label: Text('策略组 ${snap.graph.groups.length}'),
                      ),
                      TextButton.icon(
                        onPressed: () => browse(snap, true),
                        icon: Icon(
                          Icons.route_outlined,
                          size: 17,
                          color: context.fl.secondary,
                        ),
                        label: Text(
                          '活跃路径 ${snap.flows.length}',
                          style: TextStyle(color: context.fl.secondary),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          divider,
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (wide) ...[
                  SizedBox(
                    width: 306,
                    child: _TopoBrowser(
                      live: snap,
                      focus: focus,
                      current: trace?.join('.'),
                      initialPaths: false,
                      onChoose: pick,
                    ),
                  ),
                  edge,
                ],
                Expanded(
                  child: _TopoDetail(
                    key: ValueKey((snap.graph, focus, trace?.join('.'))),
                    live: snap,
                    focus: focus,
                    trace: trace,
                    onChoose: pick,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );

  void explain() => showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      scrollable: true,
      title: const Text('如何看拓扑'),
      content: const SizedBox(
        width: 410,
        child: Text(
          '绿色标出策略组当前选中的成员。蓝色标出活跃连接实际经过的路径。切换策略后，旧连接可能继续走原出口。负载均衡按连接选择，不指定固定出口。\n\n'
          '只读取本机内核的策略关系及活跃连接计数，不开启抓包、解密或测速。速率按两次采样时仍活跃的连接统计，短连接可能未计入。累计流量包含当前活跃连接自建立以来的上传和下载。\n\n'
          '拓扑接口不返回目标网址、进程、服务器地址或请求内容。名称中的链接、UUID 等敏感信息会隐藏。离开后停止刷新，内核样本会在 8 秒后过期。',
          style: TextStyle(height: 1.55),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('知道了')),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final actions = <Widget>[
      if (!widget.gateway.remote) ...[
        IconButton(
          tooltip: '如何看拓扑',
          icon: const Icon(Icons.help_outline),
          onPressed: explain,
        ),
        IconButton(
          tooltip: paused ? '恢复实时刷新' : '暂停实时刷新',
          icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
          onPressed: () {
            setState(() => paused = !paused);
            if (paused) {
              polling?.cancel();
            } else {
              fetch();
            }
          },
        ),
      ],
    ];
    final body = SafeArea(
      top: false,
      child: widget.gateway.remote
          ? const Center(child: Text('仅可查看本机的策略拓扑'))
          : live == null
          ? Center(
              child: failed
                  ? TextButton(
                      onPressed: fetch,
                      child: const Text('本机内核暂不可用，点击重试'),
                    )
                  : const CircularProgressIndicator(),
            )
          : dashboard(live!),
    );
    final frame = widget.frame;
    if (frame != null) return frame(body, actions);
    return Scaffold(
      appBar: AppBar(title: const Text('策略拓扑'), actions: actions),
      body: body,
    );
  }
}

typedef _TopoChoose = void Function(int root, List<int>? trace);

class _TopoBrowser extends StatefulWidget {
  const _TopoBrowser({
    required this.live,
    required this.focus,
    required this.current,
    required this.onChoose,
    required this.initialPaths,
  });
  final _TopoLive live;
  final int focus;
  final String? current;
  final _TopoChoose onChoose;
  final bool initialPaths;
  @override
  State<_TopoBrowser> createState() => _TopoBrowserState();
}

class _TopoBrowserState extends State<_TopoBrowser> {
  late bool paths = widget.initialPaths;
  String query = '';
  @override
  Widget build(BuildContext context) {
    final live = widget.live, graph = live.graph;
    bool passes(int id) => graph.label(id).toLowerCase().contains(query);
    final groups = graph.groups
        .where((id) => query.isEmpty || passes(id))
        .toList();
    final flows = live.flows
        .where((flow) => query.isEmpty || flow.route.any(passes))
        .toList();
    final count = paths ? flows.length : groups.length;
    return Material(
      color: context.fl.nav,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                for (final pick in [false, true])
                  Expanded(
                    child: TextButton(
                      style: TextButton.styleFrom(
                        backgroundColor: pick == paths
                            ? context.fl.surface
                            : null,
                        foregroundColor: pick == paths
                            ? (pick ? context.fl.secondary : context.fl.primary)
                            : context.fl.muted,
                      ),
                      onPressed: () => setState(() => paths = pick),
                      child: Text(
                        pick
                            ? '活跃路径 ${live.flows.length}'
                            : '策略组 ${graph.groups.length}',
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(10),
            child: TextField(
              decoration: InputDecoration(
                hintText: paths ? '筛选经过的策略组或节点' : '筛选策略组',
                prefixIcon: const Icon(Icons.search, size: 18),
              ),
              onChanged: (v) => setState(() => query = v.trim().toLowerCase()),
            ),
          ),
          Expanded(
            child: count == 0
                ? Center(
                    child: Text(
                      query.isNotEmpty
                          ? '没有匹配项'
                          : paths
                          ? '暂无活跃路径'
                          : '暂无策略组',
                      style: context.fl.compact,
                    ),
                  )
                : ListView.builder(
                    key: ValueKey(paths),
                    itemCount: count,
                    itemBuilder: (context, i) {
                      if (paths) {
                        final f = flows[i];
                        return ListTile(
                          key: ValueKey('flow-${f.id}'),
                          selected: f.id == widget.current,
                          selectedTileColor: context.fl.accentFill,
                          selectedColor: context.fl.secondary,
                          title: Text(
                            f.route.map(graph.label).join(' → '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          subtitle: Text(
                            '${f.active} 条连接\n${live.data['ready'] == true ? f.traffic : f.size}',
                            style: context.fl.compact,
                          ),
                          onTap: () => widget.onChoose(f.route.first, f.route),
                        );
                      }
                      final id = groups[i], node = graph.nodes[id];
                      final active = live.through[id] ?? 0;
                      return ListTile(
                        key: ValueKey('group-$id'),
                        selected: id == widget.focus && widget.current == null,
                        selectedTileColor: context.fl.accentFill,
                        title: Text(
                          node.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        subtitle: Text(
                          '${node.type} · ${node.count} 成员',
                          style: context.fl.compact,
                        ),
                        trailing: active == 0
                            ? null
                            : Text(
                                '$active 条',
                                style: TextStyle(color: context.fl.secondary),
                              ),
                        onTap: () => widget.onChoose(id, null),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

// The graph changes less often than the connection counters. Numeric references
// keep credentials out of IDs and avoid re-decoding a subscription every tick.
String _topoBytes(num n) {
  if (n < 1024) return '$n B';
  var v = n / 1024;
  for (final unit in ['KB', 'MB', 'GB', 'TB']) {
    if (v < 1024 || unit == 'TB') {
      return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} $unit';
    }
    v /= 1024;
  }
  return '—';
}

class _TopoNode {
  _TopoNode(Json item)
    : name = _nodeDisplayName(item['name']),
      type = switch (item['kind']) {
        'Selector' => '手动选择',
        'Fallback' => '故障转移',
        'URLTest' => '自动测速',
        'LoadBalance' => '负载均衡',
        'Direct' => '直连',
        'Reject' => '拒绝',
        'Unknown' => '未知',
        _ => item['kind'] as String,
      },
      group = item['group'] == true,
      count = item['count'] ?? 0,
      children = (item['members'] as List? ?? const []).cast<int>();
  final String name, type;
  final bool group;
  final int count;
  final List<int> children;
}

class _TopoGraph {
  _TopoGraph(List<Json> rows)
    : nodes = rows.map(_TopoNode.new).toList(growable: false) {
    for (var i = 1; i < nodes.length; i++) {
      if (nodes[i].group) groups.add(i);
    }
  }
  final List<_TopoNode> nodes;
  final groups = <int>[];
  bool valid(int id) => id >= 0 && id < nodes.length;
  String label(int id) => nodes[id].name;
}

class _TopoFlow {
  _TopoFlow(this.data) : route = (data['hops'] as List).cast<int>();
  final Json data;
  final List<int> route;
  int get active => data['active'];
  String get id => route.join('.');
  String get size =>
      '↑ ${_topoBytes(data['upload'])}   ↓ ${_topoBytes(data['download'])}';
  String get traffic =>
      '↑ ${_topoBytes(data['up'])}/s   ↓ ${_topoBytes(data['down'])}/s';
}

class _TopoLive {
  _TopoLive(this.graph, this.data) {
    for (final e in (data['selected'] as Map).entries) {
      final id = int.tryParse('${e.key}');
      if (id != null && graph.valid(id) && graph.valid(e.value)) {
        chosen[id] = e.value;
      }
    }
    for (final raw in _maps(data['paths'])) {
      final flow = _TopoFlow(raw);
      if (flow.route.isEmpty || !flow.route.every(graph.valid)) continue;
      flows.add(flow);
      for (final id in flow.route.toSet()) {
        through[id] = (through[id] ?? 0) + flow.active;
      }
      for (var i = 1; i < flow.route.length; i++) {
        final key = (flow.route[i - 1], flow.route[i]);
        edges[key] = (edges[key] ?? 0) + flow.active;
      }
    }
  }
  final _TopoGraph graph;
  final Json data;
  final chosen = <int, int>{};
  final flows = <_TopoFlow>[];
  final through = <int, int>{};
  final edges = <(int, int), int>{};
  int get initial {
    final groups = graph.groups;
    if (data['mode'] == 'global') {
      final global = groups
          .where((i) => graph.label(i) == 'GLOBAL')
          .firstOrNull;
      if (global != null) return global;
    }
    for (final f in flows) {
      if (graph.nodes[f.route.first].group) return f.route.first;
    }
    final children = <int>{};
    for (final g in groups) {
      if (graph.label(g) != 'GLOBAL') children.addAll(graph.nodes[g].children);
    }
    return groups
            .where((i) => graph.label(i) != 'GLOBAL' && !children.contains(i))
            .firstOrNull ??
        groups.firstOrNull ??
        flows.firstOrNull?.route.first ??
        (graph.nodes.length > 1 ? 1 : 0);
  }

  List<int> selection(int root) {
    final route = [root];
    while (route.length < 32) {
      final next = chosen[route.last];
      if (next == null || route.contains(next)) break;
      route.add(next);
    }
    return route;
  }
}

class _TopoDetail extends StatefulWidget {
  const _TopoDetail({
    super.key,
    required this.live,
    required this.focus,
    required this.trace,
    required this.onChoose,
  });
  final _TopoLive live;
  final int focus;
  final List<int>? trace;
  final _TopoChoose onChoose;
  @override
  State<_TopoDetail> createState() => _TopoDetailState();
}

class _TopoDetailState extends State<_TopoDetail> {
  final open = <String, bool>{};
  final limits = <String, int>{};
  String search = '';
  _TopoGraph get graph => widget.live.graph;

  // Only materialise the open branches. Initial preview sizes are independent
  // of the total number of proxies in the effective profile.
  List<_TopoBranch> branches(List<int> path) {
    final rows = <_TopoBranch>[];
    final live = widget.live;
    final chosen = live.selection(widget.focus);
    void visit(List<int> route, String key, List<bool> wires) {
      final id = route.last;
      final children = graph.nodes[id].children;
      final depth = route.length;
      final onRoute = path.length >= depth && path.take(depth).join('.') == key;
      final actual = onRoute && path.length > depth ? path[depth] : null;
      final next = live.chosen[id];
      final ordered = <int>{?actual, ?next, ...children};
      if (search.isNotEmpty && depth == 1) {
        ordered.removeWhere(
          (id) => !graph.label(id).toLowerCase().contains(search),
        );
      }
      final num = limits[key] ?? 48;
      final remaining = ordered.length - num;
      int seen = 0;
      for (final child in ordered.take(num)) {
        seen++;
        final branchKey = '$key.$child';
        final isActual = actual == child && widget.trace != null;
        final isChosen =
            chosen.length > depth &&
            chosen.take(depth + 1).join('.') == branchKey;
        final expand =
            graph.nodes[child].group && depth < 32 && !route.contains(child);
        final expanded = expand && (open[branchKey] ?? (isActual || isChosen));
        final last = seen == ordered.length;
        rows.add(
          _TopoBranch(
            id: child,
            key: branchKey,
            wires: wires,
            last: last,
            active: live.edges[(id, child)] ?? 0,
            chosen: next == child,
            color: isActual
                ? context.fl.secondary
                : isChosen
                ? context.fl.primary
                : context.fl.border,
            canExpand: expand,
            expanded: expanded,
          ),
        );
        if (expanded) {
          visit([...route, child], branchKey, [...wires, !last]);
        }
      }
      if (remaining > 0) {
        rows.add(
          _TopoBranch(
            id: id,
            key: key,
            wires: wires,
            last: true,
            remaining: remaining,
            color: context.fl.border,
          ),
        );
      }
    }

    visit([widget.focus], '${widget.focus}', []);
    return rows;
  }

  Widget pathPanel(List<int> path, Color color, String name) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          name,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 3,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (var i = 0; i < path.length; i++) ...[
              if (i > 0) Icon(Icons.east_rounded, size: 17, color: color),
              Material(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(color: color.withValues(alpha: .55)),
                ),
                color: color.withValues(alpha: .085),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: graph.nodes[path[i]].group
                      ? () => widget.onChoose(path[i], null)
                      : null,
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 216),
                    padding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 10,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          graph.nodes[path[i]].group
                              ? Icons.hub_outlined
                              : Icons.outbound_outlined,
                          size: 17,
                          color: color,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            graph.label(path[i]),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        if (graph.nodes[path.last].group && color == context.fl.primary) ...[
          const SizedBox(height: 6),
          Text(
            graph.nodes[path.last].type == '负载均衡'
                ? '负载均衡按连接选择出口，请查看活跃路径。'
                : '此组暂无固定出口，或层级过深。',
            style: context.fl.compact,
          ),
        ],
      ],
    );
  }

  Widget heading(List<int> chosen) {
    final live = widget.live;
    final id = widget.focus;
    final node = graph.nodes[id];
    final trace = widget.trace;
    final actual = trace == null
        ? null
        : live.flows.where((f) => f.id == trace.join('.')).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (trace != null) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  actual == null
                      ? '此路径已不在活跃列表'
                      : '${actual.active} 条连接 · ${actual.size}',
                  style: TextStyle(fontSize: 13, color: context.fl.secondary),
                ),
              ),
              TextButton(
                onPressed: () => widget.onChoose(id, null),
                child: const Text('取消高亮'),
              ),
            ],
          ),
          if (actual != null && live.data['ready'] == true)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '当前路径速率  ${actual.traffic}',
                style: context.fl.compact,
              ),
            ),
          pathPanel(trace, context.fl.secondary, '连接实际路径'),
          space,
          divider,
          space,
        ],
        if (node.group) pathPanel(chosen, context.fl.primary, '当前选中路径'),
        if (!node.group && trace == null)
          pathPanel([id], context.fl.primary, '独立出口'),
        space,
        if (node.group) ...[
          const SizedBox(height: 8),
          TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search, size: 20),
              hintText: '在当前组中筛选直接成员',
            ),
            onChanged: (v) => setState(() => search = v.trim().toLowerCase()),
          ),
          space,
        ],
        Row(
          children: [
            Icon(
              Icons.account_tree_outlined,
              color: context.fl.primary,
              size: 20,
            ),
            gap,
            Expanded(
              child: Text(
                node.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            gap,
            Text(
              '${live.through[id] ?? 0} 条活跃',
              style: context.fl.compact.copyWith(color: context.fl.secondary),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          node.group
              ? '${node.type} · ${node.count} 成员 · 点击子组展开'
              : '${node.type} · 直接命中此出口',
          style: context.fl.compact,
        ),
        const SizedBox(height: 6),
      ],
    );
  }

  Widget branch(_TopoBranch b, bool small) {
    final node = graph.nodes[b.id];
    final active = b.active > 0;
    final color = b.color == context.fl.border && active
        ? context.fl.secondary.withValues(alpha: .48)
        : b.color;
    final width =
        (small ? 14.0 : 22.0) * (b.wires.length.clamp(0, small ? 4 : 12) + 1);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: width,
          child: CustomPaint(
            painter: _TopoWires(
              b.wires,
              b.last,
              color,
              small,
              context.fl.border,
            ),
          ),
        ),
        Expanded(
          child: b.remaining > 0
              ? Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(
                      () => limits[b.key] = (limits[b.key] ?? 48) + 100,
                    ),
                    child: Text('加载更多 · 剩余 ${b.remaining}'),
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Material(
                    color: b.color == context.fl.border
                        ? context.fl.surface
                        : b.color.withValues(alpha: .10),
                    shape: RoundedRectangleBorder(
                      side: BorderSide(color: b.color),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: InkWell(
                      key: ValueKey('branch-${b.key}'),
                      borderRadius: BorderRadius.circular(9),
                      onTap: b.canExpand
                          ? () => setState(() => open[b.key] = !b.expanded)
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              b.canExpand
                                  ? (b.expanded
                                        ? Icons.keyboard_arrow_down_rounded
                                        : Icons.chevron_right_rounded)
                                  : Icons.outbound_outlined,
                              size: 19,
                              color: b.chosen
                                  ? context.fl.primary
                                  : context.fl.muted,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    node.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  Text(
                                    [
                                      node.type,
                                      if (node.group) '${node.count} 成员',
                                      if (b.chosen) '已选',
                                    ].join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: context.fl.compact.copyWith(
                                      color: b.chosen
                                          ? context.fl.primary
                                          : context.fl.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (active)
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: Text(
                                  '${b.active} 条',
                                  style: TextStyle(
                                    color: context.fl.secondary,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            if (node.group)
                              IconButton(
                                tooltip: '查看 ${node.name}',
                                icon: const Icon(
                                  Icons.center_focus_strong_outlined,
                                  size: 17,
                                ),
                                onPressed: () => widget.onChoose(b.id, null),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final chosen = widget.live.selection(widget.focus);
    final rows = branches(widget.trace ?? chosen);
    return LayoutBuilder(
      builder: (context, size) {
        final small = size.maxWidth < 520;
        return ListView.builder(
          padding: EdgeInsets.all(small ? 12 : 20),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          itemCount: rows.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  heading(chosen),
                  if (rows.isEmpty && search.isNotEmpty)
                    Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(
                        child: Text('没有匹配的直接成员', style: context.fl.compact),
                      ),
                    ),
                ],
              );
            }
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            return SizedBox(
              height: 64 * scale.clamp(1, 2),
              child: branch(rows[i - 1], small),
            );
          },
        );
      },
    );
  }
}

class _TopoBranch {
  const _TopoBranch({
    required this.id,
    required this.key,
    required this.wires,
    required this.last,
    this.remaining = 0,
    this.active = 0,
    this.chosen = false,
    this.canExpand = false,
    this.expanded = false,
    required this.color,
  });
  final int id, remaining, active;
  final String key;
  final List<bool> wires;
  final bool last, chosen, canExpand, expanded;
  final Color color;
}

class _TopoWires extends CustomPainter {
  _TopoWires(this.wires, this.last, this.color, this.small, this.wire);
  final Color wire;
  final List<bool> wires;
  final bool last, small;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = wire
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final step = small ? 14.0 : 22.0;
    final x = size.width - step * .68;
    for (int i = 0; i < wires.length; i++) {
      final left = x - (wires.length - i) * step;
      if (left >= 0 && wires[i]) {
        canvas.drawLine(Offset(left, 0), Offset(left, size.height), stroke);
      }
    }
    if (!last) canvas.drawLine(Offset(x, 0), Offset(x, size.height), stroke);
    final y = size.height / 2;
    final path = Path()
      ..moveTo(x, 0)
      ..lineTo(x, y - 7)
      ..quadraticBezierTo(x, y, x + 7, y)
      ..lineTo(size.width, y);
    canvas.drawPath(
      path,
      stroke
        ..color = color
        ..strokeWidth = color == wire ? 1.6 : 2.3,
    );
  }

  @override
  bool shouldRepaint(_TopoWires old) =>
      old.wire != wire ||
      old.color != color ||
      old.last != last ||
      old.small != small ||
      old.wires != wires;
}
