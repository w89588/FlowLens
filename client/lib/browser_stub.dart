import 'dart:typed_data';

Future<Uint8List> request(
  String path,
  String method,
  Uint8List? body,
  String peer,
) => throw UnsupportedError('fnOS');
Stream<Map<String, dynamic>> events(String peer) =>
    throw UnsupportedError('fnOS');
Future<({String name, Uint8List bytes})?> pick(String accept, int limit) =>
    throw UnsupportedError('fnOS');
void download(String name, Uint8List data) => throw UnsupportedError('fnOS');
void releasePage() => throw UnsupportedError('fnOS');
