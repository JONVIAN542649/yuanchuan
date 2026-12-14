import 'dart:io';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// 原传视觉：参考 Grok 的克制留白。浅色是柔和灰白，深色是纯黑 + 炭灰卡片，
/// 品牌色为青→蓝渐变，只用在关键元素上。
class AppColors {
  AppColors._();

  static const brand = Color(0xFF0E9594);
  static const brandDeep = Color(0xFF0B6E7A);
  static const accent = Color(0xFF3A7BFF);
  static const ink = Color(0xFF15222A);
  static const subtle = Color(0xFF61717A);
  static const canvas = Color(0xFFF2F5F8);
  static const line = Color(0xFFE2E8EC);
  static const success = Color(0xFF1FA463);

  static const brandGradient = LinearGradient(
    colors: [Color(0xFF13A8A2), Color(0xFF3A7BFF)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
}

/// 随系统深浅色变化的颜色。
extension AppPalette on BuildContext {
  bool get isDark => Theme.of(this).brightness == Brightness.dark;
  Color get ink => isDark ? const Color(0xFFF1F3F5) : AppColors.ink;
  Color get subtle => isDark ? const Color(0xFF8E979D) : AppColors.subtle;
  Color get canvas => isDark ? const Color(0xFF000000) : AppColors.canvas;
  Color get surface => isDark ? const Color(0xFF16181C) : Colors.white;
  Color get line => isDark ? const Color(0xFF2A2D33) : AppColors.line;
}

const _fallbackFonts = [
  'Microsoft YaHei',
  'Noto Sans CJK SC',
  'Noto Sans SC',
  'sans-serif',
];

ThemeData buildAppTheme([Brightness brightness = Brightness.light]) {
  final dark = brightness == Brightness.dark;
  final ink = dark ? const Color(0xFFF1F3F5) : AppColors.ink;
  final subtle = dark ? const Color(0xFF8E979D) : AppColors.subtle;
  final canvas = dark ? const Color(0xFF000000) : AppColors.canvas;
  final surface = dark ? const Color(0xFF16181C) : Colors.white;
  final line = dark ? const Color(0xFF2A2D33) : AppColors.line;
  final font = Platform.isWindows ? 'Microsoft YaHei UI' : null;
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.brand,
    brightness: brightness,
  ).copyWith(
    primary: dark ? const Color(0xFF2CC3BD) : AppColors.brand,
    surface: surface,
    onSurface: ink,
  );
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: font,
    scaffoldBackgroundColor: canvas,
    canvasColor: canvas,
    visualDensity: VisualDensity.standard,
    splashFactory: InkSparkle.splashFactory,
  );
  final radius12 = BorderRadius.circular(12);
  final radius16 = BorderRadius.circular(16);
  return base.copyWith(
    textTheme: base.textTheme.apply(
      fontFamily: font,
      fontFamilyFallback: _fallbackFonts,
      bodyColor: ink,
      displayColor: ink,
    ),
    iconTheme: IconThemeData(color: subtle),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: ZoomPageTransitionsBuilder(),
      TargetPlatform.windows: ZoomPageTransitionsBuilder(),
      TargetPlatform.macOS: ZoomPageTransitionsBuilder(),
      TargetPlatform.linux: ZoomPageTransitionsBuilder(),
    }),
    appBarTheme: AppBarTheme(
      backgroundColor: canvas,
      surfaceTintColor: Colors.transparent,
      foregroundColor: ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: font,
        fontFamilyFallback: _fallbackFonts,
        fontSize: 18,
        fontWeight: FontWeight.w800,
        color: ink,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: surface,
      surfaceTintColor: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: line),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: scheme.primary,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: radius16),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: scheme.primary,
        side: BorderSide(color: line),
        shape: RoundedRectangleBorder(borderRadius: radius16),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: scheme.primary,
        shape: RoundedRectangleBorder(borderRadius: radius12),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: subtle,
        shape: RoundedRectangleBorder(borderRadius: radius12),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: surface,
      hintStyle: TextStyle(color: subtle),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: radius16,
        borderSide: BorderSide(color: line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: radius16,
        borderSide: BorderSide(color: line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: radius16,
        borderSide: BorderSide(color: scheme.primary, width: 1.6),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: surface,
      selectedColor: scheme.primary.withValues(alpha: 0.16),
      checkmarkColor: scheme.primary,
      side: BorderSide(color: line),
      shape: const StadiumBorder(),
      labelStyle: TextStyle(fontWeight: FontWeight.w600, color: ink),
      secondaryLabelStyle:
          TextStyle(fontWeight: FontWeight.w700, color: scheme.primary),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected) ? Colors.white : null),
      trackColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected) ? scheme.primary : null),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: radius12),
      iconColor: scheme.primary,
      textColor: ink,
    ),
    dividerTheme: DividerThemeData(color: line, space: 1, thickness: 1),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF26292F) : AppColors.ink,
      shape: RoundedRectangleBorder(borderRadius: radius16),
      contentTextStyle: TextStyle(
        fontFamily: font,
        color: Colors.white,
        fontWeight: FontWeight.w600,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: radius16),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF2A2D33) : AppColors.ink,
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: const TextStyle(color: Colors.white, fontSize: 12),
    ),
  );
}

/// 品牌标：渐变圆角方块 + 无限符号，带柔和投影。
class BrandMark extends StatelessWidget {
  const BrandMark({this.size = 32, super.key});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: AppColors.brandGradient,
        borderRadius: BorderRadius.circular(size * 0.32),
        boxShadow: [
          BoxShadow(
            color: AppColors.brand.withValues(alpha: 0.35),
            blurRadius: size * 0.4,
            offset: Offset(0, size * 0.12),
          ),
        ],
      ),
      child: Icon(Icons.all_inclusive_rounded,
          color: Colors.white, size: size * 0.58),
    );
  }
}

/// 启动页：品牌标呼吸动画。
class LaunchMark extends StatefulWidget {
  const LaunchMark({super.key});

  @override
  State<LaunchMark> createState() => _LaunchMarkState();
}

class _LaunchMarkState extends State<LaunchMark>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: Tween(begin: 0.92, end: 1.06).animate(
        CurvedAnimation(parent: _controller, curve: Curves.easeInOutSine),
      ),
      child: const BrandMark(size: 64),
    );
  }
}

/// 进场动画：淡入 + 上浮 + 轻微回弹缩放（只给新内容播放）。
class Entrance extends StatefulWidget {
  const Entrance({
    required this.child,
    this.animate = true,
    this.delay = Duration.zero,
    super.key,
  });

  final Widget child;
  final bool animate;
  final Duration delay;

  @override
  State<Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<Entrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
    value: widget.animate ? 0 : 1,
  );

  @override
  void initState() {
    super.initState();
    if (widget.animate) {
      Future<void>.delayed(widget.delay, () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fade =
        CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    final spring =
        CurvedAnimation(parent: _controller, curve: Curves.easeOutBack);
    return FadeTransition(
      opacity: fade,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, 0.25), end: Offset.zero)
            .animate(fade),
        child: ScaleTransition(
          scale: Tween(begin: 0.92, end: 1.0).animate(spring),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 按下回弹：按住缩小，松开弹回。
class Pressable extends StatefulWidget {
  const Pressable({required this.child, this.onTap, this.scale = 0.92, super.key});

  final Widget child;
  final VoidCallback? onTap;
  final double scale;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  void _set(bool value) {
    if (widget.onTap == null || _down == value) return;
    setState(() => _down = value);
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _set(true),
        onTapUp: (_) => _set(false),
        onTapCancel: () => _set(false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _down ? widget.scale : 1,
          duration: Duration(milliseconds: _down ? 90 : 380),
          curve: _down ? Curves.easeOut : Curves.easeOutBack,
          child: widget.child,
        ),
      ),
    );
  }
}
