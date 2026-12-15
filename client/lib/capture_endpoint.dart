import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;

bool isCaptureIP(String host) {
  if (!kIsWeb) return InternetAddress.tryParse(host) != null;
  if (!host.contains(':') && !host.contains('.')) return false;
  try {
    if (host.contains(':')) {
      Uri.parseIPv6Address(host);
    } else {
      Uri.parseIPv4Address(host);
    }
    return true;
  } on FormatException {
    return false;
  }
}

/// Only use addresses recorded on this connection. An IP can serve many
/// unrelated domains, so never look up a name in another connection.
class CaptureEndpoint {
  final String host;
  final String primary;
  final List<String> secondary;
  final Set<String> aliases;
  final bool ipOnly;

  CaptureEndpoint._(
    this.host,
    this.primary,
    this.secondary,
    this.aliases,
    this.ipOnly,
  );

  static String normalizeHost(String value) {
    var host = value.toLowerCase();
    if (host.endsWith('.')) host = host.substring(0, host.length - 1);
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    if (!host.contains(':')) return host;
    if (kIsWeb) return !isCaptureIP(host) ? '' : Uri(host: host).host;
    final ip = InternetAddress.tryParse(host);
    return ip == null
        ? ''
        : InternetAddress.fromRawAddress(ip.rawAddress).address;
  }

  static ({String host, int? port}) _parse(Object? value) {
    const missing = (host: '', port: null);
    if (value is! String) return missing;
    final text = value.trim();
    if (text.isEmpty || text.contains(_invalid)) return missing;
    if (!text.startsWith('[') && text.indexOf(':') != text.lastIndexOf(':')) {
      return (host: normalizeHost(text), port: null);
    }
    final uri = Uri.tryParse('//$text');
    if (uri == null || uri.host.isEmpty) return missing;
    return (host: normalizeHost(uri.host), port: uri.hasPort ? uri.port : null);
  }

  static final _invalid = RegExp(r'[/\\@?#\s]');
  static String hostOf(Object? value) => _parse(value).host;

  factory CaptureEndpoint(Map<String, dynamic> route) {
    final target = _parse(route['target']);
    final identified = _parse(route['host']);
    final ip = hostOf(route['ip']);
    final aliases = {identified.host, target.host, ip}..remove('');
    final domain = aliases.where((h) => !isCaptureIP(h)).firstOrNull;
    final host = domain ?? aliases.firstOrNull ?? '';
    final port = target.port ?? identified.port;
    final primary = host.isEmpty
        ? (route['target'] is String ? route['target'] as String : '')
        : port == null
        ? host
        : host.contains(':')
        ? '[$host]:$port'
        : '$host:$port';
    return CaptureEndpoint._(
      host,
      primary,
      aliases.where((h) => h != host).toList(),
      aliases,
      domain == null && host.isNotEmpty,
    );
  }
}
