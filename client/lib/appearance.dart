part of 'main.dart';

/// Semantic colors shared by the desktop, phone, dialogs and capture window.
class _Palette {
  const _Palette(this.dark);
  final bool dark;

  Color get canvas => dark ? const Color(0xff101722) : const Color(0xfff3f6fb);
  Color get surface => dark ? const Color(0xff1a2433) : const Color(0xffffffff);
  Color get nav => dark ? const Color(0xff151e2b) : const Color(0xfffcfdff);
  Color get border => dark ? const Color(0xff34445a) : const Color(0xffdce4ef);
  Color get text => dark ? const Color(0xffedf3ff) : const Color(0xff152136);
  Color get muted => dark ? const Color(0xffaebed3) : const Color(0xff566780);
  Color get primary => dark ? const Color(0xff90b8ff) : const Color(0xff155bda);
  Color get secondary =>
      dark ? const Color(0xff5bd8ca) : const Color(0xff00776c);
  Color get accentFill =>
      dark ? const Color(0xff213b60) : const Color(0xffe7efff);
  Color get warning => dark ? const Color(0xffffc477) : const Color(0xff964a04);
  Color get warningFill =>
      dark ? const Color(0xff443322) : const Color(0xfffff3dc);
  Color get danger => dark ? const Color(0xffffa8ac) : const Color(0xffb91f37);
  Color get dangerFill =>
      dark ? const Color(0xff482833) : const Color(0xffffebee);
  Color get online => dark ? const Color(0xff68ddb2) : const Color(0xff05724f);
  Color get onlineFill =>
      dark ? const Color(0xff163f39) : const Color(0xffdff8ee);
  Color get blue => dark ? const Color(0xff76aaff) : const Color(0xff2475fd);
  Color get teal => dark ? const Color(0xff3ed7c1) : const Color(0xff00a48e);
  Color get statusSurface =>
      dark ? const Color(0xff192d49) : const Color(0xffe8f1ff);
  Color get shadow => dark ? const Color(0x17000000) : const Color(0x080f3776);
  Color get power => const Color(0xff1465e9);
  TextStyle get compact => TextStyle(fontSize: 12, height: 1.45, color: muted);

  ThemeData theme() {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: primary,
          brightness: dark ? Brightness.dark : Brightness.light,
        ).copyWith(
          primary: primary,
          secondary: secondary,
          onPrimary: dark ? canvas : surface,
          surface: surface,
          onSurface: text,
          onSurfaceVariant: muted,
          surfaceTint: Colors.transparent,
          surfaceContainer: canvas,
          surfaceContainerLow: surface,
          surfaceContainerLowest: surface,
          surfaceContainerHigh: canvas,
          surfaceContainerHighest: border,
          primaryContainer: accentFill,
          onPrimaryContainer: primary,
          secondaryContainer: accentFill,
          onSecondaryContainer: primary,
          error: danger,
          errorContainer: dangerFill,
          onErrorContainer: danger,
          outline: muted,
          outlineVariant: border,
        );
    final rounded = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );
    OutlineInputBorder outline(Color color) => OutlineInputBorder(
      borderSide: BorderSide(color: color),
      borderRadius: BorderRadius.circular(11),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: scheme.brightness,
      scaffoldBackgroundColor: canvas,
      canvasColor: surface,
      cardColor: surface,
      dividerColor: border,
      dividerTheme: DividerThemeData(color: border, thickness: 1),
      iconTheme: IconThemeData(color: text, size: 21),
      fontFamily: Gateway.windows
          ? 'Segoe UI'
          : kIsWeb
          ? 'Noto Sans CJK SC'
          : null,
      fontFamilyFallback: const [
        'Microsoft YaHei UI',
        'Noto Sans CJK SC',
        'sans-serif',
      ],
      appBarTheme: AppBarTheme(
        backgroundColor: canvas,
        foregroundColor: text,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: text,
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
      ),
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(milliseconds: 350),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: canvas,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 14,
        ),
        enabledBorder: outline(border),
        focusedBorder: outline(primary),
        hintStyle: TextStyle(color: muted),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(shape: rounded),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(shape: rounded),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(shape: rounded),
      ),
      switchTheme: SwitchThemeData(
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.transparent
              : muted.withValues(alpha: 0.6),
        ),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? Colors.white : muted,
        ),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (!states.contains(WidgetState.selected)) return canvas;
          return states.contains(WidgetState.disabled)
              ? power.withValues(alpha: 0.45)
              : power;
        }),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      ),
      popupMenuTheme: PopupMenuThemeData(color: surface, shape: rounded),
    );
  }
}

extension _PaletteAccess on BuildContext {
  _Palette get fl => Theme.of(this).brightness == Brightness.dark
      ? const _Palette(true)
      : const _Palette(false);
}

const _modes = <String, (String, IconData, ThemeMode)>{
  'system': ('跟随系统', Icons.brightness_auto_outlined, ThemeMode.system),
  'light': ('浅色', Icons.light_mode_outlined, ThemeMode.light),
  'dark': ('深色', Icons.dark_mode_outlined, ThemeMode.dark),
};

class FlowLensApp extends StatefulWidget {
  const FlowLensApp({super.key, this.gateway, this.captureOnly = false});
  final bool captureOnly;
  final Gateway? gateway;
  @override
  State<FlowLensApp> createState() => _FlowLensAppState();
}

class _FlowLensAppState extends State<FlowLensApp> {
  final light = const _Palette(false).theme(),
      dark = const _Palette(true).theme();
  ThemeMode mode = ThemeMode.system;
  bool? nativeDark;
  void sync(String? value) {
    final next = _modes[value]?.$3;
    if (next != null && mode != next && mounted) setState(() => mode = next);
  }

  Future<void> _windowFrame(bool dark) async {
    try {
      await Gateway.platform.invokeMethod<void>('windowTheme', dark);
    } on MissingPluginException {
      // Test or an older desktop runner.
    } on PlatformException {
      // An unsupported window manager still gets themed Flutter surfaces.
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '流镜 FlowLens',
    debugShowCheckedModeBanner: false,
    theme: light,
    darkTheme: dark,
    themeMode: mode,
    themeAnimationDuration: Duration.zero,
    builder: (context, child) {
      final colors = context.fl;
      if (Gateway.windows && nativeDark != colors.dark) {
        nativeDark = colors.dark;
        unawaited(_windowFrame(colors.dark));
      }
      final bars = colors.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark;
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: bars.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: colors.canvas,
          systemNavigationBarIconBrightness: colors.dark
              ? Brightness.light
              : Brightness.dark,
          systemNavigationBarContrastEnforced: false,
        ),
        child: child!,
      );
    },
    home: Workbench(gateway: widget.gateway, captureOnly: widget.captureOnly),
  );
}

extension _Appearance on _Desk {
  String get appearance => _modes.containsKey(status['theme'])
      ? status['theme'] as String
      : 'system';

  Future<void> changeTheme(String? choice) async {
    if (working ||
        remote ||
        choice == null ||
        !_modes.containsKey(choice) ||
        choice == appearance) {
      return;
    }
    await command('/flowlens/theme', {'mode': choice});
  }

  Widget themeMenu() => PopupMenuButton<String>(
    tooltip: '外观 · ${_modes[appearance]!.$1}',
    enabled: !working,
    onSelected: changeTheme,
    icon: Icon(_modes[appearance]!.$2),
    itemBuilder: (context) => [
      for (final entry in _modes.entries)
        PopupMenuItem(
          value: entry.key,
          child: Row(
            children: [
              Icon(entry.value.$2, size: 19),
              gap,
              Expanded(child: Text(entry.value.$1)),
              if (appearance == entry.key)
                Icon(Icons.check_rounded, color: context.fl.primary, size: 20),
            ],
          ),
        ),
    ],
  );

  Widget appearanceSettings() => box([
    Row(
      children: [
        const Expanded(child: Text('外观模式')),
        themeMenu(),
      ],
    ),
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final entry in _modes.entries)
          ChoiceChip(
            avatar: Icon(
              entry.value.$2,
              size: 18,
              color: appearance == entry.key
                  ? context.fl.primary
                  : context.fl.muted,
            ),
            label: Text(entry.value.$1),
            showCheckmark: false,
            selected: appearance == entry.key,
            onSelected: working ? null : (_) => changeTheme(entry.key),
          ),
      ],
    ),
  ]);
}
