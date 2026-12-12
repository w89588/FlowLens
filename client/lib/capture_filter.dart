import 'dart:convert';
import 'dart:io';

import 'capture_endpoint.dart';

/// Display-only policy. Missing constrained attributes never match, including
/// on connection and WebSocket summaries that have no HTTP response fields.
class CaptureFilter {
  static const labels = {
    'apps': '进程或包名',
    'hosts': '域名或 IP',
    'methods': '请求方法',
    'statuses': '状态码',
    'paths': '路径关键字',
  };
  static String exclude(String name) =>
      'exclude${name[0].toUpperCase()}${name.substring(1)}';

  final Map<String, List<String>> _rules;
  late final String signature = jsonEncode(_rules);
  late final Set<int> _allowedCodes = _codes(values('statuses'));
  late final Set<int> _blockedCodes = _codes(values('excludeStatuses'));
  CaptureFilter._(this._rules);

  factory CaptureFilter.fromJson(Object? json) {
    if (json is List && json.isEmpty) json = const <String, dynamic>{};
    if (json is! Map) throw const FormatException('过滤策略格式错误');
    final result = <String, List<String>>{};
    for (final name in labels.keys) {
      for (final key in [name, exclude(name)]) {
        final raw = json.containsKey(key) ? json[key] : const [];
        if (raw is! List || raw.any((v) => v is! String)) {
          throw FormatException('${labels[name]}需要文本列表');
        }
        if (raw.length > 512) {
          throw FormatException('${labels[name]}每栏最多 512 项');
        }
        final entries = <String>{};
        for (final v in raw.cast<String>()) {
          final term = v.trim();
          if (term.isEmpty) throw FormatException('${labels[name]}不能包含空值');
          if (utf8.encode(term).length > 1024) {
            throw FormatException('${labels[name]}每项最多 1024 字节');
          }
          entries.add(_normalize(name, term));
        }
        result[key] = List.unmodifiable(entries);
      }
    }
    if (json.keys.any((k) => !result.containsKey(k))) {
      throw const FormatException('过滤策略含有无法识别的字段');
    }
    return CaptureFilter._(Map.unmodifiable(result));
  }

  factory CaptureFilter.fromInputs(Map<String, String> text) {
    final rules = <String, List<String>>{};
    for (final entry in text.entries) {
      final key = entry.key.toLowerCase();
      final codes = key.endsWith('statuses');
      final raw = codes
          ? entry.value.replaceAll(RegExp(r'\s*-\s*'), '-')
          : entry.value;
      rules[entry.key] = raw
          .split(
            codes || key.endsWith('methods')
                ? RegExp(r'[,，；;\s]+')
                : RegExp(r'[,，；;\r\n]+'),
          )
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    }
    return CaptureFilter.fromJson(rules);
  }

  Map<String, List<String>> toJson() => _rules;
  List<String> values(String key) => _rules[key] ?? const [];
  int get count => _rules.values.fold(0, (n, values) => n + values.length);
  bool get active => _rules.values.any((v) => v.isNotEmpty);
  bool _uses(String field) =>
      values(field).isNotEmpty || values(exclude(field)).isNotEmpty;

  static String _normalize(String key, String value) {
    switch (key) {
      case 'hosts':
        final wildcard = value.startsWith('*.');
        final plain = CaptureEndpoint.normalizeHost(
          wildcard ? value.substring(2) : value,
        );
        final ip = InternetAddress.tryParse(plain);
        if (plain.isEmpty ||
            wildcard && ip != null ||
            ip == null &&
                !RegExp(
                  r'^[a-z0-9_\u0080-\uffff-]+(?:\.[a-z0-9_\u0080-\uffff-]+)*$',
                ).hasMatch(plain)) {
          throw const FormatException(
            '请填写 api.example.com、*.example.com 或 IP，不含协议、端口或路径',
          );
        }
        return wildcard ? '*.$plain' : plain;
      case 'methods':
        if (!RegExp(r'^[A-Za-z][A-Za-z0-9_-]*$').hasMatch(value)) {
          throw const FormatException('请求方法格式错误，请填写 GET、POST 等');
        }
        return value.toUpperCase();
      case 'statuses':
        final code = value.toLowerCase();
        if (!RegExp(r'^[1-5](?:xx|\d{2}(?:-[1-5]\d{2})?)$').hasMatch(code) ||
            code.contains('-') &&
                int.parse(code.substring(0, 3)) >
                    int.parse(code.substring(4))) {
          throw const FormatException('状态码请用 200、2xx 或 400-499，范围 100 至 599');
        }
        return code;
      default:
        return value.toLowerCase();
    }
  }

  static Set<int> _codes(List<String> tokens) {
    final result = <int>{};
    for (final token in tokens) {
      final parts = token.split('-');
      final lo = int.parse(parts.first.replaceFirst('xx', '00'));
      final hi = int.parse(parts.last.replaceFirst('xx', '99'));
      for (int i = lo; i <= hi; i++) {
        result.add(i);
      }
    }
    return result;
  }

  static bool _matchHost(String value, String host) {
    if (!value.startsWith('*.')) return value == host;
    final suffix = value.substring(2);
    return host == suffix || host.endsWith('.$suffix');
  }

  bool _matches(String key, String value, bool Function(String, String) match) {
    if (value.isEmpty) return false;
    final allow = values(key);
    final deny = values(exclude(key));
    return !deny.any((token) => match(token, value)) &&
        (allow.isEmpty || allow.any((token) => match(token, value)));
  }

  static bool _same(String token, String value) => value == token;
  static String _text(Object? value) => value is String ? value : '';

  // A linked connection has no HTTP method, status or path. Evaluate those
  // on the owning request, then independently check the connection's own
  // target and process. Never borrow the request host to admit another IP.
  bool matchesLinkedRoute(
    Map<String, dynamic> row,
    Map<String, dynamic> route, {
    required String process,
  }) {
    if (row['id'] is! String ||
        row['id'] == '' ||
        row['id'] != route['flow'] ||
        row['request'] is! Map ||
        !matches(row, process: process)) {
      return false;
    }
    if (!active) return true;
    final method = row['request']['method'];
    final url = Uri.tryParse(_text(row['request']['url']));
    return matches({
      ...route,
      'method': method,
      'statusCode': row['response']?['status'],
      'path': url?.path.isEmpty == true && url?.hasAuthority == true
          ? '/'
          : url?.path,
    });
  }

  bool matches(Map<String, dynamic> row, {String? process}) {
    if (!active) return true;
    if (_uses('apps')) {
      final app = (process ?? _text(row['process'] ?? row['processName']))
          .trim()
          .toLowerCase();
      if (!_matches('apps', app, _same)) return false;
      if (values('excludeApps').isNotEmpty &&
          [row['process'], row['processName']].any(
            (v) =>
                values('excludeApps').contains(_text(v).trim().toLowerCase()),
          )) {
        return false;
      }
    }
    final request = row['request'] is Map ? row['request'] as Map : const {};
    if (_uses('methods')) {
      final method = _text(request['method'] ?? row['method']).toUpperCase();
      if (!_matches('methods', method, _same)) return false;
    }
    if (_uses('statuses')) {
      final response = row['response'] is Map
          ? row['response'] as Map
          : const {};
      final code = int.tryParse(
        '${response['status'] ?? row['statusCode'] ?? row['status']}',
      );
      if (code == null ||
          code < 100 ||
          code > 599 ||
          _blockedCodes.contains(code) ||
          _allowedCodes.isNotEmpty && !_allowedCodes.contains(code)) {
        return false;
      }
    }
    if (!_uses('hosts') && !_uses('paths')) return true;
    final raw = _text(request['url'] ?? row['url']);
    final uri = raw.isEmpty ? null : Uri.tryParse(raw);
    if (_uses('hosts')) {
      final aliases = CaptureEndpoint(row).aliases;
      final requestHost = CaptureEndpoint.hostOf(request['host']);
      final authority = uri?.hasAuthority == true
          ? CaptureEndpoint.normalizeHost(uri!.host)
          : requestHost;
      // A route can match its own domain or IP. A request must qualify by
      // its own authority. An alias can veto, never admit a different URL.
      final candidates = row['request'] is Map || raw.isNotEmpty
          ? (<String>{authority}..remove(''))
          : aliases;
      if (candidates.isEmpty) return false;
      final deny = values('excludeHosts');
      if (deny.isNotEmpty &&
          [
            ...aliases,
            authority,
            requestHost,
          ].any((host) => deny.any((token) => _matchHost(token, host)))) {
        return false;
      }
      final allow = values('hosts');
      if (allow.isNotEmpty &&
          !candidates.any(
            (host) => allow.any((token) => _matchHost(token, host)),
          )) {
        return false;
      }
    }
    if (_uses('paths')) {
      var path =
          uri?.path ?? _text(request['path'] ?? row['path']).split('?').first;
      if (path.isEmpty && uri?.hasAuthority == true) path = '/';
      try {
        path = Uri.decodeComponent(path).toLowerCase();
      } on FormatException {
        return false;
      } on ArgumentError {
        return false;
      }
      if (!_matches('paths', path, (token, value) => value.contains(token))) {
        return false;
      }
    }
    return true;
  }
}
