part of 'main.dart';

const _mcpPath = '/procs/mcp';

extension _McpSettings on _Desk {
  Future<void> openMcp({bool? enabled}) async {
    final g = local;
    if (g == null || g.remote || remote || working) return;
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
  String issue = '';
  bool busy = false, revealed = false;
  bool get enabled => token != null;
  String get url => widget.gateway.base.resolve('/mcp').toString();
  bool get local {
    final g = widget.gateway;
    return !g.remote &&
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
  Future<void> load({bool? enable, _McpCopy? copy}) async {
    if (busy || !local) return;
    final selected = client;
    setState(() {
      busy = true;
      issue = '';
      if (copy == null) revealed = false;
    });
    final g = widget.gateway;
    try {
      final Json data = enable == null
          ? await g.read(_mcpPath)
          : await g.post(_mcpPath, {'enabled': enable});
      if (!mounted) return;
      if (data['enabled'] == false) {
        token = null;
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
    } catch (_) {
      token = null;
      revealed = false;
      issue = '无法确认本机 MCP 状态，请重新读取。';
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
      title: const Text('本机 MCP · 只读'),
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
                        '关闭 MCP 或退出内核后令牌失效。再次开启时，请重新复制配置并在客户端重连。',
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
