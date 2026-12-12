import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

typedef Json = Map<String, dynamic>;

class Gateway {
  Gateway(this.base, this.token, {this.pin = '', this.worker}) {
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
  late final HttpClient client;
  bool get remote => pin.isNotEmpty;
  static const platform = MethodChannel('dev.procs/core');
  static Future<Gateway> start({
    Directory? executableDir,
    Directory? isolatedHome,
  }) async {
    Process? worker;
    String info;
    if (Platform.isWindows) {
      final exe = executableDir ?? File(Platform.resolvedExecutable).parent;
      worker = await Process.start(
        '${exe.path}\\procs-core.exe',
        [],
        workingDirectory: exe.path,
        environment: isolatedHome == null
            ? null
            : {'APPDATA': isolatedHome.path},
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
              if (!ready.isCompleted && line.startsWith('PROCS ')) {
                ready.complete(line.substring(6));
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
    return Gateway(url, token, pin: hash);
  }
  Stream<Json> liveEvents() async* {
    final req = await client.getUrl(base.resolve('/procs/changes'));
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
    final uri = base.resolve(path);
    if (uri.origin != base.origin) throw const FormatException('地址无效');
    final call = await client.openUrl(method, uri);
    call.followRedirects = false;
    call.headers.set('Authorization', 'Bearer $token');
    if (body != null) {
      call.headers.contentType = ContentType.json;
      call.add(body is Uint8List ? body : utf8.encode(jsonEncode(body)));
    }
    final response = await call.close().timeout(const Duration(seconds: 55));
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
    if (remote || !base.isScheme('http') || base.host != '127.0.0.1') {
      throw StateError('请在本机管理证书');
    }
  }

  Future<Json> caStatus() async {
    _requireLocal();
    final Json ca = await read('/procs/ca');
    if (Platform.isAndroid) {
      final trust = await platform.invokeMapMethod<String, dynamic>(
        'caStatus',
        {'der': base64Decode(ca['der'])},
      );
      if (trust != null) ca.addAll(trust);
    }
    return ca;
  }

  Future<String> installCA(Json ca) async {
    _requireLocal();
    if (Platform.isAndroid) {
      return await platform.invokeMethod<String>('installCA', {
            'der': base64Decode(ca['der']),
          }) ??
          '请在系统设置中完成安装，再返回检测。';
    }
    await post('/procs/ca/install', {'sha256': ca['sha256']});
    return '已提交安装请求，请核对本机信任状态。';
  }

  Future<Uint8List?> _readPem() async {
    _requireLocal();
    const limit = 2 * 1024 * 1024;
    const tooLarge = '单个 PEM 文件不能超过 2 MiB。';
    final Uint8List? data;
    if (Platform.isWindows) {
      final path = await platform.invokeMethod<String>('openPem');
      if (path == null) return null;
      final file = File(path);
      if (await file.length() > limit) throw const FormatException(tooLarge);
      data = await file.readAsBytes();
    } else {
      data = await platform.invokeMethod<Uint8List>('openPem');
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
    if (Platform.isWindows) {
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
        'Procs-${DateTime.now().millisecondsSinceEpoch}.${har ? 'har' : 'crt'}';
    return saveDownload(name, out);
  }

  Future<Uint8List?> openBackup() async {
    _requireLocal();
    if (Platform.isAndroid) {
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
    if (Platform.isAndroid) {
      return (await platform.invokeMethod<String>('save', {
        'name': name,
        'data': out,
      }))!;
    }
    final dir = Directory('${Platform.environment["USERPROFILE"]}\\Downloads');
    await dir.create(recursive: true);
    final file = File('${dir.path}\\$name');
    await file.writeAsBytes(out, flush: true);
    return file.path;
  }

  void close() {
    client.close(force: true);
    worker?.stdin.close();
  }
}
