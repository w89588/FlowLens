part of 'main.dart';

class NetworkHealthPage extends StatefulWidget {
  const NetworkHealthPage({
    super.key,
    required this.gateway,
    this.initialHost,
    this.initialNode,
  });
  final Gateway gateway;
  final String? initialHost, initialNode;
  @override
  State<NetworkHealthPage> createState() => _HealthState();
}

const _healthPath = '/procs/network-health';
const _resolverLabels = {
  'default': '当前 Mihomo DNS',
  'direct': '直连域名解析器',
  'proxy': '节点域名解析器',
  'system': '操作系统解析',
};

class _HealthState extends State<NetworkHealthPage>
    with SingleTickerProviderStateMixin {
  late final tabs = TabController(
    length: 4,
    vsync: this,
    initialIndex: widget.initialHost != null || widget.initialNode != null
        ? 3
        : 0,
  );
  late final domain = TextEditingController(text: widget.initialHost ?? '');
  final nodeSearch = TextEditingController();
  final appSearch = TextEditingController();
  final selectedNodes = <String>{};
  Json local = {}, apps = {}, link = {};
  Json? report;
  List<Json> nodes = [];
  List<String> resolvers = ['default'];
  String dns = 'default', issue = '';
  Timer? polling;
  bool loading = false,
      working = false,
      appsLoading = false,
      exit = false,
      initial = true;
  int page = 0;

  @override
  void initState() {
    super.initState();
    page = tabs.index;
    tabs.addListener(tabChanged);
    if (!widget.gateway.remote) fetch();
  }

  void tabChanged() {
    if (tabs.index == page) return;
    setState(() {
      page = tabs.index;
      issue = '';
    });
    polling?.cancel();
    if (page == 1) {
      fetchApps();
      polling = Timer.periodic(const Duration(seconds: 2), (_) => fetchApps());
    } else if (page == 0 || page == 2) {
      fetch();
    }
  }

  @override
  void dispose() {
    polling?.cancel();
    tabs.removeListener(tabChanged);
    tabs.dispose();
    domain.dispose();
    nodeSearch.dispose();
    appSearch.dispose();
    super.dispose();
  }

  Future<void> fetch() async {
    if (loading || widget.gateway.remote) return;
    setState(() => loading = true);
    try {
      final Json value = await widget.gateway.read(_healthPath);
      if (!mounted) return;
      setState(() {
        local = value['local'] as Json;
        link = value['link'] as Json? ?? {};
        nodes = (value['nodes'] as List).cast<Json>();
        resolvers = (value['resolvers'] as List).cast<String>();
        if (!resolvers.contains(dns)) dns = 'default';
        if (initial && widget.initialNode != null) {
          selectedNodes.add(widget.initialNode!);
        }
        initial = false;
        selectedNodes.removeWhere(
          (name) => !nodes.any((e) => e['name'] == name),
        );
        issue = '';
      });
    } catch (_) {
      if (mounted) setState(() => issue = '无法读取本机网络状态，请检查内核并刷新。');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> fetchApps() async {
    if (appsLoading || widget.gateway.remote) return;
    appsLoading = true;
    try {
      final Json value = await widget.gateway.read('$_healthPath?apps=1');
      if (mounted && page == 1) {
        setState(() {
          apps = value;
          issue = '';
        });
      }
    } catch (_) {
      if (mounted && page == 1) setState(() => issue = '流量数据暂时不可用。');
    } finally {
      appsLoading = false;
    }
  }

  Future<bool> confirm(String title, String prompt, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(prompt, style: const TextStyle(height: 1.55)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> recover(bool changePort) async {
    if (working ||
        !await confirm(
          changePort ? '选择空闲端口并启动？' : '重试上次网络操作？',
          changePort
              ? '将在本机选择可用的 TCP 和 UDP 端口，保存后以手动代理启动。不会结束其他进程。'
              : '将继续上次未完成的系统代理恢复、停止操作或已授权的入口启动。若其他程序已修改代理，保留其设置。',
          '确认操作',
        ) ||
        !mounted) {
      return;
    }
    setState(() {
      working = true;
      issue = '';
    });
    try {
      await widget.gateway.post('/procs/resident', {
        'action': changePort ? 'freePort' : 'retry',
        'confirm': true,
      });
      if (mounted) await fetch();
    } catch (_) {
      if (mounted) setState(() => issue = '重试未完成。请检查当前用户权限和网络入口占用后刷新。');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> cancelRestore() async {
    if (working || widget.gateway.remote) return;
    setState(() {
      working = true;
      issue = '';
    });
    try {
      await widget.gateway.post('/procs/resident', {'action': 'cancelStartup'});
      if (mounted) await fetch();
    } catch (_) {
      if (mounted) {
        setState(() => issue = '无法取消，请刷新网络状态。');
      }
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> choose() async {
    final items = await showDialog<List<String>>(
      context: context,
      builder: (_) => _MemberPicker(
        title: '选择最多三个节点',
        options: {
          for (final n in nodes) n['name'] as String: n['kind'] as String,
        },
        initial: selectedNodes.toList(),
      ),
    );
    if (!mounted || items == null) return;
    if (items.length > 3) {
      setState(() => issue = '一次最多比较三个节点，请重新选择。');
      return;
    }
    setState(() {
      selectedNodes
        ..clear()
        ..addAll(items);
      issue = '';
    });
  }

  Future<void> run(String action, {String? only}) async {
    if (working || widget.gateway.remote) return;
    final host = action == 'connect' ? 'www.gstatic.com' : domain.text.trim();
    final selected = action == 'dns'
        ? <String>[]
        : only == null
        ? selectedNodes.toList()
        : [only];
    final withExit = exit && action == 'site';
    if (host.isEmpty ||
        host.length > 253 ||
        RegExp(r'[/@\\?#&:%\s]').hasMatch(host) ||
        !host.contains('.')) {
      setState(() => issue = '请只输入公开网站的域名，不含协议、账号、路径或端口。');
      return;
    }
    if (action != 'dns' && selected.isEmpty) {
      setState(() => issue = '请明确选择节点或 DIRECT 直连。');
      return;
    }
    final details = action == 'dns'
        ? '将把 $host 交给系统解析器及${_resolverLabels[dns]}查询。系统 DNS 可能绕过代理。'
        : '${_resolverLabels[dns]}将解析 $host，经以下节点分别发送一次 HTTPS HEAD 请求。\n${selected.join('、')}\n'
              '${action == 'connect' ? '仅访问 /generate_204。' : '仅访问网站首页。'}不会跟随重定向，也不会转发抓包内容、Cookie 或凭据。'
              '${withExit ? '\n还将经每个节点访问 www.cloudflare.com/cdn-cgi/trace，Cloudflare 可见对应出口 IP，仅展示 IP 和地区代码。' : ''}';
    if (!await confirm('确认联网检测？', details, '开始检测') || !mounted) return;
    setState(() {
      working = true;
      report = null;
      issue = '';
    });
    if (page != 3) tabs.animateTo(3);
    try {
      final Json data = await widget.gateway.post(_healthPath, {
        'action': action,
        'domain': action == 'connect' ? '' : host,
        'resolver': dns,
        'nodes': selected,
        'exit': withExit,
        'confirm': true,
      });
      if (!mounted) return;
      setState(() => report = data);
      if (action == 'connect') await fetch();
    } catch (err) {
      if (mounted) {
        setState(
          () => issue = err.toString().contains('12 秒')
              ? '请求过于频繁，请间隔 12 秒再试。'
              : '检测未完成，请检查域名、可用节点及当前 DNS 设置。',
        );
      }
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.gateway.remote) {
      return Scaffold(
        appBar: AppBar(title: const Text('网络诊断')),
        body: const Center(child: Text('仅限本机使用')),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('网络诊断'),
        actions: [
          IconButton(
            tooltip: '刷新本机状态',
            onPressed: working || loading
                ? null
                : page == 1
                ? fetchApps
                : fetch,
            icon: const Icon(Icons.refresh),
          ),
        ],
        bottom: TabBar(
          controller: tabs,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          labelPadding: const EdgeInsets.symmetric(horizontal: 13),
          tabs: const [
            Tab(text: '本机入口'),
            Tab(text: '应用流量'),
            Tab(text: '节点趋势'),
            Tab(text: '站点检测'),
          ],
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: Column(
              children: [
                if (loading || working)
                  const LinearProgressIndicator(minHeight: 2),
                if (issue.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(issue, style: const TextStyle(color: red)),
                  ),
                Expanded(
                  child: switch (page) {
                    0 => entry(),
                    1 => applications(),
                    2 => trends(),
                    _ => checks(),
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget datum(String label, String value, {Color? color}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 88, child: Text(label, style: compact)),
        Expanded(
          child: Text(
            value,
            style: TextStyle(fontSize: 13, color: color ?? white),
          ),
        ),
      ],
    ),
  );
  Widget scroll(List<Widget> body) => ListView(
    key: PageStorageKey('health-$page'),
    padding: const EdgeInsets.all(16),
    children: body,
  );

  Widget entry() {
    if (local.isEmpty) {
      return const Center(child: Text('等待读取本机状态', style: compact));
    }
    final settings = local['settings'] as Json;
    final routes = (local['routes'] as List? ?? []).cast<String>();
    final notices = (local['notices'] as List? ?? []).cast<String>();
    return scroll([
      box([
        Row(
          children: [
            Icon(
              local['listening'] == true
                  ? Icons.check_circle_outline
                  : Icons.pause_circle_outline,
              color: local['listening'] == true ? mint : muted,
            ),
            gap,
            Expanded(
              child: Text(
                local['entry'],
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        space,
        datum(
          local['listening'] == true ? '正在监听' : '预设端口',
          '${local['port']}  ·  TCP / UDP',
        ),
        if (local['listening'] == true)
          datum('访问范围', local['lan'] == true ? '允许局域网访问' : '仅本机'),
        datum(
          '分流模式',
          const {'rule': '规则', 'direct': '直连', 'global': '全局'}[local['mode']] ??
              local['mode'],
        ),
        datum(
          '系统代理',
          local['proxy'],
          color: local['conflict'] == true ? red : null,
        ),
        if (local['service'] != '') datum('TUN 权限', local['service']),
        if (notices.isNotEmpty) ...[
          space,
          divider,
          space,
          for (final n in notices)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(n, style: const TextStyle(fontSize: 13, color: red)),
            ),
        ],
        Wrap(
          spacing: 8,
          children: [
            if (local['retry'] == true)
              FilledButton(
                onPressed: working ? null : () => recover(false),
                child: const Text('重试上次操作'),
              ),
            if (local['freePort'] == true)
              FilledButton(
                onPressed: working ? null : () => recover(true),
                child: const Text('换端口并启动'),
              ),
          ],
        ),
      ]),
      if (link.isNotEmpty)
        box([
          const Text('底层网络', style: TextStyle(fontWeight: FontWeight.w600)),
          space,
          datum(
            '默认链路',
            [
              if ((link['kind'] ?? '') != '') link['kind'],
              link['status'],
            ].join('  ·  '),
          ),
          datum('链路变化', '${link['changes']} 次'),
          if (link['refreshed'] != null)
            datum(
              'DNS 刷新',
              DateTime.fromMillisecondsSinceEpoch(link['refreshed'])
                  .toString()
                  .split('.')
                  .first,
            ),
          if (link['waiting'] == true) ...[
            datum('等待恢复', '已重试 ${link['attempts']} / 4 次', color: cyan),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: working ? null : cancelRestore,
                child: const Text('取消本次自动恢复'),
              ),
            ),
          ],
          const Text(
            '链路状态来自系统。网络切换会刷新 DNS 和新连接使用的网卡信息，已有连接由应用自行恢复。',
            style: compact,
          ),
        ]),
      box([
        const Text('TUN 网卡与路由', style: TextStyle(fontWeight: FontWeight.w600)),
        space,
        datum('当前网卡', local['adapter']),
        datum('协议栈', '${settings['stack']}  ·  MTU ${settings['mtu']}'),
        datum('DNS 劫持', settings['dnsHijack'] == true ? '已配置' : '未配置'),
        datum('严格路由', settings['strict'] == true ? '已配置' : '未配置'),
        datum(
          '排除网段',
          (settings['exclude'] as List? ?? []).isEmpty
              ? '无'
              : (settings['exclude'] as List).join('、'),
        ),
        if (routes.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              '${local['routesActual'] == true ? '实际路由' : 'VPN 配置路由'}  ·  ${local['routeCount']} 条',
            ),
            children: [
              SelectableText(routes.join('\n'), style: mono),
              if (routes.length < local['routeCount'])
                const Text('只显示前 64 条', style: compact),
            ],
          ),
      ]),
      const Text('本页只读取本机状态。主动访问网站需要另行确认。', style: compact),
    ]);
  }

  String amount(dynamic raw) {
    var n = (raw as num? ?? 0).toDouble();
    var i = 0;
    while (n >= 1024 && i < 4) {
      n /= 1024;
      i++;
    }
    return '${n.toStringAsFixed(i == 0 ? 0 : 1)} ${const ['B', 'KB', 'MB', 'GB', 'TB'][i]}';
  }

  Widget applications() {
    final search = appSearch.text.trim().toLowerCase();
    final rows = (apps['apps'] as List? ?? [])
        .cast<Json>()
        .where((e) => e['app'].toString().toLowerCase().contains(search))
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: appSearch,
                decoration: const InputDecoration(
                  hintText: '筛选应用名或包名',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (_) => setState(() {}),
              ),
              space,
              Text(
                '仅统计经过内核的连接，每两秒刷新。累计自${apps['since'] == null ? '本次启动' : DateTime.fromMillisecondsSinceEpoch(apps['since']).toString().split('.').first}。',
                style: compact,
              ),
              if (apps['truncated'] == true)
                const Text('连接过多，部分流量未计入。', style: TextStyle(color: red)),
            ],
          ),
        ),
        Expanded(
          child: rows.isEmpty
              ? const Center(child: Text('暂无匹配的应用流量', style: compact))
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: rows.length,
                  itemBuilder: (c, i) {
                    final a = rows[i];
                    return box([
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              a['app'],
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          gap,
                          Text('${a['active']} 个连接', style: compact),
                        ],
                      ),
                      space,
                      Row(
                        children: [
                          for (final up in [true, false])
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${up ? '↑' : '↓'}  ${amount(a[up ? 'up' : 'down'])}/s',
                                    style: TextStyle(
                                      fontSize: 15,
                                      color: up ? cyan : mint,
                                    ),
                                  ),
                                  Text(
                                    '累计${up ? '上传' : '下载'}  ${amount(a[up ? 'upload' : 'download'])}',
                                    style: compact,
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ]);
                  },
                ),
        ),
      ],
    );
  }

  Widget trends() {
    final filter = nodeSearch.text.trim().toLowerCase();
    final filtered = nodes
        .where((n) => n['name'].toString().toLowerCase().contains(filter))
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: nodeSearch,
                decoration: const InputDecoration(
                  hintText: '搜索节点',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (_) => setState(() {}),
              ),
              space,
              const Text(
                '展示内核测速和本次运行的连通性检测，最多 20 次。红色表示失败，最右为最近一次。',
                style: compact,
              ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('未找到可测试节点', style: compact))
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: filtered.length,
                  itemBuilder: (c, i) {
                    final row = filtered[i];
                    final history = (row['history'] as List? ?? [])
                        .cast<Json>();
                    int peak = 1;
                    for (final h in history) {
                      if (h['delay'] > peak) peak = h['delay'];
                    }
                    return box([
                      Text(
                        row['name'],
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      space,
                      if (history.isEmpty)
                        const Text('暂无延迟记录', style: compact)
                      else ...[
                        Text(
                          '可用率 ${(100 * row['ok'] / history.length).round()}%  ·  ${row['ok']}/${history.length} 次成功  ·  最近${history.last['delay'] == 0 ? '失败' : ' ${history.last['delay']} ms'}',
                          style: compact,
                        ),
                        space,
                        SizedBox(
                          height: 36,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              for (final h in history)
                                Flexible(
                                  child: Tooltip(
                                    message:
                                        '${DateTime.parse(h['time']).toLocal().toString().split('.').first} · ${h['delay'] == 0 ? '失败' : '${h['delay']} ms'}',
                                    child: Container(
                                      margin: const EdgeInsets.only(right: 3),
                                      width: 20,
                                      height: 5 + 30 * h['delay'] / peak,
                                      decoration: BoxDecoration(
                                        color: h['delay'] == 0 ? red : mint,
                                        borderRadius: BorderRadius.circular(3),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                      Wrap(
                        spacing: 4,
                        children: [
                          TextButton(
                            onPressed: working
                                ? null
                                : () => run('connect', only: row['name']),
                            child: const Text('测试连通性'),
                          ),
                          TextButton(
                            onPressed: working
                                ? null
                                : () {
                                    setState(() {
                                      selectedNodes
                                        ..clear()
                                        ..add(row['name']);
                                      report = null;
                                    });
                                    tabs.animateTo(3);
                                  },
                            child: const Text('测试站点'),
                          ),
                        ],
                      ),
                    ]);
                  },
                ),
        ),
      ],
    );
  }

  Widget checks() {
    final data = report;
    return scroll([
      if (data != null) ...results(data),
      box([
        const Text('检测公开网站', style: TextStyle(fontWeight: FontWeight.w600)),
        space,
        TextField(
          controller: domain,
          enabled: !working,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: '网站域名',
            hintText: 'www.example.com',
          ),
        ),
        space,
        IgnorePointer(
          ignoring: working,
          child: _dropdown('内核解析器', dns, {
            for (final key in resolvers) key: _resolverLabels[key] ?? key,
          }, (s) => setState(() => dns = s)),
        ),
        space,
        const Text(
          'DNS 对比会额外查询操作系统的解析结果。站点检测使用所选解析器的首个公网地址，不更改当前分流。',
          style: compact,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: working ? null : () => run('dns'),
            icon: const Icon(Icons.dns_outlined),
            label: const Text('仅比较 DNS'),
          ),
        ),
        divider,
        space,
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final n in selectedNodes)
              InputChip(
                label: Text(n, overflow: TextOverflow.ellipsis),
                onDeleted: working
                    ? null
                    : () => setState(() => selectedNodes.remove(n)),
              ),
            OutlinedButton.icon(
              onPressed: working || nodes.isEmpty ? null : choose,
              icon: const Icon(Icons.add),
              label: Text('选择节点 ${selectedNodes.length}/3'),
            ),
          ],
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: exit,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('同时查询出口 IP 和地区', style: TextStyle(fontSize: 14)),
          subtitle: const Text('需要访问 Cloudflare。默认关闭。', style: compact),
          onChanged: working ? null : (v) => setState(() => exit = v == true),
        ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: working ? null : () => run('site'),
              child: Text(selectedNodes.length > 1 ? '比较站点访问' : '检测站点访问'),
            ),
            TextButton(
              onPressed: working ? null : () => run('connect'),
              child: const Text('仅测节点连通性'),
            ),
          ],
        ),
        space,
        const Text(
          '间隔至少 12 秒，每次仅测试一个网站和至多三个节点。连通性检测固定访问 www.gstatic.com。',
          style: compact,
        ),
      ]),
    ]);
  }

  List<Widget> results(Json data) {
    final dnsRows = (data['dns'] as List).cast<Json>();
    final rows = (data['results'] as List? ?? []).cast<Json>();
    return [
      box([
        Row(
          children: [
            Expanded(
              child: Text(
                data['domain'],
                style: const TextStyle(
                  color: mint,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            IconButton(
              onPressed: () => setState(() => report = null),
              tooltip: '清除结果',
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        for (final d in dnsRows) ...[
          Text(
            '${_resolverLabels[d['resolver']]}   ${d['ms']} ms',
            style: compact,
          ),
          SelectableText(
            d['issue'] ?? (d['addresses'] as List).join('  '),
            style: mono.copyWith(color: d['issue'] == null ? white : red),
          ),
          space,
        ],
        if (dnsRows.length == 2)
          const Text('不同解析器可能因缓存、CDN 或系统 VPN 得到不同地址。', style: compact),
      ]),
      for (final r in rows)
        box([
          Text(r['node'], style: const TextStyle(fontWeight: FontWeight.w600)),
          space,
          if (r['issue'] != null)
            Text(r['issue'], style: const TextStyle(color: red))
          else
            Text(
              'HTTP ${r['code']}  ·  ${r['total']} ms',
              style: TextStyle(color: r['code'] >= 400 ? red : mint),
            ),
          for (final phase in const {
            'connect': '节点与 TCP',
            'tls': 'TLS 握手',
            'first': '请求至首字节',
          }.entries)
            datum(
              phase.value,
              r[phase.key] == null ? '未完成' : '${r[phase.key]} ms',
            ),
          if (r['ip'] != null)
            datum('出口地址', '${r['ip']}  ${r['region'] ?? ''}'),
          if (r['exitIssue'] != null) datum('出口查询', r['exitIssue'], color: red),
        ]),
      if (rows.isNotEmpty)
        const Padding(
          padding: EdgeInsets.only(bottom: 16),
          child: Text(
            '总耗时从连接开始计算，不含 DNS。HTTP 错误码代表网站已响应，部分站点不接受 HEAD 请求。',
            style: compact,
          ),
        ),
    ];
  }
}
