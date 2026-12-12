part of 'main.dart';

class _FilterTag extends StatelessWidget {
  const _FilterTag(this.label, this.tint);
  final String label;
  final Color tint;
  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(maxWidth: 260),
    margin: const EdgeInsets.only(right: 7),
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    decoration: BoxDecoration(
      color: tint.withValues(alpha: .09),
      borderRadius: BorderRadius.circular(7),
    ),
    child: Text(
      label,
      style: context.fl.compact.copyWith(color: tint),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
  );
}

class _CapturePolicyEditor extends StatefulWidget {
  const _CapturePolicyEditor({
    this.archive = false,
    required this.policy,
    required this.chooseProcesses,
    required this.preview,
    required this.total,
  });
  final CaptureFilter policy;
  final bool archive;
  final Future<List<String>?> Function(List<String>) chooseProcesses;
  final int Function(CaptureFilter) preview;
  final int total;

  @override
  State<_CapturePolicyEditor> createState() => _CapturePolicyEditorState();
}

class _CapturePolicyEditorState extends State<_CapturePolicyEditor> {
  static const hints = {
    'apps': ('chrome.exe, com.example.app', 'helper.exe'),
    'hosts': ('*.example.com, localhost', 'static.example.com'),
    'methods': ('GET, POST', 'OPTIONS'),
    'statuses': ('2xx, 400-499', '404'),
    'paths': ('/api/, /login', '/health, /assets/'),
  };
  late final Map<String, TextEditingController> inputs = {
    for (final entry in widget.policy.toJson().entries)
      entry.key: TextEditingController(text: entry.value.join(', ')),
  };

  @override
  void dispose() {
    for (final c in inputs.values) {
      c.dispose();
    }
    super.dispose();
  }

  Widget input(String name, bool deny, bool stacked) {
    final key = deny ? CaptureFilter.exclude(name) : name;
    final example = hints[name]!;
    final label = deny ? '排除' : '包含';
    return TextField(
      key: ValueKey('capture-filter-$key'),
      controller: inputs[key],
      style: const TextStyle(fontSize: 13),
      minLines: 1,
      maxLines: 3,
      autocorrect: false,
      enableSuggestions: false,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        suffixIcon: name == 'apps'
            ? IconButton(
                tooltip: deny ? '选择排除进程' : '选择包含进程',
                icon: const Icon(Icons.apps, size: 17),
                onPressed: () async {
                  final existing = inputs[key]!.text
                      .split(RegExp(r'[,，；;\n\r]+'))
                      .map((v) => v.trim())
                      .where((v) => v.isNotEmpty)
                      .toList();
                  final list = await widget.chooseProcesses(existing);
                  if (mounted && list != null) {
                    setState(() => inputs[key]!.text = list.join(', '));
                  }
                },
              )
            : null,
        hintStyle: TextStyle(color: context.fl.muted, fontSize: 12),
        hintText: deny ? example.$2 : example.$1,
        labelText: stacked ? '$label · ${CaptureFilter.labels[name]}' : null,
        floatingLabelBehavior: FloatingLabelBehavior.always,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    CaptureFilter? next;
    String? error;
    try {
      next = CaptureFilter.fromInputs(
        inputs.map((k, v) => MapEntry(k, v.text)),
      );
    } on FormatException catch (e) {
      error = e.message;
    }
    final selected = next == null ? 0 : widget.preview(next);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      backgroundColor: context.fl.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 810),
        child: LayoutBuilder(
          builder: (context, size) {
            final stacked = size.maxWidth < 635;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 9, 6, 6),
                  child: Row(
                    children: [
                      Icon(Icons.tune, size: 21, color: context.fl.primary),
                      gap,
                      Expanded(
                        child: Text(
                          widget.archive ? '保存条件' : '过滤策略',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '取消',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close, size: 20),
                      ),
                    ],
                  ),
                ),
                divider,
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '同一栏匹配任一值，各行需同时满足。排除优先，缺少所需字段的记录${widget.archive ? '不写入本地历史' : '会隐藏'}。',
                          style: TextStyle(height: 1.5, fontSize: 13),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          '多个值用逗号或换行分隔。*.example.com 包括主域和各级子域。路径不含查询参数。${widget.archive ? '只影响后续存档，不更改采集范围和显示策略。' : '只影响显示，不更改采集范围和保存策略。'}',
                          style: context.fl.compact,
                        ),
                        space,
                        if (!stacked) ...[
                          Row(
                            children: [
                              SizedBox(width: 109),
                              Expanded(
                                child: Text(
                                  '包含',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: context.fl.primary,
                                  ),
                                ),
                              ),
                              gap,
                              Expanded(
                                child: Text(
                                  '排除',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: context.fl.danger,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          space,
                        ],
                        for (final entry in CaptureFilter.labels.entries)
                          if (stacked) ...[
                            input(entry.key, false, true),
                            space,
                            input(entry.key, true, true),
                            space,
                          ] else ...[
                            Row(
                              children: [
                                SizedBox(
                                  width: 109,
                                  child: Text(
                                    entry.value,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                                Expanded(child: input(entry.key, false, false)),
                                gap,
                                Expanded(child: input(entry.key, true, false)),
                              ],
                            ),
                            space,
                          ],
                      ],
                    ),
                  ),
                ),
                divider,
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (error != null)
                        Text(
                          error,
                          style: TextStyle(
                            color: context.fl.danger,
                            fontSize: 12,
                          ),
                        ),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              widget.total < 0
                                  ? '已填 ${next?.count ?? 0} 项'
                                  : '${widget.archive ? '样本' : ''}匹配 $selected / ${widget.total}',
                              style: context.fl.compact,
                            ),
                          ),
                          TextButton(
                            onPressed: () => setState(() {
                              for (final input in inputs.values) {
                                input.clear();
                              }
                            }),
                            child: const Text('清空'),
                          ),
                          FilledButton(
                            onPressed:
                                next == null || (widget.archive && !next.active)
                                ? null
                                : () => Navigator.pop(context, next),
                            child: Text(widget.archive ? '使用条件' : '应用过滤'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
