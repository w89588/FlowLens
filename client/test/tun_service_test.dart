import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _Service extends Gateway {
  _Service({bool paired = false})
    : super(
        Uri.parse('http://127.0.0.1:1'),
        'unused',
        pin: paired ? 'remote' : '',
      );
  bool installed = false,
      manageable = true,
      active = false,
      busy = false,
      cancel = false;
  final calls = <String>[];
  int reads = 0;

  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    expect(path, '/flowlens/tun-service');
    if (method == 'POST') {
      final data = body as Json;
      expect(data['confirm'], isTrue);
      calls.add(data['action']);
      if (cancel) throw Exception('已取消管理员授权');
      installed = data['action'] != 'uninstall';
      return null;
    }
    reads++;
    return <String, dynamic>{
      'tun': active,
      'busy': busy,
      'service': <String, dynamic>{
        'manageable': manageable,
        'portable': !manageable,
        'installed': installed,
        'running': installed,
        'authorized': installed,
        'message': manageable ? '已读取服务状态' : '便携版不能管理服务',
      },
    };
  }
}

void main() {
  Future<void> render(WidgetTester t, _Service g, double width) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 710);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(() => g.client.close(force: true));
    await t.pumpWidget(MaterialApp(home: TunServicePage(gateway: g)));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String text) async {
    await t.tap(find.text(text));
    await t.pumpAndSettle();
  }

  testWidgets(
    'TUN service requires confirmation and refreshes after success or UAC cancellation',
    (t) async {
      final g = _Service();
      await render(t, g, 320);
      await tap(t, '安装服务');
      await tap(t, '取消');
      expect(g.calls, isEmpty);
      await tap(t, '安装服务');
      await tap(t, '确认');
      expect(find.text('运行中'), findsOneWidget);
      g.cancel = true;
      await tap(t, '修复服务');
      await tap(t, '确认');
      expect(find.text('已取消管理员授权'), findsOneWidget);
      expect(g.reads, 3);
      g.cancel = false;
      await tap(t, '卸载服务');
      await tap(t, '确认');
      expect(find.text('未安装'), findsOneWidget);
      expect(g.calls, ['install', 'repair', 'uninstall']);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Active TUN, busy management and portable runtime block changes',
    (t) async {
      final g = _Service()..active = true;
      await render(t, g, 950);
      expect(
        t.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      g.active = false;
      g.busy = true;
      await t.tap(find.byTooltip('刷新服务状态'));
      await t.pumpAndSettle();
      expect(
        t.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      g.busy = false;
      g.manageable = false;
      await t.tap(find.byTooltip('刷新服务状态'));
      await t.pumpAndSettle();
      expect(find.text('便携版不能管理服务'), findsOneWidget);
      expect(find.text('TUN 临时授权'), findsOneWidget);
      expect(find.textContaining('关闭 TUN 或退出'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      expect(g.calls, isEmpty);
    },
  );
  testWidgets('Paired windows never read or manage services', (t) async {
    final g = _Service(paired: true);
    await render(t, g, 370);
    expect(find.textContaining('Windows 本机'), findsOneWidget);
    expect(g.reads, 0);
    expect(g.calls, isEmpty);
  });
}
