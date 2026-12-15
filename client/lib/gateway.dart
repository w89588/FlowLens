import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import 'browser_stub.dart'
    if (dart.library.js_interop) 'browser_web.dart'
    as browser;

typedef Json = Map<String, dynamic>;

class ProfileDocument {
  const ProfileDocument._(this.name, this.format, this.source, this.size);
  static const maxSize = 8 * 1024 * 1024;
  final String name, format, source;
  final int size;

  static String _format(String name) {
    final match = RegExp(
      r'\.(yaml|yml|json)$',
      caseSensitive: false,
    ).firstMatch(name);
    if (match == null) {
      throw const FormatException('请选择 .yaml、.yml 或 .json 的 Mihomo 配置文件');
    }
    return match[1]!.toLowerCase() == 'json' ? 'json' : 'yaml';
  }

  factory ProfileDocument.decode(String name, Uint8List bytes) {
    final leaf = name.split(RegExp(r'[/\\]')).last;
    final type = _format(leaf);
    if (bytes.length > maxSize) throw const FormatException('配置文件超过 8 MiB');
    String text;
    try {
      // The strict UTF-8 decoder consumes an optional leading BOM.
      text = utf8.decode(bytes);
    } on FormatException {
      throw const FormatException('配置文件编码无效，请另存为 UTF-8 后重试');
    }
    if (text.trim().isEmpty) throw const FormatException('所选配置文件为空');
    if (RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f]').hasMatch(text)) {
      throw const FormatException('配置包含二进制或控制字符，请选择 UTF-8 文本文件');
    }
    return ProfileDocument._(leaf, type, text, bytes.length);
  }
}

class Gateway {
  Gateway(
    this.base,
    this.token, {
    this.pin = '',
    this.worker,
    this.legacyPeer = false,
  }) {
    if (kIsWeb) return;
    client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 6);
    if (pin.isNotEmpty) {
      client.badCertificateCallback = (cert, host, port) =>
          host == base.host &&
          port == base.port &&
          sha256.convert(cert.der).toString() == pin;
    }
  }
  final Uri base;
  final String token, pin;
  final Process? worker;
  final bool legacyPeer;

  // The phone advertises the route prefix with its pairing credentials.
  String _route(String path) => legacyPeer && path.startsWith('/flowlens/')
      ? path.replaceFirst('/flowlens/', '/procs/')
      : path;
  late final HttpClient client;
  bool get remote => pin.isNotEmpty;
  static bool get windows => !kIsWeb && Platform.isWindows;
  static bool get linux => kIsWeb || Platform.isLinux;
  static bool get android => !kIsWeb && Platform.isAndroid;
  bool get supportsMcp => (kIsWeb || Platform.isWindows) && !remote;
  static bool get harmony => !kIsWeb && Platform.operatingSystem == 'ohos';
  static bool get mobileHost => !kIsWeb && (Platform.isAndroid || harmony);
  bool get manualUpdates => kIsWeb || Platform.isLinux;
  static bool get desktop => kIsWeb || Platform.isWindows || Platform.isLinux;
  static const platform = MethodChannel('dev.flowlens/core');
  static Future<Gateway> start({
    Directory? executableDir,
    Directory? isolatedHome,
  }) async {
    if (kIsWeb) {
      final meta = jsonDecode(
        utf8.decode(await browser.request('/flowlens/host', 'GET', null, '')),
      );
      return Gateway(Uri.parse(meta['base']), '');
    }
    Process? worker;
    String info;
    if (desktop) {
      final exe = executableDir ?? File(Platform.resolvedExecutable).parent;
      final runtime = Platform.isWindows && executableDir == null
          ? await platform.invokeMethod<String>('runtimeDirectory')
          : null;
      final directory = runtime ?? exe.path;
      final core = File(
        Platform.isLinux
            ? '$directory/flowlens-core'
            : '$directory\\flowlens-core.exe',
      );
      if (!await core.exists()) {
        throw Exception('未找到 FlowLens 内核，请重新运行安装程序或完整解压便携包。');
      }
      worker = await Process.start(
        core.path,
        [],
        workingDirectory: directory,
        environment: isolatedHome == null
            ? null
            : {
                (Platform.isLinux ? 'XDG_CONFIG_HOME' : 'APPDATA'):
                    isolatedHome.path,
                if (Platform.isWindows) 'FLOWLENS_DATA_DIR': '',
              },
      );
      final ready = Completer<String>();
      final errors = StringBuffer();
      worker.stderr.transform(utf8.decoder).listen((s) {
        if (!ready.isCompleted && errors.length < 1500) errors.write(s);
      });
      worker.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              if (!ready.isCompleted && line.startsWith('FLOWLENS ')) {
                ready.complete(line.substring('FLOWLENS '.length));
              }
            },
            onDone: () {
              if (!ready.isCompleted) {
                ready.completeError(Exception('启动失败 $errors'));
              }
            },
          );
      try {
        info = await ready.future.timeout(const Duration(seconds: 60));
      } catch (_) {
        await worker.stdin.close();
        rethrow;
      }
    } else {
      info = (await platform.invokeMethod<String>('start'))!;
    }
    final data = jsonDecode(info);
    return Gateway(Uri.parse(data['base']), data['token'], worker: worker);
  }

  static Future<Gateway> usb(int usb, String code) async {
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..findProxy = ((_) => 'DIRECT')
      ..badCertificateCallback = (cert, host, port) =>
          host == '127.0.0.1' && port == usb;
    try {
      final req = await client.postUrl(Uri.https('127.0.0.1:$usb', '/usb'));
      req.followRedirects = false;
      // The peer version is unknown until this single-use exchange succeeds.
      req.headers.set('X-FlowLens-Pin', code);
      req.headers.set('X-Procs-Pin', code);
      final resp = await req.close().timeout(const Duration(seconds: 6));
      if (resp.statusCode != 200) throw Exception('配对失败，请在手机重新生成配对码');
      final info = jsonDecode(
        await utf8.decodeStream(resp.timeout(const Duration(seconds: 6))),
      )['data'];
      return Gateway.paired(jsonEncode(info), usbPort: usb);
    } finally {
      client.close(force: true);
    }
  }

  factory Gateway.paired(String text, {int? usbPort}) {
    final Json data = jsonDecode(text);
    var url = Uri.parse(data['base']);
    final String token = data['token'], hash = data['sha256'];
    if (url.scheme != 'https' ||
        url.path.isNotEmpty ||
        url.hasFragment ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        !url.hasPort ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(token)) {
      throw const FormatException('配对信息无效');
    }
    if (usbPort != null) url = url.replace(host: '127.0.0.1', port: usbPort);
    return Gateway(
      url,
      token,
      pin: hash,
      legacyPeer: data['api'] != 'flowlens',
    );
  }
  Stream<Json> liveEvents() async* {
    if (kIsWeb) {
      yield* browser.events(token);
      return;
    }
    final req = await client.getUrl(base.resolve(_route('/flowlens/changes')));
    req.followRedirects = false;
    req.headers.set('Authorization', 'Bearer $token');
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) {
      await res.drain();
      throw HttpException('订阅失败');
    }
    await for (final line
        in res
            .timeout(const Duration(seconds: 25))
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      yield jsonDecode(line) as Json;
    }
  }

  Future<Uint8List> bytes(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (kIsWeb) {
      return browser.request(
        _route(path),
        method,
        body == null
            ? null
            : body is Uint8List
            ? body
            : utf8.encode(jsonEncode(body)),
        token,
      );
    }
    final uri = base.resolve(_route(path));
    if (uri.origin != base.origin) throw const FormatException('地址无效');
    final call = await client.openUrl(method, uri);
    call.followRedirects = false;
    call.headers.set('Authorization', 'Bearer $token');
    if (body != null) {
      call.headers.contentType = ContentType.json;
      call.add(body is Uint8List ? body : utf8.encode(jsonEncode(body)));
    }
    final response = await call.close().timeout(
      Duration(
        seconds:
            (path == '/flowlens/tun-service' || path == '/flowlens/tun') &&
                method == 'POST'
            ? 150
            : 55,
      ),
    );
    final buf = BytesBuilder(copy: false);
    await for (final b in response.timeout(const Duration(seconds: 35))) {
      buf.add(b);
    }
    final out = buf.takeBytes();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final msg = utf8.decode(out, allowMalformed: true);
      if (msg.startsWith('{')) {
        throw Exception(jsonDecode(msg)['message'] ?? response.statusCode);
      }
      throw Exception('HTTP ${response.statusCode} $msg');
    }
    return out;
  }

  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    final raw = await bytes(path, method: method, body: body);
    if (raw.isEmpty) return null;
    final dynamic reply = jsonDecode(utf8.decode(raw));
    if (reply is Map) {
      if (reply['success'] == false) throw Exception(reply['message']);
      return reply['data'];
    }
    return reply;
  }

  Future<dynamic> post(String path, [Object? body = const {}]) =>
      read(path, method: 'POST', body: body);
  Future<List<Json>> list(String path) async =>
      ((await read(path)) as List? ?? []).cast<Json>();

  void _requireLocal() {
    if (remote ||
        !kIsWeb && (!base.isScheme('http') || base.host != '127.0.0.1')) {
      throw StateError('请在本机管理证书');
    }
  }

  Future<Json> caStatus() async {
    _requireLocal();
    final Json ca = await read('/flowlens/ca');
    if (mobileHost) {
      final trust = await platform.invokeMapMethod<String, dynamic>(
        'caStatus',
        {'der': base64Decode(ca['der']), if (harmony) 'sha256': ca['sha256']},
      );
      if (trust != null) ca.addAll(trust);
    }
    return ca;
  }

  Future<String> installCA(Json ca) async {
    _requireLocal();
    if (kIsWeb) {
      await save(har: false);
      return '已下载公开证书，请在测试设备上手动安装。';
    }
    if (mobileHost) {
      return await platform.invokeMethod<String>('installCA', {
            'der': base64Decode(ca['der']),
          }) ??
          '请在系统设置中完成安装，再返回检测。';
    }
    await post('/flowlens/ca/install', {'sha256': ca['sha256']});
    return '已提交安装请求，请核对本机信任状态。';
  }

  Future<Uint8List?> _readPem() async {
    _requireLocal();
    const limit = 2 * 1024 * 1024;
    if (kIsWeb) return (await browser.pick('.crt,.pem,.key', limit))?.bytes;
    const tooLarge = '单个 PEM 文件不能超过 2 MiB。';
    final Uint8List? data;
    if (desktop) {
      final path = await platform.invokeMethod<String>('openPem');
      if (path == null) return null;
      final file = File(path);
      if (await file.length() > limit) throw const FormatException(tooLarge);
      data = await file.readAsBytes();
    } else {
      final selected = await platform.invokeMethod<Uint8List>('openPem');
      data = selected == null ? null : Uint8List.fromList(selected);
    }
    if (data != null && data.length > limit) {
      data.fillRange(0, data.length, 0);
      throw const FormatException(tooLarge);
    }
    return data;
  }

  // The selected key never enters widget state, editable fields or messages.
  Future<bool> importServerCert(Future<bool> Function() confirmKey) async {
    final cert = await _readPem();
    if (cert == null) return false;
    try {
      final pem = utf8.decode(cert, allowMalformed: true);
      if (!pem.contains('-----BEGIN CERTIFICATE-----') ||
          pem.contains('PRIVATE KEY-----')) {
        throw const FormatException('请先选择仅包含证书链的 PEM 文件。');
      }
      if (!await confirmKey()) return false;
      final key = await _readPem();
      if (key == null) return false;
      try {
        final secret = utf8.decode(key, allowMalformed: true);
        if (!RegExp(r'-----BEGIN (?:RSA |EC )?PRIVATE KEY-----')
            .hasMatch(secret)) {
          throw const FormatException('请选择未加密的 PEM 格式测试私钥。');
        }
        await post('/api/server-certs', {'certPEM': pem, 'keyPEM': secret});
        return true;
      } finally {
        key.fillRange(0, key.length, 0);
      }
    } finally {
      cert.fillRange(0, cert.length, 0);
    }
  }

  Future<Json?> importArchive() async {
    if (remote) throw StateError('请在本机导入');
    final Uint8List? data;
    if (kIsWeb) {
      data = (await browser.pick('.har,.json', 20 << 20))?.bytes;
    } else if (desktop) {
      final path = await platform.invokeMethod<String>('openArchive');
      if (path == null) return null;
      final file = File(path);
      if (await file.length() > 20 * 1024 * 1024) {
        throw Exception('HAR 文件超过 20 MiB');
      }
      data = await file.readAsBytes();
    } else {
      data = await platform.invokeMethod<Uint8List>('openArchive');
    }
    if (data == null) return null;
    return await post('/api/import', data);
  }

  Future<String> save({required bool har, List<String>? sessionIds}) async {
    if (sessionIds != null &&
        (sessionIds.isEmpty || sessionIds.any((s) => s.trim().isEmpty))) {
      throw StateError('没有符合过滤策略的会话可导出');
    }
    if (!har) _requireLocal();
    final out = har
        ? await bytes(
            '/api/export',
            method: 'POST',
            body: {
              'format': 'har',
              'sessionIds': ?sessionIds,
              'includeRequestBody': true,
              'includeResponseBody': true,
              'sanitize': {'redact': true, 'omitClientInfo': true},
            },
          )
        : await bytes('/api/certificate/ca');
    final name =
        'FlowLens-${DateTime.now().millisecondsSinceEpoch}.${har ? 'har' : 'crt'}';
    return saveDownload(name, out);
  }

  // There is deliberately no path argument. Desktop hosts supply only the
  // interactive picker's result and Android supplies one granted document.
  Future<ProfileDocument?> pickProfile() async {
    if (remote ||
        !kIsWeb && (!base.isScheme('http') || base.host != '127.0.0.1')) {
      throw StateError('请在本机导入配置文件');
    }
    try {
      if (kIsWeb) {
        final file = await browser.pick(
          '.yaml,.yml,.json',
          ProfileDocument.maxSize,
        );
        return file == null
            ? null
            : ProfileDocument.decode(file.name, file.bytes);
      }
      final selected = await platform.invokeMethod<Object>('openProfile');
      if (selected == null) return null;
      if (selected is Map &&
          selected['name'] is String &&
          selected['bytes'] is Uint8List) {
        // Android's method codec may expose read-only platform memory.
        // Never modify or retain that buffer, even on a decoding failure.
        return ProfileDocument.decode(selected['name'], selected['bytes']);
      } else if (desktop && selected is String) {
        final name = selected.split(RegExp(r'[/\\]')).last;
        ProfileDocument._format(name);
        final file = await File(selected).open();
        try {
          final length = await file.length();
          if (length > ProfileDocument.maxSize) {
            throw const FormatException('配置文件超过 8 MiB');
          }
          final bytes = await file.read(length + 1);
          try {
            if (bytes.length != length) {
              throw const FormatException('读取时文件发生变化，请重新选择');
            }
            return ProfileDocument.decode(name, bytes);
          } finally {
            bytes.fillRange(0, bytes.length, 0);
          }
        } finally {
          await file.close();
        }
      } else {
        throw const FormatException('系统未返回可读取的配置文件');
      }
    } on PlatformException catch (e) {
      throw FormatException(switch (e.code) {
        'profile-type' => '请选择 .yaml、.yml 或 .json 的 Mihomo 配置文件',
        'profile-size' => '配置文件超过 8 MiB',
        _ => '未能打开或读取所选文件，请重新选择',
      });
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('无法读取所选配置文件，请检查文件是否可用');
    }
  }

  Future<Uint8List?> openBackup() async {
    _requireLocal();
    if (kIsWeb) return (await browser.pick('', 64 << 20))?.bytes;
    if (mobileHost) {
      return platform.invokeMethod<Uint8List>('openBackup');
    }
    final path = await platform.invokeMethod<String>('openBackup');
    if (path == null) return null;
    final file = File(path);
    if (await file.length() > 64 * 1024 * 1024) {
      throw const FormatException('备份超过 64 MiB');
    }
    return file.readAsBytes();
  }

  Future<String> saveDownload(String name, Uint8List out) async {
    if (!RegExp(r'^[a-zA-Z0-9_.-]+$').hasMatch(name) || name.startsWith('.')) {
      throw const FormatException('文件名无效');
    }
    if (kIsWeb) {
      browser.download(name, out);
      return name;
    }
    if (mobileHost) {
      return (await platform.invokeMethod<String>('save', {
        'name': name,
        'data': out,
      }))!;
    }
    if (Platform.isLinux) {
      final path = await platform.invokeMethod<String>('saveDownload', name);
      if (path == null) throw const FileSystemException('已取消保存');
      final file = await File(path).create(exclusive: true);
      await file.writeAsBytes(out, flush: true);
      return file.path;
    }
    final dir = Directory('${Platform.environment["USERPROFILE"]}\\Downloads');
    await dir.create(recursive: true);
    final file = File('${dir.path}\\$name');
    await file.writeAsBytes(out, flush: true);
    return file.path;
  }

  void close() {
    if (kIsWeb) {
      if (remote) {
        unawaited(
          post('/flowlens/disconnect')
              .then<void>((_) {}, onError: (Object _) {}),
        );
      }
      return;
    }
    client.close(force: true);
    worker?.stdin.close();
  }
}
