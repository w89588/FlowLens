part of 'main.dart';

extension _Navigation on _Desk {
  Future<void> toggleSidebar() async {
    final gateway = local;
    if (gateway == null || savingSidebar || mobile) return;
    final previous = sidebarCollapsed;
    update(() {
      sidebarRevision++;
      savingSidebar = true;
      sidebarCollapsed = !previous;
    });
    try {
      await gateway.post('/flowlens/sidebar', {
        'window': widget.captureOnly ? 'capture' : 'main',
        'collapsed': !previous,
      });
    } catch (_) {
      if (mounted) {
        update(() => sidebarCollapsed = previous);
        notify('侧栏设置未保存，请稍后重试。');
      }
    } finally {
      if (mounted) {
        // Ignore status reads started while the preference was being written.
        update(() {
          sidebarRevision++;
          savingSidebar = false;
        });
      }
    }
  }

  Widget nav() {
    final compact = !mobile && sidebarCollapsed;
    final captureWindow = widget.captureOnly;
    final groups = captureWindow
        ? [
            ('抓包', [0, if (!remote) httpsPage]),
            (
              '调试',
              [
                3,
                4,
                if (!remote) ...[5, networkHealthPage],
              ],
            ),
          ]
        : [
            if (!remote)
              (
                '网络',
                [
                  dashboardPage,
                  1,
                  2,
                  topologyPage,
                  trafficStatsPage,
                  nodeHealthPage,
                ],
              ),
            (
              '调试',
              [
                0,
                if (!remote) ...[httpsPage, networkHealthPage, 13],
              ],
            ),
            ('管理', [6, 7]),
          ];
    final toggle = IconButton(
      key: const ValueKey('toggle-sidebar'),
      tooltip: compact ? '展开侧栏' : '收起侧栏',
      onPressed: savingSidebar ? null : toggleSidebar,
      icon: Icon(
        compact
            ? Icons.keyboard_double_arrow_right_rounded
            : Icons.menu_open_rounded,
        size: 21,
        color: context.fl.muted,
      ),
    );
    final device = remote
        ? '远程手机'
        : kIsWeb
        ? '飞牛 NAS'
        : '本机';
    final deviceIcon = Icon(
      remote || Gateway.mobileHost
          ? Icons.smartphone
          : Icons.desktop_windows_outlined,
      color: context.fl.primary,
      size: 20,
    );
    final version = remote
        ? '加密连接'
        : (status['version'] == null
              ? (kIsWeb ? 'fnOS' : Platform.operatingSystem)
              : "v${status['version']}");
    return Material(
      color: context.fl.nav,
      child: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: 72,
              child: compact
                  ? Center(child: toggle)
                  : Padding(
                      padding: const EdgeInsets.only(left: 16, right: 6),
                      child: Row(
                        children: [
                          Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: context.fl.power,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              captureWindow
                                  ? Icons.radar_rounded
                                  : Icons.waves_rounded,
                              color: Colors.white,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  'FlowLens',
                                  style: TextStyle(
                                    color: context.fl.text,
                                    fontSize: 20,
                                    letterSpacing: -.65,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (!mobile) toggle,
                        ],
                      ),
                    ),
            ),
            Expanded(
              child: ListView(
                key: PageStorageKey(captureWindow ? 'capture-nav' : 'main-nav'),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                children: [
                  for (final group in groups) ...[
                    if (!compact)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(13, 10, 0, 6),
                        child: Text(group.$1, style: context.fl.compact),
                      )
                    else if (group != groups.first)
                      const Padding(
                        padding: EdgeInsets.all(8),
                        child: Divider(height: 1),
                      ),
                    for (final i in group.$2) navItem(i, compact),
                  ],
                ],
              ),
            ),
            divider,
            if (compact)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: IconButton(
                  tooltip: '$device · $version',
                  icon: deviceIcon,
                  onPressed: captureWindow ? null : () => selectPage(6),
                ),
              )
            else
              ListTile(
                leading: deviceIcon,
                title: Text(device, style: const TextStyle(fontSize: 13)),
                subtitle: Text(version, style: context.fl.compact),
                onTap: captureWindow ? null : () => selectPage(6),
              ),
          ],
        ),
      ),
    );
  }

  Widget navItem(int i, bool compact) {
    final selected = i == page;
    final color = selected ? context.fl.primary : context.fl.muted;
    final label = widget.captureOnly && i == 0 ? '流量会话' : pages[i];
    final indicator = switch (i) {
      2 when !remote && status['subscriptionNotice'] != null =>
        Icons.notifications_active_outlined,
      7 when !remote && availableVersion.isNotEmpty => Icons.system_update_alt,
      0 when !widget.captureOnly => Icons.open_in_new,
      httpsPage when !remote && status['https']?['enabled'] == true =>
        Icons.circle,
      4 when paused.isNotEmpty => Icons.circle,
      _ => null,
    };
    final icon = Icon(icons[i], size: compact ? 22 : 19, color: color);
    final item = Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? context.fl.accentFill : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          key: ValueKey('nav-$i'),
          onTap: () {
            if (scaffold.currentState?.isDrawerOpen == true) {
              scaffold.currentState?.closeDrawer();
            }
            selectPage(i);
          },
          borderRadius: BorderRadius.circular(9),
          child: compact
              ? SizedBox(
                  height: 44,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      icon,
                      if (indicator != null && i != 0)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Icon(
                            Icons.circle,
                            size: 7,
                            color: i == 4
                                ? context.fl.danger
                                : context.fl.primary,
                          ),
                        ),
                    ],
                  ),
                )
              : Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: mobile ? 14 : 11,
                  ),
                  child: Row(
                    children: [
                      icon,
                      gap,
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: selected ? color : context.fl.text,
                          ),
                        ),
                      ),
                      if (indicator != null)
                        Icon(
                          indicator,
                          size: indicator == Icons.circle ? 8 : 15,
                          color: i == 4
                              ? context.fl.danger
                              : i == 2
                              ? context.fl.warning
                              : i == 0 ||
                                    i == httpsPage &&
                                        (capture == 'off' || !running)
                              ? context.fl.muted
                              : context.fl.primary,
                        ),
                    ],
                  ),
                ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: compact ? Tooltip(message: label, child: item) : item,
    );
  }
}
