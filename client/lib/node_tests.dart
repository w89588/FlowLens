part of 'main.dart';

class _BatchTest {
  int generation = 0, done = 0, total = 0;
  bool sorted = false, hideFailed = false, running = false;
  String search = '';
  void cancel() {
    generation++;
    running = false;
  }
}

extension _NodeTests on _Desk {
  List<String> listedNodes(Json group) {
    final items = (group['all'] as List)
        .cast<String>()
        .where(
          (name) =>
              (!batch.hideFailed || speeds[name] != -1) &&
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
          delay = await gateway.post('/procs/speed', {'name': name});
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
    final names = <String>{
      for (final g in groups)
        for (final n in (g.value['all'] as List).cast<String>())
          if (!const {
                'DIRECT',
                'PASS',
                'REJECT',
                'COMPATIBLE',
                'REJECT-DROP',
              }.contains(n) &&
              nodes[n]?['all'] == null &&
              n.toLowerCase().contains(batch.search.toLowerCase()))
            n,
    };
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
          style: compact,
        ),
    ]);
  }
}
