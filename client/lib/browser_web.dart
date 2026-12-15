import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

const root = '/app/flowlens';
Future<web.Response> _fetch(
  String path,
  String method,
  Uint8List? data,
  String peer,
  web.AbortController abort,
) async {
  if (!path.startsWith('/flowlens/') && !path.startsWith('/api/')) {
    throw FormatException('地址无效');
  }
  final headers = web.Headers()..set('X-FlowLens', '1');
  if (peer.isNotEmpty) headers.set('X-FlowLens-Peer', peer);
  if (data != null) headers.set('Content-Type', 'application/json');
  final init = web.RequestInit(
    method: method,
    headers: headers,
    credentials: 'same-origin',
    redirect: 'error',
    signal: abort.signal,
  );
  if (data != null) init.body = data.toJS;
  return web.window.fetch('$root/rpc$path'.toJS, init).toDart;
}

Future<Uint8List> request(
  String path,
  String method,
  Uint8List? data,
  String peer,
) async {
  final abort = web.AbortController();
  final timeout = Timer(const Duration(seconds: 150), () => abort.abort());
  try {
    final response = await _fetch(path, method, data, peer, abort);
    final bytes = (await response.arrayBuffer().toDart).toDart.asUint8List();
    if (!response.ok) {
      final msg = utf8.decode(bytes, allowMalformed: true);
      if (msg.startsWith('{')) {
        throw Exception(jsonDecode(msg)['message'] ?? response.status);
      }
      throw Exception('HTTP ${response.status} $msg');
    }
    return bytes;
  } finally {
    timeout.cancel();
  }
}

Stream<Map<String, dynamic>> events(String peer) async* {
  final abort = web.AbortController();
  try {
    final response = await _fetch(
      '/flowlens/changes',
      'GET',
      null,
      peer,
      abort,
    );
    if (!response.ok || response.body == null) throw Exception('订阅失败');
    final reader =
        response.body!.getReader() as web.ReadableStreamDefaultReader;
    Stream<List<int>> chunks() async* {
      while (true) {
        final part = await reader.read().toDart.timeout(
          const Duration(seconds: 26),
        );
        if (part.done) return;
        yield (part.value as JSUint8Array).toDart;
      }
    }

    await for (final line
        in chunks().transform(utf8.decoder).transform(const LineSplitter())) {
      yield jsonDecode(line) as Map<String, dynamic>;
    }
  } finally {
    abort.abort();
  }
}

Future<({String name, Uint8List bytes})?> pick(String accept, int limit) async {
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = accept;
  final result = Completer<web.File?>();
  input.onchange = ((web.Event e) => result.complete(
    input.files?.item(0),
  )).toJS;
  input.oncancel = ((web.Event e) => result.complete(null)).toJS;
  input.click();
  final file = await result.future;
  if (file == null) return null;
  if (file.size > limit) throw FormatException('文件超过 ${limit >> 20} MiB');
  return (
    name: file.name,
    bytes: (await file.arrayBuffer().toDart).toDart.asUint8List(),
  );
}

void download(String name, Uint8List data) {
  final url = web.URL.createObjectURL(web.Blob([data.toJS].toJS));
  web.HTMLAnchorElement()
    ..href = url
    ..download = name
    ..click();
  Timer(const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
}

void releasePage() {
  web.window.open(
    'https://github.com/w89588/FlowLens/releases/latest',
    '_blank',
    'noopener',
  );
}
