part of 'main.dart';

Future<String?> _chooseCaptureGroup(
  BuildContext context,
  String? current,
  Iterable<String> options,
) async {
  final groups = options.toSet().toList()..sort();
  String name = current ?? '常用';
  String? picked;
  return showDialog<String>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, change) => AlertDialog(
        title: Text(current == null ? '收藏到分组' : '管理收藏'),
        scrollable: true,
        content: SizedBox(
          width: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('收藏只引用已加密存档的会话。清理存档时，收藏也会移除。', style: context.fl.compact),
              space,
              TextFormField(
                key: ValueKey(picked),
                initialValue: name,
                maxLength: 48,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(labelText: '分组名'),
                onChanged: (s) => change(() => name = s),
              ),
              if (groups.isNotEmpty)
                Wrap(
                  spacing: 6,
                  children: [
                    for (final g in groups)
                      ActionChip(
                        label: Text(g),
                        onPressed: () => change(() {
                          picked = picked == g ? null : g;
                          name = g;
                        }),
                      ),
                  ],
                ),
            ],
          ),
        ),
        actions: [
          if (current != null)
            TextButton(
              onPressed: () => Navigator.pop(c, ''),
              child: Text('取消收藏', style: TextStyle(color: context.fl.danger)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: name.trim().isEmpty
                ? null
                : () => Navigator.pop(c, name.trim()),
            child: const Text('保存收藏'),
          ),
        ],
      ),
    ),
  );
}

String _retention(Json rule) {
  final n = rule['maxMiB'] ?? 0, d = rule['days'] ?? 0;
  final limits = [if (n > 0) '$n MiB', if (d > 0) '$d 天'];
  return limits.isEmpty ? '手动清理' : limits.join(' / ');
}

String _archiveMode(Json rule) =>
    rule['mode'] == 'matched' ? '仅匹配保存条件' : '全部 HTTP';

class _ArchiveEditor extends StatefulWidget {
  const _ArchiveEditor({
    required this.initial,
    required this.display,
    required this.sample,
    required this.chooseProcesses,
  });
  final Json initial;
  final CaptureFilter display;
  final List<Json> sample;
  final Future<List<String>?> Function(List<String>) chooseProcesses;
  @override
  State<_ArchiveEditor> createState() => _ArchiveEditorState();
}

class _ArchiveEditorState extends State<_ArchiveEditor> {
  late bool selective = widget.initial['mode'] == 'matched';
  late CaptureFilter draft = CaptureFilter.fromJson(
    widget.initial['filter'] ?? {},
  );
  late String capacity = '${widget.initial['maxMiB'] ?? 0}',
      days = '${widget.initial['days'] ?? 0}';

  Future<void> edit() async {
    final value = await showDialog<CaptureFilter>(
      context: context,
      builder: (_) => _CapturePolicyEditor(
        archive: true,
        policy: draft,
        chooseProcesses: widget.chooseProcesses,
        preview: (p) => widget.sample.where(p.matches).length,
        total: widget.sample.isEmpty ? -1 : widget.sample.length,
      ),
    );
    if (mounted && value != null) setState(() => draft = value);
  }

  @override
  Widget build(BuildContext context) {
    final n = int.tryParse(capacity) ?? -1, d = int.tryParse(days) ?? -1;
    final valid = n >= 0 && n <= 1048576 && d >= 0 && d <= 3650;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(12),
      title: const Text('保存策略'),
      content: SizedBox(
        width: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '采集范围决定哪些请求进入工作台。显示过滤只改变列表。这里单独决定哪些 HTTP 会话写入磁盘。',
              style: context.fl.compact,
            ),
            space,
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('全部 HTTP'),
                  selected: !selective,
                  onSelected: (_) => setState(() => selective = false),
                ),
                ChoiceChip(
                  label: const Text('仅匹配条件'),
                  selected: selective,
                  onSelected: (_) => setState(() => selective = true),
                ),
              ],
            ),
            if (selective) ...[
              space,
              Text(
                '复制时只使用已保存的显示过滤，临时搜索和列表里的进程选择不会复制。',
                style: context.fl.compact,
              ),
              Wrap(
                spacing: 8,
                children: [
                  TextButton.icon(
                    onPressed: edit,
                    icon: const Icon(Icons.tune, size: 17),
                    label: const Text('编辑保存条件'),
                  ),
                  TextButton(
                    onPressed: !widget.display.active
                        ? null
                        : () => setState(
                            () => draft = CaptureFilter.fromJson(
                              widget.display.toJson(),
                            ),
                          ),
                    child: const Text('复制显示条件'),
                  ),
                ],
              ),
              if (draft.active) ...[
                for (final entry in CaptureFilter.labels.entries)
                  for (final deny in [false, true])
                    if (draft
                        .values(
                          deny ? CaptureFilter.exclude(entry.key) : entry.key,
                        )
                        .isNotEmpty)
                      Text(
                        '${deny ? '排除' : '包含'}${entry.value}   ${draft.values(deny ? CaptureFilter.exclude(entry.key) : entry.key).join('、')}',
                        style: context.fl.compact.copyWith(
                          color: deny ? context.fl.danger : context.fl.primary,
                        ),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                space,
                Text(
                  '排除优先。保存后条件独立生效，切换显示过滤或项目不会改变它。',
                  style: context.fl.compact,
                ),
              ] else
                Text(
                  '请添加条件或复制已设置的显示过滤。',
                  style: TextStyle(color: context.fl.secondary),
                ),
            ],
            space,
            divider,
            space,
            const Text('自动清理', style: TextStyle(fontWeight: FontWeight.w600)),
            space,
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    initialValue: capacity,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '容量上限',
                      suffixText: 'MiB',
                    ),
                    onChanged: (s) => setState(() => capacity = s.trim()),
                  ),
                ),
                gap,
                Expanded(
                  child: TextFormField(
                    initialValue: days,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '保留天数',
                      suffixText: '天',
                    ),
                    onChanged: (s) => setState(() => days = s.trim()),
                  ),
                ),
              ],
            ),
            space,
            Text(
              valid
                  ? '0 表示不限制。任一上限生效时，将优先清理较早的记录，包含收藏。关闭存档后清理规则仍生效。'
                  : '容量需为 0 至 1048576 MiB，天数需为 0 至 3650 的整数。',
              style: context.fl.compact.copyWith(
                color: valid ? context.fl.muted : context.fl.danger,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: !valid || selective && !draft.active
              ? null
              : () => Navigator.pop(context, <String, dynamic>{
                  'mode': selective ? 'matched' : 'all',
                  'filter': draft.toJson(),
                  'maxMiB': n,
                  'days': d,
                }),
          child: const Text('保存策略'),
        ),
      ],
    );
  }
}

class _ArchivePage extends StatefulWidget {
  const _ArchivePage({
    required this.gateway,
    required this.policy,
    required this.favorites,
    required this.chooseProcesses,
    required this.sample,
  });
  final Gateway gateway;
  final CaptureFilter policy;
  final bool favorites;
  final Future<List<String>?> Function(List<String>) chooseProcesses;
  final List<Json> sample;
  @override
  State<_ArchivePage> createState() => _ArchivePageState();
}

class _ArchivePageState extends State<_ArchivePage> {
  bool busy = false, enabled = false;
  late final Timer monitor;
  bool checking = false;
  int revision = 0;
  final detailRevision = ValueNotifier<int>(0);
  String issue = '';
  Json rules = {}, storage = {};
  String group = '', query = '';
  final search = TextEditingController();
  List<String> groups = [];
  DateTimeRange? period;
  List<Json> rows = [];
  int page = 1, total = 0, size = 30, rangeTotal = 0;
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
    '/flowlens/workspace',
    method: req == null ? 'GET' : 'POST',
    body: req,
  );
  @override
  void initState() {
    super.initState();
    reload();
    monitor = Timer.periodic(const Duration(seconds: 4), (_) => checkStorage());
  }

  @override
  void dispose() {
    monitor.cancel();
    detailRevision.dispose();
    search.dispose();
    super.dispose();
  }

  Future<void> checkStorage() async {
    if (!mounted || busy || checking) {
      return;
    }
    final generation = revision;
    checking = true;
    try {
      final latest = CaptureFilter.fromJson(
        await widget.gateway.read('/flowlens/filters'),
      );
      if (!mounted || generation != revision) return;
      if (latest.signature != policy.signature) {
        setState(() => rows = []);
        await reload();
        return;
      }
      if (ModalRoute.of(context)?.isCurrent != true) return;
      // Poll the counters only. A full list refresh would shift rows under
      // the user's pointer and decrypt up to 30 records unnecessarily.
      final prefs = await call();
      if (!mounted || revision != generation) return;
      final next = prefs['storage'];
      if (next is Json) setState(() => storage = next);
    } catch (_) {
      if (mounted && generation == revision) {
        detailRevision.value++;
        setState(() {
          rows = [];
          rangeTotal = 0;
          more = false;
          issue = '存档或显示策略不可用，请刷新重试';
        });
      }
    } finally {
      checking = false;
    }
  }

  String anchor = '', progress = '';
  final cursors = <String>[''];
  bool stopRequested = false,
      cleaning = false,
      approximate = false,
      more = false;
  double? ratio;

  // Each request commits only one short prefix of the confirmed range.
  // Closing the page or stopping prevents another batch from being issued.
  Future<void> clean(Json action) async {
    String end = action['anchor'] ?? '';
    var removed = 0;
    while (mounted && !stopRequested) {
      final data = await call({...action, 'progressive': true, 'anchor': end});
      if (!mounted) return;
      final done = data['total'] as int;
      removed += done;
      if (data['more'] != true) break;
      end = data['anchor'];
      if (done <= 0 || end.isEmpty) throw const FormatException('清理进度异常，已停止');
      final left = data['remaining'] as int;
      setState(() {
        ratio = removed / (removed + left);
        progress = '已清理 $removed 条，剩余 $left 条';
      });
      await Future<void>.delayed(Duration.zero);
    }
    if (mounted && stopRequested) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已停止清理，已删除 $removed 条')));
    }
    stopRequested = false;
  }

  Future<Json?> loadPage(CaptureFilter filter) async {
    final pageRows = <Json>[];
    var before = cursors[page - 1];
    while (mounted && !stopRequested) {
      final data = await call({
        'action': 'list',
        ...range,
        'page': page,
        'search': query,
        'favorites': widget.favorites,
        'group': group,
        'progressive': true,
        'anchor': anchor,
        'cursor': before,
        'limit': size - pageRows.length,
      });
      if (!mounted || stopRequested) return null;
      if (data['more'] == null) {
        if (cursors.length == page) cursors.add('');
        return data;
      }
      anchor = data['anchor'];
      // Fill this visible page before advancing its cursor. A sparse display
      // filter can otherwise produce dozens of empty pages.
      pageRows.addAll(
        (data['rows'] as List).cast<Json>().where(
          (row) =>
              row['unavailable'] == true ? !filter.active : filter.matches(row),
        ),
      );
      final cursor = data['cursor'] as String;
      if (data['more'] == true && (cursor.isEmpty || cursor == before)) {
        throw const FormatException('存档检索未取得进展，请刷新重试');
      }
      before = cursor;
      if (data['more'] != true || pageRows.length >= size) {
        cursors.length = page;
        if (data['more'] == true) cursors.add(before);
        return {
          ...data,
          'rows': pageRows,
          'estimate': filter.active || data['estimate'] == true,
        };
      }
      final n = data['total'] as int;
      final scanned = n - (data['remaining'] as int? ?? n);
      setState(() {
        ratio = n == 0 ? null : scanned / n;
        progress = '已检索 $scanned / $n 条，本页匹配 ${pageRows.length} 条';
      });
      await Future<void>.delayed(Duration.zero);
    }
    return null;
  }

  Future<void> reload([Json? action, bool turning = false]) async {
    if (!mounted || busy) return;
    revision++;
    detailRevision.value++;
    setState(() {
      if (!turning) {
        page = 1;
        anchor = '';
        cursors.length = 1;
      }
      busy = true;
      issue = '';
      stopRequested = false;
      ratio = null;
      cleaning = action?['action'] == 'clean';
      progress = cleaning ? '准备清理所选日期…' : '';
    });
    try {
      if (cleaning) {
        await clean(action!);
        if (!mounted) return;
        setState(() {
          cleaning = false;
          progress = '';
          ratio = null;
        });
      } else if (action != null) {
        await call(action);
      }
      if (!mounted) return;
      // Pagination uses the current snapshot and needs no second full
      // favorites transfer. Reload names only after navigation or edits.
      if (!turning) {
        final pins = await call({'action': 'favorites', 'groupsOnly': true});
        groups =
            (pins['groups'] as Map?)?.keys.cast<String>().toList() ??
            <String>[];
        groups.sort();
        if (group.isNotEmpty && !groups.contains(group)) group = '';
        final prefs = await call();
        rules = prefs['policy'] ?? {};
        storage = prefs['storage'] ?? {};
        enabled = prefs['enabled'] == true;
        issue = prefs['warning'] ?? '';
      }
      if (!mounted) return;
      final initial = CaptureFilter.fromJson(
        await widget.gateway.read('/flowlens/filters'),
      );
      if (!mounted) return;
      if (initial.signature != policy.signature) {
        setState(() {
          rows = [];
          page = 1;
          anchor = '';
          cursors.length = 1;
        });
      }
      if (query.isNotEmpty || widget.favorites || initial.active) {
        setState(() => progress = '检索匹配记录…');
      }
      final data = await loadPage(initial);
      if (!mounted) return;
      if (data == null) {
        setState(() {
          page = 1;
          total = 0;
          rangeTotal = 0;
          rows = [];
          more = false;
          approximate = false;
          issue = '已停止检索，刷新可重试';
        });
        return;
      }
      // A display filter can change while a rare term is being searched.
      final latest = CaptureFilter.fromJson(
        await widget.gateway.read('/flowlens/filters'),
      );
      if (!mounted) return;
      if (initial.signature != latest.signature) {
        throw const FormatException('检索期间显示策略已变更，请刷新重试');
      }
      setState(() {
        policy = latest;
        rangeTotal = data['total'];
        if (page > 1 && data['rows'].isEmpty && data['more'] == false) {
          page--;
          more = false;
          approximate = false;
          total = (page - 1) * size + lastPageCount;
          rows = rows
              .where(
                (v) => v['unavailable'] == true
                    ? !policy.active
                    : policy.matches(v),
              )
              .toList();
          return;
        }
        size = data['size'];
        lastPageCount = (data['rows'] as List).length;
        more = data['more'] ?? page * size < data['total'];
        approximate = data['estimate'] == true && more;
        total = data['estimate'] == true
            ? (page - 1) * size + lastPageCount
            : data['total'];
        rows = (data['rows'] as List)
            .cast<Json>()
            .where(
              (r) =>
                  r['unavailable'] == true ? !policy.active : policy.matches(r),
            )
            .toList();
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          issue = '$e';
          rows = [];
          page = 1;
          rangeTotal = 0;
          total = 0;
          more = false;
          approximate = false;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          progress = '';
          ratio = null;
        });
      }
    }
  }

  int lastPageCount = 0;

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

  Future<void> configure() async {
    final next = await showDialog<Json>(
      context: context,
      builder: (_) => _ArchiveEditor(
        initial: rules,
        display: policy,
        sample: widget.sample,
        chooseProcesses: widget.chooseProcesses,
      ),
    );
    if (!mounted || next == null) return;
    bool lowers(String key) =>
        next[key] > 0 && ((rules[key] ?? 0) == 0 || next[key] < rules[key]);
    final clear =
        (lowers('days') || lowers('maxMiB')) && (storage['count'] ?? total) > 0;
    final broader =
        enabled && next['mode'] == 'all' && rules['mode'] == 'matched';
    if ((clear || broader) &&
        !await confirm(
          '应用新的保存策略？',
          [
            if (broader) '后续采集的全部 HTTP 会话将加密保存，可能包含登录凭据。',
            if (clear) '上限为 ${_retention(next)}。超限的旧存档及对应收藏将立即删除，无法恢复。',
          ].join('\n'),
          '确认应用',
        )) {
      return;
    }
    page = 1;
    await reload({'action': 'policy', 'policy': next});
  }

  Future<void> favorite(Json item) async {
    final name = await _chooseCaptureGroup(context, item['group'], groups);
    if (!mounted || name == null) return;
    await reload({'action': 'favorite', 'key': item['key'], 'group': name});
  }

  Future<void> status() async {
    await reload();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('存档状态'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${storage['count'] ?? 0} 条存档  ·  ${((storage['bytes'] ?? 0) / 1048576).toStringAsFixed(2)} MiB',
            ),
            space,
            Text(
              '待处理  ${storage['queued'] ?? 0} / ${storage['capacity'] ?? 0}',
            ),
            space,
            Text('本次运行', style: context.fl.compact),
            divider,
            for (final entry in const {
              'written': '已保存',
              'filtered': '未匹配条件',
              'expired': '超限或过期',
              'overflow': '队列溢出',
              'recovered': '补存成功',
              'missed': '会话已失效',
              'failed': '写入或清理失败',
            }.entries)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('${entry.value}   ${storage[entry.key] ?? 0} 次'),
              ),
            space,
            SizedBox(
              width: 360,
              child: Text(
                '队列满时不会阻塞代理。后台会尝试补存仍在内存中的近期会话，无法保证全部恢复。计数按处理次数统计。',
                style: context.fl.compact,
              ),
            ),
          ],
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

  Future<void> detail(Json item, {bool preview = false}) async {
    final key = detailRevision.value;
    bool current() =>
        mounted &&
        key == detailRevision.value &&
        rows.any((v) => v['key'] == item['key']);
    try {
      final latest = CaptureFilter.fromJson(
        await widget.gateway.read('/flowlens/filters'),
      );
      if (!current()) return;
      if (!latest.matches(item) || latest.signature != policy.signature) {
        await reload();
        return;
      }
      final data = await call({'action': 'read', 'key': item['key']});
      if (!current()) return;
      final latestAfterRead = CaptureFilter.fromJson(
        await widget.gateway.read('/flowlens/filters'),
      );
      if (!mounted || !current()) return;
      if (latest.signature != latestAfterRead.signature ||
          !latestAfterRead.matches(data)) {
        await reload();
        return;
      }
      if (preview) {
        await _openCapturePreview(
          context,
          data,
          revision: detailRevision,
          latest: () => current() ? data : null,
        );
        return;
      }
      await openCaptureJson(
        context,
        {
          ...data,
          'request': _messageJson(data['request']),
          if (data['response'] != null)
            'response': _messageJson(data['response']),
        },
        revision: detailRevision,
        visible: current,
      );
    } catch (e) {
      if (mounted) {
        detailRevision.value++;
        setState(() {
          issue = '$e';
          rows = [];
          rangeTotal = 0;
          more = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = total == 0 ? 1 : (total / size).ceil();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.favorites ? '收藏夹' : '本地历史'),
        actions: [
          if (!widget.favorites)
            TextButton(
              onPressed: busy ? null : configure,
              child: const Text('保存策略'),
            ),
          IconButton(
            onPressed: busy ? null : status,
            icon: const Icon(Icons.monitor_heart_outlined),
            tooltip: '存档状态',
          ),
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
            if (!widget.favorites)
              SwitchListTile(
                value: enabled,
                title: const Text('加密保存 HTTP 会话'),
                subtitle: Text(
                  '${_archiveMode(rules)} · ${_retention(rules)} · ${((storage['bytes'] ?? 0) / 1048576).toStringAsFixed(2)} MiB',
                  style: context.fl.compact,
                ),
                onChanged: busy
                    ? null
                    : (v) async {
                        if (v &&
                            !await confirm(
                              '开启本地存档？',
                              '保存范围为「${_archiveMode(rules)}」。仅保存开启后发起的会话，包括地址、请求头、正文预览，可能含登录凭据。存档由本机密钥加密。显示过滤不会限制存档。清理规则为${_retention(rules)}。',
                              '开启存档',
                            )) {
                          return;
                        }
                        await reload({'action': 'enable', 'enabled': v});
                      },
              ),
            if ((storage['overflow'] ?? 0) +
                    (storage['failed'] ?? 0) +
                    (storage['missed'] ?? 0) >
                0)
              TextButton.icon(
                onPressed: busy ? null : status,
                icon: Icon(
                  Icons.warning_amber_outlined,
                  color: context.fl.danger,
                  size: 16,
                ),
                label: Text(
                  '溢出 ${storage['overflow'] ?? 0} · 失效 ${storage['missed'] ?? 0} · 失败 ${storage['failed'] ?? 0} · 查看状态',
                  style: context.fl.compact.copyWith(color: context.fl.danger),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: TextField(
                enabled: !busy,
                controller: search,
                onChanged: (_) => setState(() {}),
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: '按方法、网址或进程搜索',
                  prefixIcon: IconButton(
                    tooltip: '搜索存档',
                    icon: const Icon(Icons.search, size: 19),
                    onPressed: busy
                        ? null
                        : () {
                            query = search.text.trim();
                            page = 1;
                            reload();
                          },
                  ),
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清除搜索',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: busy
                              ? null
                              : () {
                                  query = '';
                                  search.clear();
                                  page = 1;
                                  reload();
                                },
                        ),
                ),
                onSubmitted: (s) {
                  query = s.trim();
                  page = 1;
                  reload();
                },
              ),
            ),
            Wrap(
              spacing: 6,
              children: [
                if (widget.favorites)
                  PopupMenuButton<String>(
                    enabled: !busy,
                    initialValue: group,
                    itemBuilder: (_) => [
                      for (final g in ['', ...groups])
                        PopupMenuItem(
                          value: g,
                          child: Text(g.isEmpty ? '全部分组' : g),
                        ),
                    ],
                    onSelected: (g) {
                      group = g;
                      page = 1;
                      reload();
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        group.isEmpty ? '全部分组 ▾' : '$group ▾',
                        style: TextStyle(color: context.fl.primary),
                      ),
                    ),
                  ),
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
                if (!widget.favorites &&
                    query.isEmpty &&
                    search.text.trim().isEmpty)
                  TextButton(
                    onPressed: busy || rangeTotal == 0
                        ? null
                        : () async {
                            final request = <String, dynamic>{
                              'action': 'clean',
                              'anchor': anchor,
                              'until':
                                  DateTime.now().millisecondsSinceEpoch + 1,
                              ...range,
                            };
                            if (!await confirm(
                              '永久清理记录？',
                              '将分批删除$label内全部存档（当前 $rangeTotal 条），包括收藏和显示过滤隐藏的记录。中途可停止，已删除的记录无法恢复。',
                              '清理',
                            )) {
                              return;
                            }
                            page = 1;
                            await reload(request);
                          },
                    child: Text(
                      '清理所选日期',
                      style: TextStyle(color: context.fl.danger),
                    ),
                  ),
              ],
            ),
            if (issue.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(issue, style: TextStyle(color: context.fl.danger)),
              ),
            if (busy && progress.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Expanded(child: Text(progress, style: context.fl.compact)),
                    TextButton(
                      onPressed: stopRequested
                          ? null
                          : () => setState(() => stopRequested = true),
                      child: Text(
                        stopRequested
                            ? '正在停止'
                            : cleaning
                            ? '停止清理'
                            : '停止搜索',
                      ),
                    ),
                  ],
                ),
              ),
            if (busy) LinearProgressIndicator(value: ratio, minHeight: 2),
            divider,
            Expanded(
              child: rows.isEmpty
                  ? Center(
                      child: Text(
                        busy
                            ? '读取本地存档…'
                            : policy.active && rangeTotal > 0
                            ? '当前显示策略下没有匹配的会话'
                            : total == 0
                            ? widget.favorites
                                  ? '暂无匹配的收藏。可从本地历史中选择会话加入分组。'
                                  : '没有历史记录'
                            : '本页没有符合过滤策略的会话',
                        style: context.fl.compact,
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
                            style: TextStyle(color: context.fl.primary),
                          ),
                          title: Text(
                            r['request']['url'],
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '$at   ·   ${r['duration'] ?? 0} ms   ·   ${r['response']?['status'] ?? r['status']}${r['group'] == null ? '' : '   ·   ${r['group']}'}',
                            style: context.fl.compact,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '查看报文',
                                icon: const Icon(
                                  Icons.vertical_split_outlined,
                                  size: 19,
                                ),
                                onPressed: busy
                                    ? null
                                    : () => detail(r, preview: true),
                              ),
                              IconButton(
                                tooltip: r['group'] == null ? '收藏到分组' : '管理收藏',
                                icon: Icon(
                                  r['group'] == null
                                      ? Icons.bookmark_border
                                      : Icons.bookmark,
                                  color: context.fl.primary,
                                  size: 19,
                                ),
                                onPressed: busy ? null : () => favorite(r),
                              ),
                            ],
                          ),
                          onTap: busy ? null : () => detail(r),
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
                          reload(null, true);
                        },
                  icon: const Icon(Icons.chevron_left),
                  tooltip: '上一页',
                ),
                Flexible(
                  child: Text(
                    approximate
                        ? '第 $page 页 · 已匹配 $total 条 · 本页显示 ${rows.length} 条'
                        : '$page / $pages 页 · 共 $total 条 · 本页显示 ${rows.length} 条',
                    style: context.fl.compact,
                  ),
                ),
                IconButton(
                  onPressed: !more || busy
                      ? null
                      : () {
                          page++;
                          reload(null, true);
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
