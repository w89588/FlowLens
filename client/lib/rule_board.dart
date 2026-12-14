part of 'main.dart';

extension _OpenRuleBoard on _MihomoState {
  Future<void> openRuleBoard() async {
    if (busy || conflict || widget.gateway.remote || draft.base == null) return;
    final revision =
        draft.base!['libraryRevision'] as String? ?? loadedRevision;
    final original = rules.toList();
    final next = await Navigator.push<List<String>>(
      context,
      MaterialPageRoute(
        builder: (_) => RuleBoardPage(
          gateway: widget.gateway,
          revision: revision,
          initial: original,
          applied: _strings(draft.base!['rules']),
          targets: targets,
          sets: [
            for (final p in providers)
              if (p['kind'] == 'rule') p['name'],
          ],
        ),
      ),
    );
    if (!mounted || next == null) return;
    if (conflict ||
        revision != (draft.base?['libraryRevision'] ?? loadedRevision) ||
        jsonEncode(rules) != jsonEncode(original)) {
      widget.notify('配置已在其他窗口变更，请重新打开编排。');
      return;
    }
    mutate(() => draft.edit('rules', next));
    widget.notify('已更新规则草稿，请预检并应用。');
  }
}

// The row identity survives a drag. Editing a condition must never transfer
// historical hit counts to a different rule.
class _RuleLine {
  _RuleLine(this.text, this.original);
  final String text;
  final int? original;
}

// Cheap local feedback while dragging. The full kernel preflight remains
// authoritative for nested expressions, reference validity and rule sets.
Map<int, String> ruleConflicts(List<String> rules) {
  final issues = <int, String>{};
  final seen = <String, (int, String)>{};
  final suffix = <String, int>{};
  int? fallback;
  for (var i = 0; i < rules.length; i++) {
    final parts = rules[i].split(',').map((x) => x.trim()).toList();
    if (fallback != null) {
      issues[i] = '前面第 ${fallback + 1} 条已兜底';
      continue;
    }
    if (parts.length < 2) continue;
    final kind = parts.first.toUpperCase();
    if (kind == 'MATCH') {
      if (parts[1] != 'PASS' && parts[1] != 'PASS-RULE') fallback = i;
      continue;
    }
    if (parts.length < 3 || {'AND', 'OR', 'NOT', 'SUB-RULE'}.contains(kind)) {
      continue;
    }
    final target = parts[2];
    if (target == 'PASS' || target == 'PASS-RULE') continue;
    final domain = kind == 'DOMAIN' || kind == 'DOMAIN-SUFFIX';
    final value = domain ? parts[1].toLowerCase() : parts[1];
    final identity = jsonEncode([kind, value, ...parts.skip(3)]);
    final first = seen[identity];
    if (first != null) {
      issues[i] = first.$2 == target
          ? '与第 ${first.$1 + 1} 条重复'
          : '与第 ${first.$1 + 1} 条条件相同，出口不同';
    } else {
      seen[identity] = (i, target);
      if (domain && value.length <= 255 && parts.length == 3) {
        var label = value;
        while (label.isNotEmpty) {
          if (suffix.containsKey(label)) {
            issues[i] = '已被第 ${suffix[label]! + 1} 条域名后缀覆盖';
            break;
          }
          final dot = label.indexOf('.');
          if (dot < 0) break;
          label = label.substring(dot + 1);
        }
        if (kind == 'DOMAIN-SUFFIX') suffix.putIfAbsent(value, () => i);
      }
    }
  }
  return issues;
}

class RuleBoardPage extends StatefulWidget {
  const RuleBoardPage({
    super.key,
    required this.gateway,
    required this.initial,
    required this.applied,
    required this.revision,
    required this.targets,
    required this.sets,
  });
  final Gateway gateway;
  final List<String> initial, applied, targets, sets;
  final String? revision;
  @override
  State<RuleBoardPage> createState() => _RuleBoardState();
}

class _RuleBoardState extends State<RuleBoardPage> {
  final rows = <_RuleLine>[];
  Map<int, String> issues = {};
  Map<String, dynamic>? hits;
  String term = '', summary = '正在读取内核命中统计';
  bool problems = false, loading = false;
  List<String> get values => [for (final r in rows) r.text];
  @override
  void initState() {
    super.initState();
    final indices = <String, List<int>>{};
    for (var i = widget.applied.length - 1; i >= 0; i--) {
      (indices[widget.applied[i]] ??= []).add(i);
    }
    for (final text in widget.initial) {
      final ids = indices[text];
      rows.add(
        _RuleLine(text, ids == null || ids.isEmpty ? null : ids.removeLast()),
      );
    }
    issues = ruleConflicts(values);
    load();
  }

  Future<void> load() async {
    if (loading) return;
    loading = true;
    try {
      final Json info = await widget.gateway.read('/flowlens/rule-hits');
      if (!mounted) return;
      if (widget.revision != null && info['revision'] != widget.revision) {
        hits = null;
        summary = '生效配置已变化，请返回并重新加载。';
      } else {
        hits = info['hits'] as Json?;
        final time = DateTime.fromMillisecondsSinceEpoch(info['since'] as int);
        summary = '自 ${time.toString().substring(5, 16)} 应用后的匹配次数，重新应用后重计。';
      }
    } catch (_) {
      hits = null;
      summary = '无法读取命中统计，可重试。';
    }
    if (mounted) setState(() => loading = false);
  }

  void change(VoidCallback f) => setState(() {
    f();
    issues = ruleConflicts(values);
  });
  Future<void> edit(int? index) async {
    final old = index == null ? null : rows[index].text;
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _RuleEditor(
        original: old,
        targets: widget.targets,
        sets: widget.sets,
      ),
    );
    if (text == null || !mounted || old == text) return;
    change(() {
      if (index != null) {
        rows[index] = _RuleLine(text, null);
        return;
      }
      final last = rows.indexWhere((v) => v.text.startsWith('MATCH,'));
      rows.insert(last < 0 ? rows.length : last, _RuleLine(text, null));
    });
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final indices = [
      for (var i = 0; i < rows.length; i++)
        if ((!problems || issues.containsKey(i)) &&
            rows[i].text.toLowerCase().contains(term))
          i,
    ];
    final draggable = term.isEmpty && !problems;
    final dirty = jsonEncode(values) != jsonEncode(widget.initial);
    return PopScope<List<String>>(
      canPop: !dirty,
      onPopInvokedWithResult: (popped, _) async {
        if (popped ||
            !dirty ||
            !mounted ||
            ModalRoute.isCurrentOf(context) != true) {
          return;
        }
        final write = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('保留规则编排？'),
            content: const Text('写入草稿后，可回到配置页预检和应用。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('继续编辑'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('放弃更改'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('写入草稿'),
              ),
            ],
          ),
        );
        if (context.mounted && write != null) {
          Navigator.pop(context, write ? values : null);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('规则编排'),
          actions: [
            IconButton(
              onPressed: load,
              tooltip: '刷新命中',
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              onPressed: () => edit(null),
              tooltip: '添加规则',
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1080),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: narrow ? 12 : 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    space,
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            onChanged: (s) =>
                                setState(() => term = s.trim().toLowerCase()),
                            decoration: const InputDecoration(
                              prefixIcon: Icon(Icons.search),
                              hintText: '规则或出口',
                            ),
                          ),
                        ),
                        gap,
                        FilterChip(
                          label: Text('冲突 ${issues.length}'),
                          selected: problems,
                          onSelected: (v) => setState(() => problems = v),
                        ),
                      ],
                    ),
                    space,
                    Text(
                      summary,
                      style: context.fl.compact,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    space,
                    Expanded(
                      child: indices.isEmpty
                          ? const Center(child: Text('没有匹配的规则'))
                          : ReorderableListView.builder(
                              buildDefaultDragHandles: false,
                              itemCount: indices.length,
                              onReorderItem: (a, b) {
                                if (draggable) {
                                  change(
                                    () => rows.insert(b, rows.removeAt(a)),
                                  );
                                }
                              },
                              itemBuilder: (_, n) {
                                final i = indices[n], r = rows[i];
                                final count = hits == null || r.original == null
                                    ? '—'
                                    : '${hits!['${r.original}'] ?? 0}';
                                final issue = issues[i];
                                return Container(
                                  key: ObjectKey(r),
                                  margin: const EdgeInsets.only(bottom: 6),
                                  decoration: BoxDecoration(
                                    color: context.fl.surface,
                                    border: Border.all(
                                      color: issue == null
                                          ? context.fl.border
                                          : context.fl.danger,
                                    ),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Row(
                                    children: [
                                      if (draggable)
                                        ReorderableDragStartListener(
                                          index: n,
                                          child: MouseRegion(
                                            cursor: SystemMouseCursors.grab,
                                            child: Padding(
                                              padding: EdgeInsets.symmetric(
                                                horizontal: 9,
                                                vertical: 19,
                                              ),
                                              child: Icon(
                                                Icons.drag_indicator,
                                                color: context.fl.muted,
                                                size: 20,
                                              ),
                                            ),
                                          ),
                                        )
                                      else
                                        gap,
                                      Text(
                                        '${i + 1}',
                                        style: context.fl.compact,
                                      ),
                                      gap,
                                      Expanded(
                                        child: InkWell(
                                          onTap: () => edit(i),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 13,
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  r.text,
                                                  style: mono,
                                                  maxLines: 3,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                                if (issue != null)
                                                  Text(
                                                    issue,
                                                    style: TextStyle(
                                                      color: context.fl.danger,
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                      gap,
                                      Text(
                                        '$count 次',
                                        style: TextStyle(
                                          color: context.fl.primary,
                                          fontSize: 12,
                                        ),
                                      ),
                                      PopupMenuButton<String>(
                                        tooltip: '规则操作',
                                        onSelected: (op) {
                                          if (op == 'edit') {
                                            edit(i);
                                            return;
                                          }
                                          change(() {
                                            final row = rows.removeAt(i);
                                            if (op == 'first') {
                                              rows.insert(0, row);
                                            }
                                            if (op == 'last') rows.add(row);
                                          });
                                        },
                                        itemBuilder: (_) => const [
                                          PopupMenuItem(
                                            value: 'edit',
                                            child: Text('编辑'),
                                          ),
                                          PopupMenuItem(
                                            value: 'first',
                                            child: Text('移到最前'),
                                          ),
                                          PopupMenuItem(
                                            value: 'last',
                                            child: Text('移到最后'),
                                          ),
                                          PopupMenuItem(
                                            value: 'delete',
                                            child: Text('从草稿移除'),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                    ),
                    divider,
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${indices.length} / ${rows.length} 条 · ${draggable ? "拖动手柄调整顺序" : "取消筛选后拖动"}',
                              style: context.fl.compact,
                            ),
                          ),
                          gap,
                          FilledButton(
                            onPressed: dirty
                                ? () => Navigator.pop(context, values)
                                : null,
                            child: const Text('写入草稿'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
