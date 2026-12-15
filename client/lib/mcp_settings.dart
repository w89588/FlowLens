part of 'main.dart';

const _mcpPath = '/flowlens/mcp';

extension _McpSettings on _Desk {
  Future<void> openMcp() async {
    final g = local;
    if (g == null || !g.supportsMcp || g.remote || remote || working) {
      return;
    }
    await perform(() async {
      if (!mounted || remote || local != g) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => McpConfigPage(gateway: g)),
      );
    });
  }
}

class McpConfigPage extends StatefulWidget {
  const McpConfigPage({super.key, required this.gateway});
  final Gateway gateway;

  @override
  State<McpConfigPage> createState() => _McpConfigState();
}

enum _McpCopy { config, url, token, header }

class _McpConfigState extends State<McpConfigPage> with WidgetsBindingObserver {
  McpClient client = McpClient.claude;
  String? token;
  String revision = '';
  List<Json> groups = const [];
  String mode = 'read';
  String issue = '';
  bool busy = false, revealed = false;
  bool get enabled => token != null;
  String get url => widget.gateway.base.resolve('/mcp').toString();
  bool get local {
    final g = widget.gateway;
    return g.supportsMcp &&
        !g.remote &&
        g.base.isScheme('http') &&
        g.base.host == '127.0.0.1' &&
        g.base.hasPort &&
        g.base.userInfo.isEmpty;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      load();
    } else if (revealed) {
      setState(() => revealed = false);
    }
  }

  // Read again before copying. Another window may have revoked the credential.
  Future<void> load({bool? enable, _McpCopy? copy, Json? changes}) async {
    if (busy || !local) return;
    final selected = client;
    setState(() {
      busy = true;
      issue = '';
      if (copy == null) revealed = false;
    });
    final g = widget.gateway;
    try {
      final Json data = changes != null
          ? await g.post('$_mcpPath/permissions', changes)
          : enable == null
          ? await g.read(_mcpPath)
          : await g.post(_mcpPath, {'enabled': enable});
      if (!mounted) return;
      if (data['enabled'] == false) {
        token = null;
        mode = 'read';
        groups = const [];
        revealed = false;
        return;
      }
      final value = data['token'];
      if (data['enabled'] != true ||
          data['url'] != url ||
          value is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(value) ||
          value == g.token) {
        throw const FormatException();
      }
      if (token != value) revealed = false;
      token = value;
      revision = data['revision'] ?? '';
      groups = List<Json>.from(data['groups'] ?? const []);
      mode = data['mode'] ?? 'read';
    } catch (_) {
      token = null;
      mode = 'read';
      groups = const [];
      revealed = false;
      issue = changes == null
          ? '无法确认本机 MCP 状态，请重新读取。'
          : '权限保存未确认。请重新读取最新设置后再试。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
    final key = token;
    if (!mounted ||
        key == null ||
        copy == null ||
        client != selected ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final text = switch (copy) {
      _McpCopy.config => selected.render(url, key),
      _McpCopy.url => url,
      _McpCopy.token => key,
      _McpCopy.header => 'Authorization: Bearer $key',
    };
    try {
      await _copyField(context, text);
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法写入剪贴板，请稍后重试')));
      }
    }
  }

  void select(McpClient next) => setState(() {
    client = next;
    revealed = false;
  });

  Future<void> managePermissions() async {
    if (busy || !enabled || revision.isEmpty) return;
    final original = revision;
    setState(() => revealed = false);
    final next = await showDialog<String>(
      context: context,
      builder: (_) => _McpPermissions(initial: mode),
    );
    if (!mounted || next == null) return;
    if (busy || !enabled || original != revision) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('本机 MCP 状态已变化，未保存权限。请重新读取。')),
      );
      return;
    }
    await load(changes: {'revision': original, 'mode': next});
  }

  Widget clients() => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 600 ||
          MediaQuery.textScalerOf(context).scale(14) > 18) {
        return _dropdown('客户端', client.name, {
          for (final c in McpClient.values) c.name: c.label,
        }, (name) => select(McpClient.values.byName(name)));
      }
      final colors = context.fl;
      return Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final c in McpClient.values)
            Semantics(
              selected: client == c,
              child: TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: c == client ? colors.primary : colors.muted,
                  backgroundColor: c == client ? colors.accentFill : null,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => select(c),
                child: Text(c.label),
              ),
            ),
        ],
      );
    },
  );

  Widget connection() => box([
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text(kIsWeb ? 'NAS 本机 MCP' : '本机 MCP'),
      value: enabled,
      onChanged: busy || issue.isNotEmpty ? null : (v) => load(enable: v),
      subtitle: Text(
        enabled
            ? 'Streamable HTTP  ·  仅限本机访问，默认脱敏'
            : issue.isNotEmpty
            ? '状态未知'
            : '开启后即可复制当前连接配置。',
        style: context.fl.compact,
      ),
    ),
    if (issue.isNotEmpty)
      Text(issue, style: TextStyle(color: context.fl.danger)),
    if (enabled) ...[
      if (groups.isNotEmpty) ...[
        divider,
        Wrap(
          spacing: 12,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: busy || revision.isEmpty ? null : managePermissions,
              icon: const Icon(Icons.tune, size: 17),
              label: const Text('管理权限'),
            ),
            Text(_mcpModes[mode] ?? '自定义', style: context.fl.compact),
          ],
        ),
        Text(_mcpHint[mode] ?? '', style: context.fl.compact),
      ],
      divider,
      const SizedBox(height: 8),
      Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 10,
        children: [
          SizedBox(
            width: MediaQuery.sizeOf(context).width < 600
                ? double.infinity
                : null,
            child: SelectableText(url, style: mono),
          ),
          for (final item in const [
            (_McpCopy.url, '复制地址'),
            (_McpCopy.token, '复制令牌'),
            (_McpCopy.header, '复制请求头'),
          ])
            TextButton.icon(
              onPressed: busy ? null : () => load(copy: item.$1),
              icon: const Icon(Icons.copy_rounded, size: 15),
              label: Text(item.$2),
            ),
        ],
      ),
    ],
  ]);

  Widget preview() {
    final colors = context.fl;
    final text = client.render(
      enabled ? url : 'http://127.0.0.1:<端口>/mcp',
      revealed && enabled ? token! : '••••••••',
    );
    return box([
      clients(),
      space,
      Text(
        client.hint,
        style: TextStyle(color: colors.muted, fontSize: 13, height: 1.5),
      ),
      space,
      DecoratedBox(
        decoration: BoxDecoration(
          color: colors.canvas,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colors.border),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                runSpacing: 6,
                spacing: 8,
                children: [
                  Text(
                    '${client.label}  ·  ${client.format}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    children: [
                      IconButton(
                        tooltip: revealed ? '隐藏令牌' : '显示令牌',
                        onPressed: !enabled || busy
                            ? null
                            : () => setState(() => revealed = !revealed),
                        icon: Icon(
                          revealed
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 20,
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: !enabled || busy
                            ? null
                            : () => load(copy: _McpCopy.config),
                        icon: const Icon(Icons.copy_rounded, size: 17),
                        label: const Text('复制完整配置'),
                      ),
                    ],
                  ),
                ],
              ),
              space,
              divider,
              space,
              SingleChildScrollView(
                key: ValueKey(client),
                scrollDirection: Axis.horizontal,
                child: revealed
                    ? SelectableText(text, style: mono)
                    : Text(text, style: mono),
              ),
            ],
          ),
        ),
      ),
      space,
      Text(
        enabled
            ? '复制的完整配置含令牌。请只合并到受信任的本机客户端，保留其他服务，勿提交到代码仓库。'
            : '当前仅预览格式，未生成可用凭据。',
        style: colors.compact,
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('MCP 客户端配置'),
      actions: [
        if (local)
          TextButton.icon(
            icon: const Icon(Icons.history),
            label: const Text('调用历史'),
            onPressed: () {
              setState(() => revealed = false);
              Navigator.push<void>(
                context,
                MaterialPageRoute(builder: (_) => _McpHistory(widget.gateway)),
              );
            },
          ),
        if (local)
          IconButton(
            tooltip: '重新读取',
            icon: const Icon(Icons.refresh),
            onPressed: busy ? null : load,
          ),
      ],
    ),
    body: !local
        ? const Center(child: Text('仅限本机使用'))
        : SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1000),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (busy) const LinearProgressIndicator(minHeight: 2),
                      connection(),
                      preview(),
                      Text(
                        '关闭 MCP 或退出内核会撤销令牌和写权限。再次开启时默认只读，请重新复制配置并在客户端重连。',
                        style: context.fl.compact,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
  );
}

const _mcpModes = {'read': '只读', 'ask': '询问', 'full': '完全访问'};
const _mcpHint = {
  'read': '只开放查询与分析工具，不能修改设置或发送请求。',
  'ask': '查询直接执行。写入、删除和发送请求前逐次询问，60 秒未确认将拒绝。',
  'full': '所有已连接客户端都能直接调用全部工具，包括删除数据、编辑插件和发送请求。',
};

class _McpPermissions extends StatefulWidget {
  const _McpPermissions({required this.initial});
  final String initial;
  @override
  State<_McpPermissions> createState() => _McpPermissionsState();
}

class _McpPermissionsState extends State<_McpPermissions> {
  late String draft = widget.initial;
  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
    title: const Text('管理权限'),
    content: SizedBox(
      width: 490,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final m in _mcpModes.entries)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(m.value),
                subtitle: Text(_mcpHint[m.key]!, style: context.fl.compact),
                trailing: Icon(
                  draft == m.key
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  color: draft == m.key ? context.fl.primary : context.fl.muted,
                ),
                onTap: () => setState(() => draft = m.key),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: draft == widget.initial
            ? null
            : () => Navigator.pop(context, draft),
        child: const Text('保存权限'),
      ),
    ],
  );
}

extension _McpApproval on _Desk {
  Future<void> pollMcp() async {
    final g = local;
    if (!mounted ||
        pollingMcp ||
        (status['mcp'] == false && !working && mcpDialog == null) ||
        g == null ||
        !g.supportsMcp ||
        g.remote ||
        widget.captureOnly) {
      return;
    }
    pollingMcp = true;
    try {
      final Json state = await g.read('$_mcpPath/pending');
      if (!mounted || g != local) return;
      final Json? item = state['request'];
      final route = mcpDialog;
      if (route != null) {
        if (item?['ID'] != mcpRequestId && route.isActive) {
          route.navigator?.removeRoute(route);
        }
        return;
      }
      if (item == null) return;
      final id = item['ID'] as String;
      final dialog = DialogRoute<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('允许本次 MCP 写入？'),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    "${item['Group']} · ${item['Tool']}",
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  space,
                  const Text('以下参数来自客户端。敏感字段和正文已隐藏，请仅允许你发起的操作。'),
                  space,
                  SelectableText(item['Details'], style: mono),
                  space,
                  Text(
                    "确认截止 ${_mcpTime(item['Until'])}，超时自动拒绝",
                    style: ctx.fl.compact,
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('拒绝'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('仅允许本次'),
            ),
          ],
        ),
      );
      mcpRequestId = id;
      mcpDialog = dialog;
      unawaited(resolveMcp(g, dialog, id));
      if (Gateway.windows && widget.gateway == null) await _showResident();
    } catch (_) {
      /* A missing desktop or an unreachable core never grants access. */
    } finally {
      pollingMcp = false;
    }
  }

  Future<void> resolveMcp(
    Gateway g,
    DialogRoute<bool> dialog,
    String id,
  ) async {
    try {
      final allow = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(dialog);
      if (!mounted || local != g) return;
      await g.post('$_mcpPath/decision', {'id': id, 'allow': allow == true});
    } catch (_) {
      if (mounted) notify('本次 MCP 请求已失效或未能确认，请查看调用历史。');
    } finally {
      mcpDialog = null;
      mcpRequestId = null;
    }
  }
}

String _mcpTime(int ms) =>
    DateTime.fromMillisecondsSinceEpoch(ms).toString().split('.').first;

class _McpHistory extends StatefulWidget {
  const _McpHistory(this.gateway);
  final Gateway gateway;
  @override
  State<_McpHistory> createState() => _McpHistoryState();
}

class _McpHistoryState extends State<_McpHistory> {
  List<Json> items = [];
  String query = '';
  bool busy = false, failed = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final Json data = await widget.gateway.read('$_mcpPath/history');
      items = List<Json>.from(data['items']);
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = items
        .where(
          (r) => [
            r['Tool'],
            r['Group'],
            r['Status'],
            r['Decision'],
            r['Details'],
            _mcpModes[r['Mode']],
            _mcpTime(r['Started']),
          ].join(' ').toLowerCase().contains(query),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('MCP 调用历史'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: busy ? null : load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '搜索工具、操作、状态或时间',
                  ),
                  onChanged: (s) =>
                      setState(() => query = s.trim().toLowerCase()),
                ),
                space,
                Text(
                  '本次内核运行期间最近 300 条 · 匹配 ${rows.length} 条',
                  style: context.fl.compact,
                ),
                if (busy) const LinearProgressIndicator(),
                if (failed) const Text('读取失败，请刷新重试'),
                if (!busy && !failed && rows.isEmpty)
                  Expanded(
                    child: Center(
                      child: Text(items.isEmpty ? '暂无调用记录' : '没有匹配的调用'),
                    ),
                  ),
                Expanded(
                  child: ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (_, i) {
                      final r = rows[i];
                      return ExpansionTile(
                        key: ValueKey(r),
                        title: Text("${r['Tool']} · ${r['Status']}"),
                        subtitle: Text(
                          "${_mcpTime(r['Started'])}  ·  ${_mcpModes[r['Mode']] ?? '自定义'}  ·  ${r['Duration']} ms",
                        ),
                        expandedAlignment: Alignment.centerLeft,
                        childrenPadding: const EdgeInsets.all(16),
                        children: [
                          SelectableText(
                            "${r['Group']} · ${r['Write'] == true ? '写入' : '查询'}  ${r['Decision']}\n${r['Details']}",
                            style: mono,
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
