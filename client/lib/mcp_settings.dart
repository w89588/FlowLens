part of 'main.dart';

const _mcpPath = '/procs/mcp';

extension _McpSettings on _Desk {
  Future<void> openMcp({bool? enabled}) async {
    final g = local;
    if (!Platform.isWindows || g == null || g.remote || remote || working) {
      return;
    }
    await perform(() async {
      if (enabled != null) await g.post(_mcpPath, {'enabled': enabled});
      if (enabled == false || !mounted || remote || local != g) return;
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
  Set<String> grants = const {};
  String issue = '';
  bool busy = false, revealed = false;
  bool get enabled => token != null;
  String get url => widget.gateway.base.resolve('/mcp').toString();
  bool get local {
    final g = widget.gateway;
    return Platform.isWindows &&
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
        grants = const {};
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
      grants = Set<String>.from(data['permissions'] ?? const []);
    } catch (_) {
      token = null;
      grants = const {};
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
    final next = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _McpPermissions(groups: groups, initial: grants),
    );
    if (!mounted || next == null) return;
    if (busy || !enabled || original != revision) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('本机 MCP 状态已变化，未保存权限。请重新读取。')),
      );
      return;
    }
    await load(changes: {'revision': original, 'permissions': next.toList()});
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
      title: Text(grants.isEmpty ? '本机 MCP · 只读' : '本机 MCP · 已授权写入'),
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
            Text(_mcpCount(groups, grants), style: context.fl.compact),
          ],
        ),
        if (grants.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '所有已连接客户端均可使用 · ${groups.where((g) => grants.contains(g['id'])).map((g) => g['title']).join('、')}',
              style: TextStyle(color: context.fl.danger, fontSize: 13),
            ),
          ),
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

String _mcpCount(List<Json> groups, Set<String> grants) {
  var active = 0, total = 0;
  for (final g in groups) {
    final count = (g['tools'] as List).length;
    total += count;
    if (g['id'] == 'read' || grants.contains(g['id'])) active += count;
  }
  return '已开放 $active / $total 个工具';
}

class _McpPermissions extends StatefulWidget {
  const _McpPermissions({required this.groups, required this.initial});
  final List<Json> groups;
  final Set<String> initial;

  @override
  State<_McpPermissions> createState() => _McpPermissionsState();
}

class _McpPermissionsState extends State<_McpPermissions> {
  late final draft = {...widget.initial};
  bool showTools = false;

  @override
  Widget build(BuildContext context) {
    final changed =
        draft.length != widget.initial.length ||
        !draft.containsAll(widget.initial);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
      title: const Text('MCP 工具权限'),
      content: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '保存后立即对持有当前令牌的所有客户端生效。撤权不会撤销已保存的规则、插件和其他设置。客户端若缓存工具列表，请重新连接。',
              ),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    _mcpCount(widget.groups, draft),
                    style: context.fl.compact,
                  ),
                  TextButton(
                    onPressed: () => setState(() => showTools = !showTools),
                    child: Text(showTools ? '隐藏工具名' : '显示工具名'),
                  ),
                ],
              ),
              for (final group in widget.groups) ...[
                divider,
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(group['title']),
                  subtitle: Text(
                    group['description'],
                    style: context.fl.compact,
                  ),
                  value: group['id'] == 'read' || draft.contains(group['id']),
                  onChanged: group['id'] == 'read'
                      ? null
                      : (on) {
                          setState(() {
                            if (on) {
                              draft.add(group['id']);
                            } else {
                              draft.remove(group['id']);
                            }
                          });
                        },
                ),
                if (showTools)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: SelectableText(
                      (group['tools'] as List).join('  ·  '),
                      style: mono,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: draft.isEmpty ? null : () => setState(draft.clear),
          child: const Text('恢复只读'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: changed ? () => Navigator.pop(context, draft) : null,
          child: const Text('保存权限'),
        ),
      ],
    );
  }
}
