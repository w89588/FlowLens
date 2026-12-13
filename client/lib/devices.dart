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
          '在电脑上生成二维码，打开手机的 FlowLens 设备联动页扫码。二维码两分钟内有效。',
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
          '在手机端开启 USB 联动。Android 使用 ADB，HarmonyOS 使用 DevEco Studio 的 HDC。',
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
            onPressed: () => command('/procs/pair', {'enabled': false}),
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
      await other.read('/procs/status');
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
      if (Gateway.mobileHost) ...[
        for (final ip in await local!.read('/procs/pair-addresses') as List)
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
      final info = await local!.post('/procs/pair', {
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
        await local!.post('/procs/pair', {'enabled': false});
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
        final info = await local!.post('/procs/pair', {
          'enabled': true,
          'lan': true,
          'host': addr,
        });
        try {
          await pc.post('/claim', info).timeout(const Duration(seconds: 10));
          notify('电脑已配对');
        } catch (error) {
          await local!.post('/procs/pair', {'enabled': false});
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
      final v = await local!.post('/procs/pair', {'enabled': true});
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
    final tool = harmony ? 'hdc' : 'adb';
    final toolLabel = harmony ? 'HDC 路径' : 'ADB 路径';
    final v = await form(
      '使用 USB 连接',
      {
        '手机上的配对码': '',
        toolLabel: Platform.isLinux ? tool : '$tool.exe',
        '设备序列号（可选）': '',
      },
      action: '配对',
      hint: '如已连接多台设备，请填写目标序列号。',
    );
    if (v == null) return;
    await perform(() async {
      final match = RegExp(r'^(\d{1,5})-(\d{8})$')
          .firstMatch(v['手机上的配对码'].trim());
      if (match == null) throw Exception('配对码格式不正确');
      final port = int.parse(match[1]!);
      if (port < 1 || port > 65535) throw const FormatException('无效的配对端口');
      adbPath = v[toolLabel].trim();
      serial = v['设备序列号（可选）'].trim();
      usingHdc = harmony;
      if (harmony) {
        final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final localPort = socket.port;
        await socket.close();
        final result = await Process.run(adbPath!, [
          if (serial!.isNotEmpty) ...['-t', serial!],
          'fport',
          'tcp:$localPort',
          'tcp:$port',
        ]);
        if (result.exitCode != 0 ||
            !RegExp(
              r'^(?:Forwardport result:\s*OK|.*\bsuccess(?:fully)?\b.*)$',
              caseSensitive: false,
              multiLine: true,
            ).hasMatch(result.stdout.toString().trim())) {
          throw Exception('HDC 转发失败，请检查设备授权和目标连接标识。');
        }
        usb = localPort;
        hdcRemotePort = port;
      } else {
        final r = await Process.run(adbPath!, [
          if (serial!.isNotEmpty) ...['-s', serial!],
          'forward',
          'tcp:0',
          'tcp:$port',
        ]);
        if (r.exitCode != 0) throw Exception(r.stderr);
        usb = int.parse(r.stdout.trim());
      }
      try {
        await pairDevice(await Gateway.usb(usb!, match[2]!));
      } catch (_) {
        await removeUSB();
        rethrow;
      }
    });
  }

  Future<void> removeUSB() async {
    final p = usb;
    usb = null;
    if (p != null && adbPath != null) {
      try {
        await Process.run(adbPath!, [
          if (serial?.isNotEmpty == true) ...[usingHdc ? '-t' : '-s', serial!],
          if (usingHdc) ...[
            'fport',
            'rm',
            'tcp:$p',
            'tcp:$hdcRemotePort',
          ] else ...[
            'forward',
            '--remove',
            'tcp:$p',
          ],
        ]);
      } catch (_) {}
    }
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
  final ip = InternetAddress.tryParse(host);
  if (ip == null || ip.type != InternetAddressType.IPv4) return false;
  final v = ip.rawAddress;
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
        final claim = await widget.gateway.read('/procs/claim');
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
