part of 'main.dart';

class NetworkOptionsPage extends StatefulWidget {
  const NetworkOptionsPage({super.key, required this.gateway});
  final Gateway gateway;
  @override
  State<NetworkOptionsPage> createState() => _NetworkOptionsState();
}

class _NetworkOptionsState extends State<NetworkOptionsPage> {
  static const _stackNames = {
    'mixed': '混合',
    'system': '系统',
    'gvisor': 'gVisor',
  };
  final mtu = TextEditingController(), exclude = TextEditingController();
  Json? defaults, geo;
  String stack = '', issue = '', geoError = '';
  bool android = Gateway.mobileHost,
      hijack = false,
      strict = false,
      active = false,
      busy = false,
      checking = false;
  bool get locked => active || busy;
  Timer? poll;
  @override
  void initState() {
    super.initState();
    load();
    geoAction();
  }

  @override
  void dispose() {
    poll?.cancel();
    mtu.dispose();
    exclude.dispose();
    super.dispose();
  }

  void fill(Json p) {
    stack = p['stack'];
    mtu.text = p['mtu'].toString();
    exclude.text = (p['exclude'] as List).join('\n');
    hijack = p['dnsHijack'] == true;
    strict = p['strict'] == true;
  }

  Future<void> load({Json? settings}) async {
    setState(() {
      issue = '';
      busy = true;
    });
    try {
      final g = widget.gateway;
      final Json data = settings == null
          ? await g.read('/flowlens/network')
          : await g.post('/flowlens/network', settings);
      if (!mounted) return;
      defaults = data['defaults'];
      android = data['android'] as bool? ?? Gateway.mobileHost;
      fill(data['settings']);
      active = data['active'] == true;
      if (settings != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已保存，下一次启动 TUN 时生效')));
      }
    } catch (e) {
      issue = '$e'.replaceFirst('Exception: ', '');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  List<Widget> stackOptions() {
    final recommended = android ? defaults!['stack'] : null;
    final label = _stackNames[recommended];
    return [
      Text('协议栈', style: context.fl.compact),
      Wrap(
        spacing: 8,
        children: [
          for (final item in _stackNames.entries)
            ChoiceChip(
              label: Text(
                item.key == recommended ? '${item.value} · 推荐' : item.value,
              ),
              selected: stack == item.key,
              onSelected: locked
                  ? null
                  : (_) => setState(() => stack = item.key),
            ),
        ],
      ),
      if (label != null && stack != recommended)
        Text(
          '如果 TCP 连接超时，可选择 $label 后保存。单独切换协议栈会保留其他参数。',
          style: context.fl.compact,
        ),
    ];
  }

  Future<void> geoAction([String? action, bool? enabled]) async {
    poll?.cancel();
    if (mounted) {
      setState(() {
        checking = true;
        geoError = '';
      });
    }
    try {
      final g = widget.gateway;
      final Json reply = action == null
          ? await g.read('/flowlens/geo')
          : await g.post('/flowlens/geo', {
              'action': action,
              'enabled': ?enabled,
            });
      if (!mounted) return;
      geo = reply['config'];
      checking = reply['busy'] == true;
      if (checking) poll = Timer(const Duration(seconds: 2), geoAction);
    } catch (e) {
      geoError = '$e'.replaceFirst('Exception: ', '');
      checking = false;
    }
    if (mounted) setState(() {});
  }

  String version(Json? release) {
    if (release == null || release['key'] == null || release['key'] == '') {
      return '内置数据';
    }
    return '${release['date'].toString().split('T').first} · ${release['key'].toString().substring(0, 8)}';
  }

  Widget geodata() {
    final cfg = geo;
    return box([
      const Text(
        'GeoIP · GeoSite · ASN',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      space,
      if (cfg != null) ...[
        Text('当前版本  ${version(cfg['active'])}'),
        if (cfg['pending'] != null)
          Text(
            '下次启动内核  ${version(cfg['pending'])}',
            style: TextStyle(color: context.fl.primary),
          ),
        if (cfg['previous'] != null)
          Text('上一版本  ${version(cfg['previous'])}', style: context.fl.compact),
        if (cfg['message'] != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(cfg['message'], style: context.fl.compact),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('每天自动检查并下载'),
          subtitle: Text(
            '从 MetaCubeX 下载，验证 SHA-256 及文件格式。失败时继续使用当前数据。',
            style: context.fl.compact,
          ),
          value: cfg['auto'] == true,
          onChanged: checking ? null : (v) => geoAction('auto', v),
        ),
        if (!checking)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (cfg['pending'] == null) ...[
                OutlinedButton(
                  onPressed: () => geoAction('update'),
                  child: const Text('检查并更新'),
                ),
                if (cfg['previous'] != null)
                  TextButton(
                    onPressed: () => geoAction('previous'),
                    child: const Text('回退上一版本'),
                  ),
                if (cfg['active']?['key'] != '')
                  TextButton(
                    onPressed: () => geoAction('bundled'),
                    child: const Text('恢复内置版'),
                  ),
              ] else
                TextButton(
                  onPressed: () => geoAction('cancel'),
                  child: const Text('取消待切换版本'),
                ),
            ],
          ),
        Text('回退会停用自动更新。切换版本需完全退出并重新打开 FlowLens。', style: context.fl.compact),
      ],
      if (checking) const LinearProgressIndicator(),
      if (geoError.isNotEmpty) ...[
        Text(geoError, style: TextStyle(color: context.fl.danger)),
        TextButton(onPressed: geoAction, child: const Text('重试')),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('TUN 和地理数据库'),
      actions: [
        IconButton(
          tooltip: '重新载入',
          onPressed: busy ? null : () => load(),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: ListView(
      padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 750 ? 16 : 26),
      children: [
        if (busy) const LinearProgressIndicator(),
        if (issue.isNotEmpty)
          Text(issue, style: TextStyle(color: context.fl.danger)),
        if (defaults != null)
          box([
            const Text(
              '虚拟网卡参数',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            space,
            if (active)
              Text(
                '请先在主窗口切换到手动代理，再重新载入此页。',
                style: TextStyle(color: context.fl.danger),
              ),
            ...stackOptions(),
            space,
            TextField(
              controller: mtu,
              enabled: !locked,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'MTU',
                helperText: '1280–9000，一般保留 ${defaults!['mtu']}。',
                helperMaxLines: 2,
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('接管 DNS 查询'),
              subtitle: Text(
                '将 TCP / UDP 53 端口查询交给内核处理。',
                style: context.fl.compact,
              ),
              value: hijack,
              onChanged: locked ? null : (v) => setState(() => hijack = v),
            ),
            if (Gateway.windows && !android)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('严格路由'),
                subtitle: Text(
                  '需以管理员身份运行整个应用，临时授权和服务模式不支持。可能影响局域网访问。',
                  style: context.fl.compact,
                ),
                value: strict,
                onChanged: locked ? null : (v) => setState(() => strict = v),
              ),
            space,
            TextField(
              controller: exclude,
              enabled: !locked,
              minLines: 2,
              maxLines: 8,
              decoration: const InputDecoration(
                labelText: '不进入 TUN 的网段',
                hintText: '192.168.0.0/16\n10.20.0.0/16',
                helperText: '每行一个 IPv4 或 IPv6 网段，排除的流量将不经过代理。',
                helperMaxLines: 3,
              ),
            ),
            space,
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: locked
                      ? null
                      : () => load(
                          settings: {
                            'stack': stack,
                            'mtu': int.tryParse(mtu.text.trim()) ?? 0,
                            'dnsHijack': hijack,
                            'strict': strict,
                            'exclude': exclude.text
                                .split(RegExp(r'[\s,，]+'))
                                .where((v) => v.isNotEmpty)
                                .toList(),
                          },
                        ),
                  child: const Text('保存参数'),
                ),
                TextButton(
                  onPressed: locked
                      ? null
                      : () => setState(() => fill(defaults!)),
                  child: const Text('填入默认值'),
                ),
              ],
            ),
          ]),
        geodata(),
      ],
    ),
  );
}
