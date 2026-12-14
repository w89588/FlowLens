part of 'main.dart';

// A provider may accidentally use the entire share link as a node label.
// Keep the raw identity for selection and matching, never for presentation.
final _sensitiveNode = RegExp(
  r'://|%3a%2f%2f|[^:\s]+:[^\s]+@|(?:password|passwd|token|uuid|secret|authorization|api[_-]?key)\s*[:=]|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|[\x00-\x1f\u202a-\u202e\u2066-\u2069]',
  caseSensitive: false,
);
String _nodeDisplayName(String name) =>
    name.length > 256 || _sensitiveNode.hasMatch(name) ? '已隐藏敏感名称' : name;

final _regionTests = {
  for (final tag in _regions.entries)
    tag.key: RegExp(tag.value.replaceFirst('(?i)', ''), caseSensitive: false),
};

enum _NodeDimension {
  region('地区'),
  protocol('协议'),
  latency('延迟'),
  availability('可用性');

  const _NodeDimension(this.label);
  final String label;

  String bucket(String name, String type, int? delay) {
    switch (this) {
      case region:
        for (final tag in _regionTests.entries) {
          if (tag.value.hasMatch(name)) return tag.key;
        }
        return '其他地区';
      case protocol:
        if (type.isEmpty) return '未知协议';
        return _nodeTypes[type.toLowerCase()] ?? type;
      case latency:
        return switch (delay) {
          null => '未测速',
          < 0 => '超时',
          <= 100 => '≤ 100 ms',
          <= 250 => '101–250 ms',
          _ => '> 250 ms',
        };
      case availability:
        return delay == null
            ? '未测速'
            : delay >= 0
            ? '可用'
            : '超时';
    }
  }
}

class _BatchTest {
  int generation = 0, done = 0, total = 0;
  bool sorted = false, hideFailed = false, running = false;
  String search = '';
  _NodeDimension? dimension;
  String? category;
  void cancel() {
    generation++;
    running = false;
  }
}

extension _NodeTests on _Desk {
  bool _isTestNode(String name) =>
      !const {
        'DIRECT',
        'PASS',
        'REJECT',
        'COMPATIBLE',
        'REJECT-DROP',
        'GLOBAL',
      }.contains(name) &&
      nodes[name]?['all'] == null;

  bool _matchesCategory(String name) {
    final facet = batch.dimension;
    return facet == null ||
        batch.category == null ||
        (_isTestNode(name) &&
            facet.bucket(name, nodes[name]?['type'] ?? '', speeds[name]) ==
                batch.category);
  }

  List<String> listedNodes(Json group) {
    final items = (group['all'] as List)
        .cast<String>()
        .where(
          (name) =>
              (!batch.hideFailed || speeds[name] != -1) &&
              _matchesCategory(name) &&
              name.toLowerCase().contains(batch.search.toLowerCase()),
        )
        .toList();
    int rank(String n) => speeds[n] == -1 ? 65537 : speeds[n] ?? 65536;
    if (batch.sorted) items.sort((a, b) => rank(a).compareTo(rank(b)));
    return items;
  }

  Future<void> testAllNodes(List<String> names) async {
    if (batch.running || names.isEmpty || remote) return;
    final key = ++batch.generation;
    final gateway = local!;
    update(() {
      batch.running = true;
      batch.total = names.length;
      batch.done = 0;
      speeds.removeWhere((k, _) => names.contains(k));
    });
    var cursor = 0;
    Future<void> worker() async {
      while (mounted && key == batch.generation && cursor < names.length) {
        final name = names[cursor++];
        int delay;
        try {
          delay = await gateway.post('/flowlens/speed', {'name': name});
        } catch (_) {
          delay = -1;
        }
        if (!mounted || key != batch.generation || local != gateway) return;
        update(() {
          speeds[name] = delay;
          batch.done++;
        });
      }
    }

    await Future.wait(List.generate(5, (_) => worker()));
    if (mounted && key == batch.generation) {
      update(() {
        batch.running = false;
        batch.sorted = true;
      });
    }
  }

  Widget batchControls(List<MapEntry<String, dynamic>> groups) {
    final available = <String>{
      for (final g in groups)
        for (final n in (g.value['all'] as List).cast<String>())
          if (_isTestNode(n) &&
              n.toLowerCase().contains(batch.search.toLowerCase()))
            n,
    };
    final names = available.where(_matchesCategory).toSet();
    final categories = <String, int>{};
    if (batch.dimension != null) {
      for (final name in available) {
        final key = batch.dimension!.bucket(
          name,
          nodes[name]?['type'] ?? '',
          speeds[name],
        );
        categories[key] = (categories[key] ?? 0) + 1;
      }
    }
    return box([
      TextFormField(
        initialValue: batch.search,
        decoration: const InputDecoration(
          hintText: '搜索节点或地区',
          prefixIcon: Icon(Icons.search),
        ),
        onChanged: (s) => update(() => batch.search = s.trim()),
      ),
      space,
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final facet in _NodeDimension.values)
            ChoiceChip(
              label: Text(facet.label),
              selected: batch.dimension == facet,
              onSelected: (yes) => update(() {
                batch.dimension = yes ? facet : null;
                batch.category = null;
              }),
            ),
        ],
      ),
      if (batch.dimension != null) ...[
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            ChoiceChip(
              label: Text('全部 ${available.length}'),
              selected: batch.category == null,
              onSelected: (_) => update(() => batch.category = null),
            ),
            for (final entry in categories.entries)
              ChoiceChip(
                label: Text('${entry.key} · ${entry.value}'),
                selected: batch.category == entry.key,
                onSelected: (yes) =>
                    update(() => batch.category = yes ? entry.key : null),
              ),
          ],
        ),
        Text(switch (batch.dimension!) {
          _NodeDimension.region => '地区由节点名称推断。',
          _NodeDimension.protocol => '显示内核识别到的协议。',
          _ => '按本次运行中的最近一次测速结果划分。',
        }, style: context.fl.compact),
      ],
      space,
      Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.icon(
            icon: Icon(batch.running ? Icons.stop : Icons.speed, size: 18),
            onPressed: batch.running
                ? () => update(batch.cancel)
                : names.isEmpty
                ? null
                : () => testAllNodes(names.toList()),
            label: Text(
              batch.running
                  ? '停止测速 ${batch.done}/${batch.total}'
                  : '批量测速 · ${names.length}',
            ),
          ),
          FilterChip(
            label: const Text('按延迟排序'),
            selected: batch.sorted,
            onSelected: (v) => update(() => batch.sorted = v),
          ),
          FilterChip(
            label: const Text('隐藏超时'),
            selected: batch.hideFailed,
            onSelected: (v) => update(() => batch.hideFailed = v),
          ),
        ],
      ),
      if (batch.running)
        LinearProgressIndicator(value: batch.done / batch.total),
      if (speeds.isNotEmpty)
        Text(
          '可用 ${names.where((n) => (speeds[n] ?? -1) >= 0).length} · 超时 ${names.where((n) => speeds[n] == -1).length} · 测速仅测延迟，不改变当前节点',
          style: context.fl.compact,
        ),
    ]);
  }
}
