import 'dart:async';
import 'dart:convert';
import 'dart:io';

String _unquote(String path) {
  path = path.trim();
  return path.length >= 2 && path.startsWith('"') && path.endsWith('"')
      ? path.substring(1, path.length - 1)
      : path;
}

// Only use absolute candidates. In particular, don't let the desktop working
// directory or an empty PATH entry decide which executable runs.
class UsbBridge {
  const UsbBridge({required this.harmony});

  final bool harmony;
  String get label => harmony ? 'HDC' : 'ADB';
  String get tool => harmony ? 'hdc' : 'adb';
  String get filename => Platform.isWindows ? '$tool.exe' : tool;
  String get missing => harmony
      ? '未找到 HDC。请从 DevEco Studio 的 SDK 目录选择 openharmony/toolchains/$filename，或使用局域网扫码。'
      : '未找到 ADB。请安装 Android SDK Platform-Tools，选择其中的 $filename，或使用局域网扫码。';

  Future<String?> locate({
    String input = '',
    Map<String, String>? environment,
    String? appDirectory,
  }) async {
    final env = environment ?? Platform.environment;
    final app = appDirectory ?? File(Platform.resolvedExecutable).parent.path;
    final value = _unquote(input);
    final separator = Platform.pathSeparator;
    String join(String dir, String name) =>
        (dir.endsWith(separator) ? dir : '$dir$separator') +
        name.replaceAll('/', separator);
    if (value.isNotEmpty && !{tool, filename}.contains(value.toLowerCase())) {
      if (!File(value).isAbsolute) return null;
      final file = await Directory(value).exists()
          ? join(value, filename)
          : value;
      if (file.split(RegExp(r'[/\\]')).last.toLowerCase() != filename) {
        return null;
      }
      return await File(file).exists() ? file : null;
    }

    final paths = (env['PATH'] ?? '')
        .split(Platform.isWindows ? ';' : ':')
        .map(_unquote)
        .where((dir) => Directory(dir).isAbsolute)
        .toList();
    Iterable<String> candidates() sync* {
      for (final dir in [
        app,
        join(app, harmony ? 'toolchains' : 'platform-tools'),
      ]) {
        yield join(dir, filename);
      }
      if (env[label] case final String explicit) {
        yield _unquote(explicit);
      }
      for (final dir in paths) {
        yield join(dir, filename);
      }
      final home = env[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
      if (harmony) {
        for (final sdk in [
          env['DEVECO_SDK_HOME'],
          env['OHOS_SDK_HOME'],
          if (env['DEVECO_HOME'] case final String root) join(root, 'sdk'),
          if (env['ProgramFiles'] case final String root)
            join(root, 'Huawei/DevEco Studio/sdk'),
          if (home != null) join(home, 'Huawei/Sdk'),
          if (Platform.isLinux) '/opt/deveco-studio/sdk',
        ].whereType<String>()) {
          for (final suffix in [
            'default/openharmony/toolchains',
            'openharmony/toolchains',
            'toolchains',
          ]) {
            yield join(sdk, '$suffix/$filename');
          }
        }
      } else {
        for (final sdk in [
          env['ANDROID_HOME'],
          env['ANDROID_SDK_ROOT'],
          if (env['LOCALAPPDATA'] case final String root)
            join(root, 'Android/Sdk'),
          if (home != null) join(home, 'Android/Sdk'),
          if (Platform.isLinux) '/usr/lib/android-sdk',
          if (Platform.isLinux) '/opt/android-sdk',
        ].whereType<String>()) {
          yield join(sdk, 'platform-tools/$filename');
        }
        if (Platform.isWindows) {
          // Scoop exposes scrcpy via a shim, leaving adb beside scrcpy.exe.
          for (final root in [
            env['SCOOP'],
            env['SCOOP_GLOBAL'],
            if (home != null) join(home, 'scoop'),
            for (final path in paths)
              if (path.toLowerCase().endsWith(r'\shims'))
                Directory(path).parent.path,
          ].whereType<String>()) {
            for (final package in ['adb', 'scrcpy', 'qtscrcpy']) {
              yield join(root, 'apps/$package/current/$filename');
            }
          }
          if (env['ProgramFiles'] case final String root) {
            yield join(root, 'scrcpy/$filename');
          }
        }
      }
    }

    for (final path in candidates().toSet()) {
      if (File(path).isAbsolute &&
          path.split(RegExp(r'[/\\]')).last.toLowerCase() == filename &&
          await File(path).exists()) {
        return path;
      }
    }
    return null;
  }

  Future<ProcessResult> _run(String path, List<String> args) async {
    try {
      final process = await Process.start(path, args);
      try {
        final output = await Future.wait<Object>([
          process.exitCode,
          process.stdout
              .transform(const Utf8Decoder(allowMalformed: true))
              .join(),
          process.stderr
              .transform(const Utf8Decoder(allowMalformed: true))
              .join(),
        ]).timeout(const Duration(seconds: 15));
        return ProcessResult(
          process.pid,
          output[0] as int,
          output[1],
          output[2],
        );
      } on TimeoutException {
        process.kill();
        throw Exception('$label 响应超时，请重新连接设备后重试。');
      }
    } on ProcessException {
      throw Exception('无法启动 $label，请检查 $filename 的路径、执行权限和配套文件。');
    }
  }

  Exception failure(String message) {
    final msg = message.toLowerCase();
    if (msg.contains('unauthorized') || msg.contains('unauth')) {
      return Exception('设备尚未授权，请解锁手机并允许此电脑进行 USB 调试。');
    }
    if (msg.contains('offline')) {
      return Exception('设备已离线，请重新插拔数据线并确认 USB 调试已开启。');
    }
    if (msg.contains('more than one') || msg.contains('multiple')) {
      return Exception('检测到多台设备，请填写目标设备的序列号。');
    }
    if (msg.contains('no devices') ||
        msg.contains('not found') ||
        msg.contains('no target') ||
        msg.contains('[empty]')) {
      return Exception('未找到设备，请检查数据线、USB 调试开关和设备序列号。');
    }
    return Exception('$label 转发失败，请检查设备授权、调试工具和配对码后重试。');
  }

  String adbTarget(String devices, String selected) {
    final targets = <String, String>{};
    for (final line in const LineSplitter().convert(devices)) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length >= 2 &&
          !line.startsWith('List of devices') &&
          !line.startsWith('*')) {
        targets[parts.first] = parts[1];
      }
    }
    if (selected.isEmpty && targets.length > 1) throw failure('multiple');
    final serial = selected.isNotEmpty ? selected : targets.keys.firstOrNull;
    if (serial == null || !targets.containsKey(serial)) {
      throw failure('no devices');
    }
    if (targets[serial] != 'device') throw failure(targets[serial]!);
    return serial;
  }

  Future<UsbForward> forward(
    String path,
    String serial,
    int port, {
    Future<ProcessResult> Function(String, List<String>)? run,
  }) async {
    final execute = run ?? _run;
    Future<String> command(List<String> args) async {
      final result = await execute(path, args);
      if (result.exitCode != 0) {
        throw failure('${result.stderr} ${result.stdout}');
      }
      return result.stdout.toString().trim();
    }

    if (!harmony) {
      serial = adbTarget(await command(['devices']), serial);
    }
    final target = [
      if (serial.isNotEmpty) ...[harmony ? '-t' : '-s', serial],
    ];
    int local;
    if (harmony) {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      local = socket.port;
      await socket.close();
      final reply = await command([
        ...target,
        'fport',
        'tcp:$local',
        'tcp:$port',
      ]);
      if (!RegExp(
        r'^(?:Forwardport result:\s*OK|.*\bsuccess(?:fully)?\b.*)$',
        caseSensitive: false,
        multiLine: true,
      ).hasMatch(reply)) {
        throw failure(reply);
      }
    } else {
      final reply = await command([...target, 'forward', 'tcp:0', 'tcp:$port']);
      local = int.tryParse(reply) ?? 0;
      if (local < 1 || local > 65535) throw failure(reply);
    }
    return UsbForward(local, () async {
      await command([
        ...target,
        if (harmony) ...[
          'fport',
          'rm',
          'tcp:$local',
          'tcp:$port',
        ] else ...[
          'forward',
          '--remove',
          'tcp:$local',
        ],
      ]);
    });
  }
}

class UsbForward {
  UsbForward(this.port, this._remove);
  final int port;
  final Future<void> Function() _remove;

  Future<void> close() async {
    try {
      await _remove();
    } on Exception {
      // The bridge may already have discarded the mapping on disconnect.
    }
  }
}
