part of 'main.dart';

extension _Devices on _Desk {
  Widget devices() => pageBody([
    heading(remote ? '已连接手机' : '本地设备联动'),
    if (remote)
      box([
        Text(device!.base.host, style: mono),
        space,
        const Text('正在查看手机上的流量。调试规则、重发和断点都在手机上执行。'),
        space,
        FilledButton(onPressed: disconnect, child: const Text('断开并返回本机')),
      ])
    else if (Gateway.desktop) ...[
      box([
        heading('同一局域网'),
        Text(
          kIsWeb
              ? '在 NAS 上生成二维码，在同一局域网内用手机 FlowLens 扫码，两分钟内有效。'
              : '在电脑上生成二维码，打开手机的 FlowLens 设备联动页扫码。二维码两分钟内有效。',
          style: context.fl.compact,
        ),
        space,
        FilledButton.icon(
          onPressed: invite,
          icon: const Icon(Icons.qr_code),
          label: const Text('生成配对二维码'),
        ),
      ]),
      box([
        heading('USB 调试'),
        Text(
          kIsWeb
              ? '将手机用 USB 接入 NAS，开启 USB 调试并授权。飞牛需已安装 ADB 或 HDC，应用用户需有设备访问权限。'
              : '打开手机系统的 USB 调试并授权此电脑，再在手机的 FlowLens 中开启 USB 联动。电脑会自动查找 ADB 或 HDC，也可以手动选择。',
          style: context.fl.compact,
        ),
        space,
        Wrap(
          spacing: 10,
          runSpacing: 6,
          children: [
            OutlinedButton.icon(
              onPressed: () => connectUSB(),
              icon: const Icon(Icons.usb),
              label: const Text('Android 配对'),
            ),
            OutlinedButton.icon(
              onPressed: () => connectUSB(harmony: true),
              icon: const Icon(Icons.usb),
              label: const Text('HarmonyOS 配对'),
            ),
          ],
        ),
      ]),
    ] else ...[
      box([
        heading('连接电脑'),
        Text(
          '电脑可查看本机调试数据、重发请求、编辑规则和处理断点。授权持续 30 分钟，可随时关闭。只连接自己的设备。',
          style: context.fl.compact,
        ),
        space,
        if (status['paired'] == true)
          FilledButton(
            onPressed: () => command('/flowlens/pair', {'enabled': false}),
            child: const Text('关闭设备联动'),
          )
        else ...[
          FilledButton.icon(
            onPressed: scan,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('扫描电脑二维码'),
          ),
          space,
          OutlinedButton.icon(
            onPressed: makeUSB,
            icon: const Icon(Icons.usb),
            label: const Text('开启 USB 联动'),
          ),
        ],
      ]),
    ],
    Text('手机独立代理和记录流量。电脑只连接调试会话，手机证书、订阅和插件管理权限不共享。', style: context.fl.compact),
  ]);
  Future<void> pairDevice(Gateway other) async {
    try {
      await other.read('/flowlens/status');
    } catch (_) {
      other.close();
      rethrow;
    }
    if (!mounted) {
      other.close();
      return;
    }
    update(() {
      device = other;
      status = {};
      view = 1;
      stars.clear();
      nodes = {};
    });
    selectPage(0);
  }

  Future<String?> chooseAddress() async {
    final addresses = [
      if (kIsWeb || Gateway.mobileHost) ...[
        for (final ip in await local!.read('/flowlens/pair-addresses') as List)
          if (ip is String && privateIP(ip)) ('本机局域网', ip),
      ] else
        for (final i in await NetworkInterface.list(
          type: InternetAddressType.IPv4,
        ))
          for (final ip in i.addresses)
            if (privateIP(ip.address)) (i.name, ip.address),
    ];
    if (!mounted) return null;
    if (addresses.isEmpty) {
      notify('没有可用的局域网 IPv4 地址，请通过 Wi-Fi 或网线连接电脑所在的局域网。');
      return null;
    }
    if (addresses.length == 1) return addresses.first.$2;
    return showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('选择同一局域网的网卡'),
        children: [
          for (final a in addresses)
            ListTile(
              title: Text(a.$1),
              subtitle: Text(a.$2),
              onTap: () => Navigator.pop(c, a.$2),
            ),
        ],
      ),
    );
  }

  Future<void> invite() async {
    final addr = await chooseAddress();
    if (addr == null) return;
    await perform(() async {
      final info = await local!.post('/flowlens/pair', {
        'enabled': true,
        'lan': true,
        'mode': 'invite',
        'host': addr,
      });
      if (!mounted) return;
      try {
        final String? claim = await showDialog<String>(
          context: context,
          builder: (c) => _PairCode(gateway: local!, info: info),
        );
        if (claim != null) await pairDevice(Gateway.paired(claim));
      } finally {
        await local!.post('/flowlens/pair', {'enabled': false});
      }
    });
  }

  Future<void> scan() async {
    if (await Gateway.platform.invokeMethod('lan') != true) {
      notify('没有局域网权限');
      return;
    }
    if (!mounted) return;
    String? text;
    if (Gateway.harmony) {
      try {
        text = await Gateway.platform.invokeMethod<String>('scanQr');
      } on PlatformException {
        if (mounted) notify('未能扫码，请重试或使用 USB 配对。');
        return;
      }
    } else {
      bool done = false;
      text = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('扫描 FlowLens 二维码'),
          content: SizedBox(
            width: 300,
            height: 300,
            child: MobileScanner(
              onDetect: (event) {
                if (done || event.barcodes.isEmpty) return;
                final text = event.barcodes.first.rawValue;
                if (text == null || !text.startsWith('{')) return;
                done = true;
                Navigator.pop(c, text);
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
          ],
        ),
      );
    }
    final code = text;
    if (code == null || !mounted) return;
    await perform(() async {
      final pc = Gateway.paired(code);
      try {
        if (!privateIP(pc.base.host)) {
          throw const FormatException('请在电脑上选择局域网 IPv4 地址后重新生成二维码');
        }
        if (!await confirm(
          '连接 ${pc.base.host}',
          '允许这台电脑读取调试记录、断点改写和重发请求，持续 30 分钟。',
          '授权',
        )) {
          return;
        }
        final addr = await chooseAddress();
        if (addr == null) return;
        final info = await local!.post('/flowlens/pair', {
          'enabled': true,
          'lan': true,
          'host': addr,
        });
        try {
          await pc.post('/claim', info).timeout(const Duration(seconds: 10));
          notify('电脑已配对');
        } catch (error) {
          await local!.post('/flowlens/pair', {'enabled': false});
          if (error is HandshakeException) {
            throw Exception('电脑身份验证失败，请在自己的电脑上重新生成二维码。');
          }
          if (error is SocketException || error is TimeoutException) {
            throw Exception('无法连接电脑，请检查两端是否在同一局域网，电脑所选网卡和防火墙是否允许连接。');
          }
          if (error.toString().contains('HTTP 403')) {
            throw Exception('二维码已过期或已使用，请在电脑上重新生成。');
          }
          rethrow;
        }
      } finally {
        pc.close();
      }
    });
  }

  Future<void> makeUSB() async {
    if (!await confirm(
      '允许 USB 调试',
      '已授权的电脑可以查看本机调试会话、修改规则和重发请求。仅将配对码输入自己的电脑。',
      '开启',
    )) {
      return;
    }
    await perform(() async {
      final v = await local!.post('/flowlens/pair', {'enabled': true});
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('USB 配对码'),
          content: SelectableText(
            v['code'],
            style: mono.copyWith(color: context.fl.primary, fontSize: 24),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('完成'),
            ),
          ],
        ),
      );
    });
  }

  Future<void> connectUSB({bool harmony = false}) async {
    if (working) return;
    if (kIsWeb) {
      final values = await form(
        '使用 NAS 的 USB 连接',
        {'手机上的配对码': '', '设备序列号（可选）': ''},
        action: '配对',
        hint: '多台设备请填写目标序列号。断开时会移除本次转发。',
      );
      if (values == null || !mounted) return;
      await perform(() async {
        final info = await local!.post('/flowlens/usb', {
          'harmony': harmony,
          'serial': values['设备序列号（可选）'].trim(),
          'code': values['手机上的配对码'].trim(),
        });
        await pairDevice(Gateway.paired(jsonEncode(info)));
      });
      return;
    }
    final bridge = UsbBridge(harmony: harmony);
    final toolLabel = '${bridge.label} 路径';
    final detected = await bridge.locate(input: usbTools[bridge.tool] ?? '');
    if (!mounted) return;
    final v = await form(
      '使用 USB 连接',
      {'手机上的配对码': '', toolLabel: detected ?? '', '设备序列号（可选）': ''},
      action: '配对',
      hint: detected == null
          ? bridge.missing
          : '已找到 ${bridge.label}。请在手机上开启 USB 联动，多台设备同时连接时请填写目标序列号。',
      pickers: {
        toolLabel: () => Gateway.platform.invokeMethod<String>(
          harmony ? 'openHdc' : 'openAdb',
        ),
      },
    );
    if (v == null || !mounted) return;
    await perform(() async {
      final match = RegExp(r'^(\d{1,5})-(\d{8})$')
          .firstMatch(v['手机上的配对码'].trim());
      if (match == null) throw Exception('配对码格式不正确，请填写手机显示的完整配对码。');
      final port = int.parse(match[1]!);
      if (port < 1 || port > 65535) throw Exception('配对端口无效，请在手机重新生成配对码。');
      final path = await bridge.locate(input: v[toolLabel]);
      if (path == null) throw Exception(bridge.missing);
      usbTools[bridge.tool] = path;
      final link = await bridge.forward(path, v['设备序列号（可选）'].trim(), port);
      try {
        if (!mounted) return;
        await pairDevice(await Gateway.usb(link.port, match[2]!));
        if (mounted) usbForward = link;
      } on IOException {
        throw Exception('无法连接手机上的 FlowLens，请重新开启 USB 联动并使用新配对码。');
      } on TimeoutException {
        throw Exception('手机未响应，请检查 USB 连接并重新生成配对码。');
      } finally {
        if (usbForward != link) await link.close();
      }
    });
  }

  Future<void> removeUSB() async {
    final link = usbForward;
    usbForward = null;
    await link?.close();
  }

  void disconnect() {
    if (Gateway.desktop && widget.gateway == null) {
      unawaited(captureWindow.close());
    }
    device?.close();
    removeUSB();
    update(() {
      device = null;
      stars.clear();
      nodes = {};
      view = 0;
      status = {};
    });
    selectPage(dashboardPage);
  }
}

bool privateIP(String host) {
  if (host.contains(':') || !isCaptureIP(host)) return false;
  final v = Uri.parseIPv4Address(host);
  return v[0] == 10 ||
      v[0] == 172 && v[1] >= 16 && v[1] < 32 ||
      v[0] == 192 && v[1] == 168;
}

class _PairCode extends StatefulWidget {
  const _PairCode({required this.gateway, required this.info});
  final Gateway gateway;
  final Json info;
  @override
  State<_PairCode> createState() => _PairState();
}

class _PairState extends State<_PairCode> {
  Timer? t;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    t = Timer.periodic(const Duration(seconds: 1), (tick) async {
      if (!mounted || busy) return;
      busy = true;
      try {
        final claim = await widget.gateway.read('/flowlens/claim');
        if (!mounted) return;
        if (claim != null || tick.tick > 120) {
          Navigator.pop(context, claim == null ? null : jsonEncode(claim));
        }
      } finally {
        busy = false;
      }
    });
  }

  @override
  void dispose() {
    t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('用手机 FlowLens 扫码'),
    content: SizedBox(
      width: 300,
      height: 300,
      child: QrImageView(
        data: jsonEncode(widget.info),
        backgroundColor: Colors.white,
        size: 300,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
    ],
  );
}
