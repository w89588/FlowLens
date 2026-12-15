part of 'main.dart';

class _LiveSummary {
  Json? data;
  final upload = <double>[], download = <double>[];
  DateTime? last;
  bool stale = false;
  int port = 0;
  Future<Json> fetch(Gateway gateway) async {
    try {
      final result = await gateway
          .read('/flowlens/dashboard')
          .timeout(const Duration(seconds: 2));
      if (result is Json && result.containsKey('uptime')) return result;
    } catch (_) {
      // Preserve the last sample, never infer traffic from a failed read.
    }
    return {};
  }

  void observe(Json status, Json? snapshot) {
    final now = DateTime.now();
    final nextPort = status['port'] as int? ?? 0;
    if (nextPort != port) {
      data = null;
      stale = false;
    }
    if (nextPort != port ||
        last != null && now.difference(last!).inSeconds > 5) {
      upload.clear();
      download.clear();
      last = null;
    }
    port = nextPort;
    if (port != 0 &&
        (last == null || now.difference(last!).inMilliseconds >= 950)) {
      last = now;
      void append(List<double> samples, String key) {
        final speed = (status[key] as num?)?.toDouble() ?? 0;
        samples.add(speed.isFinite && speed > 0 ? speed : 0);
        if (samples.length > 40) samples.removeAt(0);
      }

      append(upload, 'upload');
      append(download, 'download');
    }
    if (snapshot != null) {
      stale = snapshot.isEmpty;
      if (!stale) data = snapshot;
    }
  }
}

String _elapsed(int seconds) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(seconds ~/ 3600)}:${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}';
}

String _metric(num value, {bool perSecond = false}) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var i = 0;
  while (value >= 1024 && i < units.length - 1) {
    value /= 1024;
    i++;
  }
  return '${value.toStringAsFixed(i == 0 || value >= 100 ? 0 : 1)} ${units[i]}${perSecond ? "/s" : ""}';
}

extension _Dashboard on _Desk {
  _Palette get colors => context.fl;

  Widget overviewHeader() {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        mobile ? 4 : 24,
        mobile ? 6 : 14,
        mobile ? 6 : 20,
        mobile ? 8 : 14,
      ),
      child: Row(
        children: [
          if (mobile)
            IconButton(
              tooltip: '打开导航',
              onPressed: () => scaffold.currentState?.openDrawer(),
              icon: const Icon(Icons.menu),
            ),
          Expanded(
            child: Text(
              '仪表盘',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: mobile ? 21 : 25,
                fontWeight: FontWeight.w700,
                letterSpacing: .2,
                color: colors.text,
              ),
            ),
          ),
          if (Gateway.desktop && !mobile && scale < 1.35)
            TextButton.icon(
              onPressed: working ? null : () => quickActions(),
              icon: const Icon(Icons.bolt_rounded, size: 19),
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('快捷操作'),
                  gap,
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: colors.border),
                    ),
                    child: Text('Ctrl K', style: colors.compact),
                  ),
                ],
              ),
              style: TextButton.styleFrom(foregroundColor: colors.muted),
            )
          else if (scale < 1.55)
            IconButton(
              tooltip: '快捷操作',
              onPressed: working ? null : () => quickActions(),
              icon: const Icon(Icons.bolt_outlined),
            ),
          IconButton(
            tooltip: '打开抓包工作台',
            onPressed: openCapture,
            icon: Icon(
              Icons.radar_rounded,
              color: capture == 'off' ? colors.text : colors.danger,
            ),
          ),
          themeMenu(),
        ],
      ),
    );
  }

  Widget dashboard() => LayoutBuilder(
    builder: (context, box) {
      final width = box.maxWidth;
      final margin = width >= 900
          ? 24.0
          : width < 500
          ? 14.0
          : 18.0;
      final spacing = width < 520 ? 12.0 : 16.0;
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final area = math.min(width - margin * 2, 1480.0);
      final large = scale > 1.32;
      final four = area >= 860 && area >= 810 * scale && !large;
      final one = area < 316 || large || (scale > 1.12 && area < 390);
      final narrow = area < 500;
      final summary = liveSummary.data ?? const <String, dynamic>{};
      final half = (area - spacing) / 2;
      final panelWidth = four ? half : area;
      final cellWidth = one ? area : (panelWidth - spacing) / 2;
      final chunk = SizedBox(height: spacing);
      Widget split(
        Widget a,
        Widget b, {
        int left = 1,
        int right = 1,
        bool stack = false,
      }) {
        if (stack) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [a, chunk, b],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: left, child: a),
              SizedBox(width: spacing),
              Expanded(flex: right, child: b),
            ],
          ),
        );
      }

      final speeds = split(
        _speed(true, summary, cellWidth),
        _speed(false, summary, cellWidth),
        stack: one,
      );
      final entries = Gateway.windows
          ? split(_entry(false, cellWidth), _entry(true, cellWidth), stack: one)
          : _entry(true, cellWidth);
      final local = split(_localIP(summary), _profile(summary), stack: one);
      final resources = split(
        _connections(summary),
        _memory(summary),
        stack: one,
      );
      return SingleChildScrollView(
        key: const PageStorageKey('overview'),
        padding: EdgeInsets.fromLTRB(margin, 0, margin, margin),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: area),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (liveSummary.stale) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '概览数据暂未刷新',
                          style: colors.compact.copyWith(color: colors.warning),
                        ),
                      ),
                      TextButton(
                        onPressed: working ? null : () => refresh(force: true),
                        child: const Text('刷新概览'),
                      ),
                    ],
                  ),
                ],
                split(_proxyStatus(summary, panelWidth), speeds, stack: !four),
                chunk,
                split(
                  _outbound(),
                  entries,
                  stack: !four && (Gateway.windows || narrow || large),
                ),
                chunk,
                split(local, resources, stack: !four),
                chunk,
                split(
                  _recent(summary, four ? (area - spacing) * .6 : area),
                  _strategies(summary),
                  stack: !four,
                  left: 3,
                  right: 2,
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _surface(
    Widget child, {
    VoidCallback? tap,
    EdgeInsetsGeometry? padding,
    Color? color,
  }) {
    final radius = BorderRadius.circular(19);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: colors.shadow,
            offset: const Offset(0, 4),
            blurRadius: 12,
          ),
        ],
      ),
      child: Material(
        color: color ?? colors.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: colors.border.withValues(alpha: .74)),
        ),
        child: InkWell(
          onTap: tap,
          borderRadius: radius,
          child: Padding(
            padding: padding ?? EdgeInsets.all(mobile ? 14 : 18),
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _label(
    IconData icon,
    String text, {
    Color? accent,
    bool more = false,
    Widget? trailing,
  }) {
    final color = accent ?? colors.muted;
    return Row(
      children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              color: colors.muted,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        ?trailing,
        if (more)
          Icon(Icons.chevron_right_rounded, color: colors.muted, size: 18),
      ],
    );
  }

  Widget _fit(
    String value, {
    double size = 22,
    Color? color,
    FontWeight weight = FontWeight.w600,
  }) {
    return Align(
      alignment: Alignment.centerLeft,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          value,
          maxLines: 1,
          style: TextStyle(
            color: color ?? colors.text,
            fontSize: size,
            fontWeight: weight,
            fontFeatures: const [FontFeature.tabularFigures()],
            height: 1.2,
          ),
        ),
      ),
    );
  }

  Widget _proxyStatus(Json summary, double width) {
    final entry = entryLabel;
    final title = running ? '代理运行中' : '代理已停止';
    final active = running ? colors.online : colors.muted;
    final dark = colors.dark;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final compact = width < 390;
    final size = compact ? 74.0 : 88.0;
    final scaled = scale > 1.3 || width < 300;
    return _surface(
      Stack(
        alignment: Alignment.centerRight,
        children: [
          Positioned.fill(
            child: ExcludeSemantics(
              child: CustomPaint(painter: _Ripples(colors, compact)),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? 16 : 22,
              18,
              compact ? 14 : 26,
              15,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 9,
                            height: 9,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: active,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              title,
                              style: TextStyle(
                                color: active,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _fit(
                        !running
                            ? '准备连接'
                            : summary['uptime'] == null
                            ? '—'
                            : _elapsed(summary['uptime']),
                        size: compact ? 28 : 34,
                        weight: FontWeight.w700,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        running ? '本次运行时长' : '点击电源键启动代理',
                        style: colors.compact,
                      ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          TextButton(
                            onPressed: working ? null : networkEntry,
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                              ),
                              minimumSize: const Size(0, 32),
                              backgroundColor: colors.surface.withValues(
                                alpha: .78,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    entry,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                                const Icon(Icons.expand_more_rounded, size: 17),
                              ],
                            ),
                          ),
                          if (!scaled)
                            if (running)
                              _copyPort()
                            else
                              Text('端口 $port', style: colors.compact),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Semantics(
                  button: true,
                  label: running ? '停止代理' : '启动代理',
                  child: Tooltip(
                    message: running ? '停止代理' : '启动代理',
                    excludeFromSemantics: true,
                    child: Container(
                      width: size,
                      height: size,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: colors.power.withValues(
                              alpha: dark ? .35 : .24,
                            ),
                            blurRadius: 20,
                            offset: const Offset(0, 7),
                          ),
                        ],
                      ),
                      child: Material(
                        shape: const CircleBorder(),
                        color: colors.power,
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: working ? null : startStop,
                          child: Icon(
                            running
                                ? Icons.pause_rounded
                                : Icons.power_settings_new_rounded,
                            color: Colors.white,
                            size: compact ? 36 : 42,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: compact ? 6 : 14),
              ],
            ),
          ),
        ],
      ),
      padding: EdgeInsets.zero,
      color: colors.statusSurface,
    );
  }

  Widget _speed(bool up, Json data, double width) {
    final samples = up ? liveSummary.upload : liveSummary.download;
    final color = up ? colors.teal : colors.blue;
    final peak = samples.fold<double>(0, math.max);
    final speed = running
        ? (status[up ? 'upload' : 'download'] as num? ?? 0)
        : 0;
    final value = _metric(speed, perSecond: true).split(' ');
    final total = data[up ? 'uploadTotal' : 'downloadTotal'];
    final small = width < 206;
    final pad = small ? 13.0 : 18.0;
    final maxLabel = '峰值 ${_metric(peak, perSecond: true)}';
    return _surface(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(pad, small ? 13 : 18, pad, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _label(
                  up
                      ? Icons.arrow_upward_rounded
                      : Icons.arrow_downward_rounded,
                  up ? '上传' : '下载',
                  accent: up ? colors.secondary : colors.primary,
                  trailing:
                      small || MediaQuery.textScalerOf(context).scale(12) > 14
                      ? null
                      : Text(maxLabel, style: colors.compact),
                ),
                SizedBox(height: small ? 8 : 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          value.first,
                          style: TextStyle(
                            color: colors.text,
                            fontSize: small ? 25 : 32,
                            fontWeight: FontWeight.w700,
                            height: 1.16,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      value.last,
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.muted,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '累计 ${total == null ? "—" : _metric(total)}',
                  style: colors.compact,
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: small ? 46 : 70,
            child: Tooltip(
              message: '近 40 次采样 · $maxLabel\n累计自内核启动起计算',
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _Spark(List.of(samples), color, colors.border),
                ),
              ),
            ),
          ),
        ],
      ),
      tap: () => selectPage(trafficStatsPage),
      padding: EdgeInsets.zero,
    );
  }

  Widget _outbound() {
    final mode = status['mode']?.toString().toLowerCase() ?? 'rule';
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final compact = scale > 1.22;
    return _surface(
      Row(
        children: [
          if (!compact && !mobile) ...[
            const SizedBox(width: 6),
            Icon(Icons.alt_route_rounded, size: 19, color: colors.muted),
            const SizedBox(width: 7),
            Text(
              '分流',
              style: TextStyle(
                fontSize: 14,
                color: colors.muted,
                fontWeight: FontWeight.w500,
              ),
            ),
            gap,
          ],
          for (final option in const [
            ('rule', '规则', Icons.rule_rounded),
            ('global', '全局', Icons.language_rounded),
            ('direct', '直连', Icons.near_me_outlined),
          ])
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Semantics(
                  selected: mode == option.$1,
                  button: true,
                  child: Material(
                    borderRadius: BorderRadius.circular(13),
                    color: mode == option.$1 ? colors.power : colors.canvas,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(13),
                      onTap: working || mode == option.$1
                          ? null
                          : () async {
                              if (mihomoDraft.dirty) {
                                notify('请先处理 Mihomo 配置中的未应用草稿。');
                                return;
                              }
                              await command('/flowlens/mode', {
                                'mode': option.$1,
                              });
                            },
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (!compact) ...[
                              Icon(
                                option.$3,
                                size: 17,
                                color: mode == option.$1
                                    ? Colors.white
                                    : colors.muted,
                              ),
                              const SizedBox(width: 5),
                            ],
                            Flexible(
                              child: Text(
                                option.$2,
                                style: TextStyle(
                                  color: mode == option.$1
                                      ? Colors.white
                                      : colors.text,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 9),
    );
  }

  Widget _entry(bool tun, double width) {
    final enabled = status[tun ? 'tun' : 'system'] == true;
    final title = tun ? '虚拟网卡' : '系统代理';
    final caption = tun ? 'TUN' : '端口 $actualPort';
    final small = width < 212;
    return _surface(
      Row(
        children: [
          if (!small) ...[
            _stamp(tun ? Icons.shield_outlined : Icons.lan_outlined, enabled),
            gap,
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                Text(caption, style: colors.compact),
              ],
            ),
          ),
          Semantics(
            label: title,
            child: Switch(
              key: ValueKey(tun ? 'entry-tun' : 'entry-system'),
              value: enabled,
              onChanged: working
                  ? null
                  : (v) => changeEntry(tun ? 'tun' : 'system', v),
            ),
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
    );
  }

  Widget _stamp(IconData icon, bool highlight) => Container(
    width: 36,
    height: 36,
    decoration: BoxDecoration(
      color: highlight ? colors.accentFill : colors.canvas,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Icon(
      icon,
      color: highlight ? colors.primary : colors.muted,
      size: 20,
    ),
  );

  Future<void> copyProxyAddress({String? lanIP}) async {
    if (remote || !running || working) return;
    if (lanIP != null &&
        (!lan || liveSummary.stale || liveSummary.data?['lanIP'] != lanIP)) {
      notify('局域网地址已变化，请刷新仪表盘后重试');
      return;
    }
    final address = '${lanIP ?? '127.0.0.1'}:$actualPort';
    try {
      await Clipboard.setData(ClipboardData(text: address));
      if (mounted) notify('已复制代理地址 $address');
    } on PlatformException {
      if (mounted) notify('无法写入剪贴板，请稍后重试');
    }
  }

  Widget _copyPort({String? lanIP}) => Tooltip(
    message: lanIP == null ? '复制本机代理地址' : '复制局域网代理地址',
    child: InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: working ? null : () => copyProxyAddress(lanIP: lanIP),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('端口 $actualPort', style: colors.compact),
              const SizedBox(width: 4),
              Icon(Icons.copy_rounded, size: 13, color: colors.muted),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _localIP(Json summary) {
    final ip = (summary['lanIP'] ?? '').toString();
    return _surface(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(
            Icons.devices_outlined,
            '内网 IP',
            trailing: ip.isEmpty
                ? null
                : Icon(Icons.copy_rounded, size: 16, color: colors.muted),
          ),
          const SizedBox(height: 11),
          _fit(ip.isEmpty ? '暂无地址' : ip, size: 20),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('局域网代理', style: colors.compact),
                    if (running && lan && ip.isNotEmpty && !liveSummary.stale)
                      _copyPort(lanIP: ip),
                  ],
                ),
              ),
              Semantics(
                label: '允许局域网连接',
                child: Switch(
                  key: const ValueKey('entry-lan'),
                  value: lan,
                  onChanged: working ? null : changeLan,
                ),
              ),
            ],
          ),
        ],
      ),
      tap: ip.isEmpty || liveSummary.stale
          ? null
          : () async {
              await Clipboard.setData(ClipboardData(text: ip));
              if (mounted) notify('已复制内网 IP');
            },
    );
  }

  Widget _profile(Json data) {
    final name = _nodeDisplayName(data['profile'] as String? ?? '');
    return _surface(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(Icons.description_outlined, '当前配置', more: true),
          const SizedBox(height: 11),
          Text(
            name.isEmpty ? '配置库' : name,
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 18,
              height: 1.3,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              for (final item in const [
                ('groupCount', '策略组'),
                ('nodeCount', '节点'),
                ('ruleCount', '规则'),
              ])
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fit('${data[item.$1] ?? "—"}', size: 15),
                      Text(
                        item.$2,
                        style: colors.compact.copyWith(fontSize: 11),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
      tap: () => selectPage(2),
    );
  }

  Widget _connections(Json data) {
    final count = data['connections'];
    final cap = capture != 'off';
    return _surface(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(Icons.swap_horiz_rounded, '实时连接', more: true),
          const SizedBox(height: 11),
          _fit('${count ?? "—"}', size: 25),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Icon(
                Icons.circle,
                size: 8,
                color: cap ? colors.online : colors.muted,
              ),
              Text(cap ? '正在抓包' : '抓包未开启', style: colors.compact),
            ],
          ),
        ],
      ),
      tap: openCapture,
    );
  }

  Widget _memory(Json data) {
    final bytes = (data['memory'] as num?) ?? 0;
    return _surface(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(Icons.memory_rounded, '内核内存', more: true),
          const SizedBox(height: 11),
          _fit(bytes == 0 ? '—' : _metric(bytes), size: 23),
          const SizedBox(height: 14),
          Text(
            'FlowLens  ·  ${status["version"] == null ? "本机" : "v${status["version"]}"}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: colors.compact,
          ),
        ],
      ),
      tap: () => selectPage(networkHealthPage),
    );
  }

  Widget _blockTitle(String title, String link, VoidCallback tap) => Row(
    children: [
      Expanded(
        child: Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
        ),
      ),
      TextButton(
        onPressed: tap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(link, style: const TextStyle(fontSize: 13)),
            const Icon(Icons.chevron_right_rounded, size: 17),
          ],
        ),
      ),
    ],
  );

  Future<void> _connectionDetails(Json item) async {
    final chain = _strings(item['chain']).map(_nodeDisplayName).toList();
    final moment = DateTime.fromMillisecondsSinceEpoch(
      item['time'] as int? ?? 0,
    );
    final details = [
      ('目标', item['host'] as String? ?? ''),
      ('应用', item['process'] as String? ?? ''),
      ('入站类型', item['inbound'] as String? ?? ''),
      ('传输协议', item['network'] as String? ?? ''),
      ('命中规则', item['rule'] as String? ?? ''),
      ('出口', chain.firstOrNull ?? ''),
      if (chain.length > 1) ('策略路径', chain.reversed.join(' → ')),
      ('流量', _metric(item['bytes'] ?? 0)),
      ('开始时间', moment.toString().split('.').first),
    ];
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('连接详情'),
        scrollable: true,
        content: SizedBox(
          width: 410,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (name, value) in details)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 84,
                        child: Text(name, style: c.fl.compact),
                      ),
                      Expanded(
                        child: SelectableText(
                          value.isEmpty ? '—' : value,
                          style: const TextStyle(fontSize: 14),
                        ),
                      ),
                    ],
                  ),
                ),
              space,
              Text(
                '入站类型来自内核。HTTP、HTTPS 和 SOCKS 连接可能来自系统代理，也可能由应用手动指定端口。',
                style: c.fl.compact,
              ),
            ],
          ),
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

  Widget _recent(Json summary, double width) {
    final records = _maps(summary['recent']).take(5).toList();
    final small =
        width < 480 || MediaQuery.textScalerOf(context).scale(14) > 17;
    final showTime = !small && width >= 620;
    Widget cell(
      String value,
      int flex, {
      bool hint = false,
      bool align = false,
      String? tooltip,
    }) => Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.only(right: 7),
        child: Tooltip(
          message: tooltip ?? value,
          child: Text(
            value,
            textAlign: align ? TextAlign.end : TextAlign.start,
            overflow: TextOverflow.ellipsis,
            maxLines: 1,
            style: TextStyle(
              fontSize: hint ? 12 : 13,
              color: hint ? colors.muted : colors.text,
            ),
          ),
        ),
      ),
    );
    Widget row(Json item) {
      final chain = _strings(item['chain']);
      final rule = (item['rule'] as String?) ?? '';
      final shortRule = switch (rule.split(' ').first.toLowerCase()) {
        'domainsuffix' || 'domain-suffix' => '域名后缀',
        'domainkeyword' || 'domain-keyword' => '域名关键词',
        'ruleset' || 'rule-set' => '规则集',
        'domain' => '完整域名',
        'match' => '兜底',
        _ => rule.isEmpty ? '—' : rule,
      };
      final route = chain.isEmpty ? '—' : _nodeDisplayName(chain.first);
      final host = (item['host'] as String?) ?? '';
      final moment = DateTime.fromMillisecondsSinceEpoch(
        (item['time'] as int?) ?? 0,
      );
      final time = moment.toString().substring(11, 19);
      final inbound = item['inbound'] as String? ?? '';
      final network = item['network'] as String? ?? '';
      final inboundDetail = [
        inbound,
        network,
      ].where((s) => s.isNotEmpty).join(' · ');
      final target = host.isEmpty ? '—' : host;
      return InkWell(
        onTap: () => _connectionDetails(item),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 8),
          child: Row(
            children: [
              if (showTime) cell(time, 18, hint: true),
              if (!small)
                cell(
                  inbound.isEmpty ? '—' : inbound,
                  17,
                  tooltip: inboundDetail.isEmpty ? null : inboundDetail,
                ),
              if (small)
                Expanded(
                  flex: 42,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 7),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          target,
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                          style: const TextStyle(fontSize: 13),
                        ),
                        if (inbound.isNotEmpty)
                          Text(
                            inboundDetail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: colors.compact,
                          ),
                      ],
                    ),
                  ),
                )
              else
                cell(target, 32),
              if (!small)
                cell(shortRule, 18, tooltip: rule.isEmpty ? null : rule),
              cell(route, small ? 27 : 22),
              cell(_metric(item['bytes'] ?? 0), small ? 24 : 17, align: true),
            ],
          ),
        ),
      );
    }

    return _surface(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _blockTitle('最近连接', '抓包工作台', openCapture),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
            decoration: BoxDecoration(
              color: colors.canvas,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: [
                if (showTime) cell('时间', 18, hint: true),
                if (!small) cell('入口', 17, hint: true),
                cell('目标', small ? 42 : 32, hint: true),
                if (!small) cell('规则', 18, hint: true),
                cell('出口', small ? 27 : 22, hint: true),
                cell('流量', small ? 24 : 17, hint: true, align: true),
              ],
            ),
          ),
          if (records.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 28, 4, 30),
              child: Column(
                children: [
                  Icon(Icons.swap_horiz_rounded, color: colors.muted, size: 30),
                  space,
                  Text(
                    running ? '等待新的代理连接' : '启动代理后，这里会显示最近的连接',
                    textAlign: TextAlign.center,
                    style: colors.compact,
                  ),
                ],
              ),
            )
          else
            for (int i = 0; i < records.length; i++) ...[
              if (i > 0) divider,
              row(records[i]),
            ],
        ],
      ),
      padding: const EdgeInsets.fromLTRB(17, 6, 12, 12),
    );
  }

  Widget _strategies(Json summary) {
    final groups = _maps(summary['groups']).take(3);
    return _surface(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _blockTitle('策略组', '代理节点', () => selectPage(1)),
          if (groups.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Column(
                children: [
                  Icon(Icons.hub_outlined, size: 28, color: colors.muted),
                  space,
                  Text('当前配置没有策略组', style: colors.compact),
                  space,
                  OutlinedButton(
                    onPressed: () => selectPage(2),
                    child: const Text('前往配置'),
                  ),
                ],
              ),
            ),
          for (final item in groups)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Material(
                color: colors.canvas,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  onTap: () => selectPage(1),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        _stamp(switch (item['type'].toString().toLowerCase()) {
                          'urltest' => Icons.speed_rounded,
                          'fallback' => Icons.shuffle_rounded,
                          'loadbalance' => Icons.balance_rounded,
                          _ => Icons.alt_route_rounded,
                        }, true),
                        gap,
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _nodeDisplayName(item['name'] ?? ''),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                _nodeDisplayName(
                                  item['now'] == ''
                                      ? '动态选择'
                                      : item['now'] ?? '—',
                                ),
                                style: colors.compact,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 17,
                          color: colors.muted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(17, 6, 12, 10),
    );
  }
}

class _Ripples extends CustomPainter {
  const _Ripples(this.palette, this.small);
  final _Palette palette;
  final bool small;
  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width - (small ? 57 : 84);
    final cy = size.height / 2;
    final center = Offset(cx, cy);
    final radius = small ? 37.0 : 44.0;
    final blue = palette.blue;
    final waves = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    for (int j = 0; j < 6; j++) {
      final r = radius + 9 + j * 7.0;
      waves.color = blue.withValues(alpha: (6 - j) * .020);
      canvas.drawCircle(center, r, waves);
    }
    waves.color = Colors.white;
    for (final d in [-1, 1]) {
      for (int j = 0; j < 11; j++) {
        final drift = (j - 5) * 3.35;
        final y = cy + drift;
        final edge = cx + d * (radius + 5);
        final length = d == 1
            ? size.width - edge
            : math.min(edge, size.width * .36);
        final path = Path()
          ..moveTo(edge, y)
          ..cubicTo(
            edge + d * length * .44,
            y - 63 * d + drift,
            edge + d * length * .62,
            cy - size.height * .26 + drift * 1.28,
            edge + d * length,
            cy + size.height * .15 + drift * 2,
          );
        waves.shader = LinearGradient(
          colors: d < 0
              ? [blue.withValues(alpha: 0), blue.withValues(alpha: .18)]
              : [blue.withValues(alpha: .16), blue.withValues(alpha: .04)],
        ).createShader(path.getBounds());
        canvas.drawPath(path, waves);
      }
    }
  }

  @override
  bool shouldRepaint(_Ripples old) =>
      palette != old.palette || small != old.small;
}

class _Spark extends CustomPainter {
  const _Spark(this.values, this.color, this.grid);
  final List<double> values;
  final Color color, grid;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final h = size.height - 10;
    final w = size.width;
    final axis = Paint()
      ..color = grid.withValues(alpha: .78)
      ..strokeWidth = 1;
    for (double x = 0; x < w; x += 8) {
      canvas.drawLine(Offset(x, h * .5), Offset(x + 3, h * .5), axis);
    }
    final max = values.fold<double>(1, math.max);
    final line = Path();
    final count = values.length;
    final dx = w / math.max(16, count - 1);
    Offset? previous;
    if (count < 2) {
      line.moveTo(0, h);
      line.lineTo(w, h);
    } else {
      for (int i = 0; i < count; i++) {
        final p = Offset(
          w - (count - 1 - i) * dx,
          h - math.min(1.0, values[i] / max) * (h - 5),
        );
        if (previous == null) {
          line.moveTo(p.dx, p.dy);
        } else {
          final mid = (previous.dx + p.dx) * .5;
          line.cubicTo(mid, previous.dy, mid, p.dy, p.dx, p.dy);
        }
        previous = p;
      }
    }
    final left = count < 2 ? 0.0 : w - (count - 1) * dx;
    final fill = Path.from(line)
      ..lineTo(w, size.height)
      ..lineTo(left, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: .22), color.withValues(alpha: .035)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = color.withValues(alpha: count < 2 ? .44 : 1)
        ..strokeWidth = 2.1
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(_Spark old) =>
      old.color != color || old.grid != grid || old.values != values;
}
