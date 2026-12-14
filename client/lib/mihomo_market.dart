part of 'main.dart';

extension _RuleMarket on _MihomoState {
  Future<void> openRuleMarket() async {
    if (widget.gateway.remote) return;
    final result = await Navigator.of(context).push<Json>(
      MaterialPageRoute(
        builder: (_) => _MarketPage(
          gateway: widget.gateway,
          current: localSets,
          reserved: {
            for (final item in providers)
              if (item['kind'] == 'rule') item['name'],
          },
        ),
      ),
    );
    if (!mounted || result == null) return;
    final rows = localSets.toList();
    final index = rows.indexWhere((v) => v['market'] == result['market']);
    if (index < 0) {
      rows.add(result);
    } else {
      rows[index] = result;
    }
    mutate(() => draft.edit('rule-providers', rows));
  }
}

class _MarketPage extends StatefulWidget {
  const _MarketPage({
    required this.gateway,
    required this.current,
    required this.reserved,
  });
  final Gateway gateway;
  final List<Json> current;
  final Set<String> reserved;
  @override
  State<_MarketPage> createState() => _MarketPageState();
}

class _MarketPageState extends State<_MarketPage> {
  List<Json> catalog = [];
  String issue = '';
  bool loading = true;
  String? fetching;
  static const path = '/flowlens/rule-market';
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final data = await widget.gateway.list(path);
      if (mounted) {
        setState(() {
          catalog = data;
          issue = '';
        });
      }
    } catch (_) {
      if (mounted) setState(() => issue = '规则市场加载失败，请刷新后重试。');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Json? prior(Json item) {
    for (final row in widget.current) {
      if (row['market'] == item['id']) return row;
    }
    return null;
  }

  Future<void> preview(Json item) async {
    if (fetching != null) return;
    setState(() {
      fetching = item['id'];
      issue = '';
    });
    try {
      final Json incoming = await widget.gateway.post(path, {'id': item['id']});
      if (!mounted) return;
      final old = prior(item);
      final next = _strings(incoming['payload']);
      if (next.isEmpty ||
          incoming['market'] != item['id'] ||
          incoming['type'] != 'inline' ||
          incoming['behavior'] != item['behavior']) {
        throw const FormatException();
      }
      final before = _strings(old?['payload']).toSet(), after = next.toSet();
      final added = after.difference(before),
          removed = before.difference(after);
      String name = old?['name'] ?? incoming['name'];
      if (old == null) {
        for (var suffix = 2; widget.reserved.contains(name); suffix++) {
          name = '${incoming['name']} $suffix';
        }
      }
      final identical = old != null && added.isEmpty && removed.isEmpty;
      setState(() => fetching = null);
      final accepted = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(14),
          title: Text(
            identical
                ? '规则内容没有变化'
                : old == null
                ? '添加规则集？'
                : '更新规则集？',
          ),
          content: SizedBox(
            width: 465,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$name · ${next.length} 条',
                  style: TextStyle(color: context.fl.primary),
                ),
                if (old != null)
                  Text(
                    '增加 ${added.length} 条 · 移除 ${removed.length} 条',
                    style: context.fl.compact,
                  ),
                space,
                for (final line in (added.isEmpty ? after : added).take(5))
                  Text(
                    line,
                    style: mono,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (next.length > 5) Text('…', style: context.fl.compact),
                space,
                if (!identical)
                  Text(
                    '这份本地副本不会自动更新。可在新增规则时选择「订阅规则集」并指定出口，应用草稿后生效。',
                    style: context.fl.compact,
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(identical ? '关闭' : '取消'),
            ),
            if (!identical)
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('加入草稿'),
              ),
          ],
        ),
      );
      if (mounted && accepted == true) {
        Navigator.pop(context, <String, dynamic>{...incoming, 'name': name});
      }
    } catch (_) {
      if (mounted) setState(() => issue = '获取或校验失败，已保留原有规则。请检查网络或稍后重试。');
    } finally {
      if (mounted) setState(() => fetching = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('规则市场')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 830),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              heading('Loyalsoldier / clash-rules'),
              Text(
                '仅在获取预览时通过 HTTPS 下载选中的公开规则。请按用途核对内容并自行指定目标策略。',
                style: context.fl.compact,
              ),
              space,
              if (loading || fetching != null) const LinearProgressIndicator(),
              if (issue.isNotEmpty)
                Text(issue, style: TextStyle(color: context.fl.danger)),
              if (catalog.isEmpty && !loading)
                TextButton(onPressed: load, child: const Text('重新加载')),
              for (final item in catalog)
                box([
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item['name'],
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (prior(item) != null)
                        Text(
                          '已添加',
                          style: TextStyle(color: context.fl.primary),
                        ),
                    ],
                  ),
                  space,
                  Text(item['description'], style: context.fl.compact),
                  SelectableText(item['url'], style: context.fl.compact),
                  Align(
                    alignment: Alignment.centerRight,
                    child: OutlinedButton.icon(
                      onPressed: fetching == null ? () => preview(item) : null,
                      icon: const Icon(Icons.cloud_download_outlined, size: 17),
                      label: Text(
                        fetching == item['id']
                            ? '正在校验'
                            : prior(item) != null
                            ? '检查变化'
                            : '获取预览',
                      ),
                    ),
                  ),
                ]),
            ],
          ),
        ),
      ),
    ),
  );
}
