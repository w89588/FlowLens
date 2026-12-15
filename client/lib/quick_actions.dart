part of 'main.dart';

class _QuickItem {
  const _QuickItem(
    this.group,
    this.label,
    this.hint,
    this.icon,
    this.run, {
    this.active = false,
  });
  final String group, label, hint;
  final IconData icon;
  final Future<void> Function() run;
  final bool active;
}

extension _QuickActions on _Desk {
  bool get _canQuick =>
      mounted &&
      !working &&
      !remote &&
      !widget.captureOnly &&
      local != null &&
      !resident.quitting &&
      !resident.restarting &&
      ModalRoute.of(context)?.isCurrent == true;

  Widget quickShortcuts(Widget child) {
    if (widget.captureOnly || remote) return child;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            quickActions(),
        const SingleActivator(
          LogicalKeyboardKey.keyN,
          control: true,
          shift: true,
        ): () =>
            quickActions('节点'),
        const SingleActivator(
          LogicalKeyboardKey.keyL,
          control: true,
          shift: true,
        ): () =>
            quickActions('配置'),
        const SingleActivator(
          LogicalKeyboardKey.keyP,
          control: true,
          shift: true,
        ): () {
          if (_canQuick) startStop();
        },
      },
      child: Focus(autofocus: true, skipTraversal: true, child: child),
    );
  }

  Future<void> quickLibrary(Json library, Json item) async {
    if (!_canQuick || library['active'] == item['id']) return;
    if (mihomoDraft.dirty) {
      notify('有未应用的草稿，请先在 Mihomo 配置中处理。');
      return;
    }
    if (!await confirm(
          '切换到「${item['name']}」？',
          '切换后，新连接将使用该配置的规则、节点和 DNS。',
          '切换并应用',
        ) ||
        !_canQuick ||
        mihomoDraft.dirty) {
      return;
    }
    await perform(() async {
      await local!.post('/flowlens/library', {
        'action': 'switch',
        'id': item['id'],
        'revision': library['revision'],
      });
      if (mounted) {
        nodes = {};
        speeds.clear();
        notify('已切换到 ${item['name']}');
      }
    });
  }

  Future<void> quickActions([String initial = '全部']) async {
    if (!_canQuick || quickOpen) return;
    quickOpen = true;
    final gateway = local!;
    try {
      final actions = <_QuickItem>[
        _QuickItem(
          '代理',
          running ? '停止代理' : '启动代理',
          'Ctrl + Shift + P',
          running ? Icons.stop : Icons.play_arrow,
          startStop,
        ),
        _QuickItem(
          '代理',
          '管理网络入口',
          Gateway.windows ? '系统代理和 TUN 可同时开启' : '手动代理或 TUN',
          Icons.lan_outlined,
          networkEntry,
        ),
        if (running)
          _QuickItem(
            '代理',
            '复制本机代理地址',
            '127.0.0.1:$actualPort',
            Icons.copy_rounded,
            copyProxyAddress,
          ),
        _QuickItem(
          '工具',
          '打开抓包工作台',
          kIsWeb ? '进入调试界面' : '独立调试窗口',
          Icons.open_in_new,
          openCapture,
        ),
        _QuickItem(
          '工具',
          '流量统计',
          '应用、域名与节点',
          Icons.bar_chart_rounded,
          () async => selectPage(trafficStatsPage),
        ),
        _QuickItem(
          '工具',
          '节点健康',
          '延迟与可用率',
          Icons.monitor_heart_outlined,
          () async => selectPage(nodeHealthPage),
        ),
      ];
      final failures = <String>[];
      Future<Json> read(String path, String area) async {
        try {
          return await gateway.read(path).timeout(const Duration(seconds: 2))
              as Json;
        } catch (_) {
          failures.add(area);
          return {};
        }
      }

      final sources = await Future.wait([
        read('/flowlens/library', '配置'),
        read('/flowlens/nodes', '节点'),
      ]);
      if (!_canQuick || local != gateway) return;
      final library = sources[0];
      for (final item in _maps(library['entries'])) {
        actions.add(
          _QuickItem(
            '配置',
            item['name'],
            item['subscription'] == true ? '订阅' : '本地配置',
            Icons.library_books_outlined,
            () => quickLibrary(library, item),
            active: library['active'] == item['id'],
          ),
        );
      }
      for (final row in sources[1].entries) {
        final group = row.value;
        if (group is! Map ||
            group['type']?.toString().toLowerCase() != 'selector') {
          continue;
        }
        for (final name in _strings(group['all'])) {
          actions.add(
            _QuickItem(
              '节点',
              name,
              row.key,
              Icons.hub_outlined,
              () => command('/flowlens/select', {
                'group': row.key,
                'name': name,
                'revision': group['revision'] ?? library['revision'],
              }),
              active: group['now'] == name,
            ),
          );
        }
      }
      if (!mounted) return;
      final picked = await showDialog<_QuickItem>(
        context: context,
        builder: (_) =>
            _QuickPanel(actions: actions, initial: initial, failures: failures),
      );
      if (picked != null && !picked.active && _canQuick && gateway == local) {
        await picked.run();
      }
    } finally {
      quickOpen = false;
    }
  }

  Future<void> setGlobalShortcut(bool value) async {
    try {
      final ok = await Gateway.platform.invokeMethod<bool>(
        'quickShortcut',
        value,
      );
      if (ok != true) throw StateError('occupied');
      update(() => resident.shortcut = value);
    } catch (_) {
      notify('无法切换全局快捷键，请检查 Ctrl + Alt + K 是否被占用。');
    }
  }
}

class _QuickPanel extends StatefulWidget {
  const _QuickPanel({
    required this.actions,
    required this.initial,
    required this.failures,
  });
  final List<_QuickItem> actions;
  final List<String> failures;
  final String initial;
  @override
  State<_QuickPanel> createState() => _QuickPanelState();
}

class _QuickPanelState extends State<_QuickPanel> {
  late String group = widget.initial;
  String term = '';
  int cursor = 0;
  final scroll = ScrollController();
  final search = FocusNode();
  @override
  void dispose() {
    search.dispose();
    scroll.dispose();
    super.dispose();
  }

  void reset() {
    cursor = 0;
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.actions
        .where(
          (a) =>
              (group == '全部' || group == a.group) &&
              '${a.label} ${a.hint} ${a.group}'.toLowerCase().contains(term),
        )
        .toList();
    void move(int n) {
      if (items.isEmpty) return;
      setState(() => cursor = (cursor + n) % items.length);
      if (!scroll.hasClients) return;
      final top = cursor * 64.0, bottom = top + 64;
      final viewport = scroll.position.viewportDimension;
      if (top < scroll.offset) scroll.jumpTo(top);
      if (bottom > scroll.offset + viewport) scroll.jumpTo(bottom - viewport);
    }

    final mobile = MediaQuery.sizeOf(context).width < 600;
    return Dialog(
      insetPadding: EdgeInsets.all(mobile ? 10 : 28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 535),
        child: LayoutBuilder(
          builder: (context, limits) {
            final small = limits.maxHeight < 310;
            return Focus(
              onKeyEvent: (_, event) {
                if (event is KeyUpEvent) return KeyEventResult.ignored;
                if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                  move(1);
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                  move(-1);
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: TextField(
                      autofocus: !mobile,
                      focusNode: search,
                      onChanged: (v) => setState(() {
                        term = v.trim().toLowerCase();
                        reset();
                      }),
                      onSubmitted: (_) {
                        if (items.isNotEmpty) {
                          Navigator.pop(context, items[cursor]);
                        }
                      },
                      decoration: InputDecoration(
                        hintText: '搜索操作、节点或配置',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: IconButton(
                          tooltip: '关闭',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close),
                        ),
                      ),
                    ),
                  ),
                  if (!small)
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final label in ['全部', '代理', '节点', '配置', '工具'])
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              child: ChoiceChip(
                                label: Text(label),
                                showCheckmark: false,
                                selected: label == group,
                                onSelected: (_) => setState(() {
                                  group = label;
                                  reset();
                                }),
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (widget.failures.isNotEmpty && !small)
                    Text(
                      '${widget.failures.join('、')}读取失败，请稍后重试',
                      style: context.fl.compact,
                    ),
                  const SizedBox(height: 6),
                  Flexible(
                    child: items.isEmpty
                        ? Center(
                            child: Text('没有匹配项', style: context.fl.compact),
                          )
                        : ListView.builder(
                            controller: scroll,
                            itemExtent: 64,
                            itemCount: items.length,
                            itemBuilder: (c, i) {
                              final a = items[i];
                              return Material(
                                color: i == cursor
                                    ? context.fl.accentFill
                                    : Colors.transparent,
                                child: ListTile(
                                  dense: true,
                                  leading: Icon(
                                    a.icon,
                                    size: 21,
                                    color: context.fl.primary,
                                  ),
                                  title: Text(
                                    a.label,
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 1,
                                  ),
                                  subtitle: Text(
                                    '${a.group} · ${a.hint}',
                                    style: context.fl.compact,
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 1,
                                  ),
                                  trailing: a.active
                                      ? Icon(
                                          Icons.check,
                                          color: context.fl.primary,
                                          size: 20,
                                        )
                                      : null,
                                  onTap: () => Navigator.pop(context, a),
                                ),
                              );
                            },
                          ),
                  ),
                  if (!small && !mobile)
                    Padding(
                      padding: EdgeInsets.all(12),
                      child: Text(
                        '↑ ↓ 选择　Enter 执行　Ctrl + Shift + N 节点　Ctrl + Shift + L 配置',
                        style: context.fl.compact,
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
