import 'dart:io';
import 'dart:typed_data';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/gestures.dart' show TapGestureRecognizer;
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// 原传视觉：参考 Grok 的克制留白。浅色是柔和灰白，深色是纯黑 + 炭灰卡片，
/// 品牌色为青→蓝渐变，只用在关键元素上。
class AppColors {
  AppColors._();

  static const brand = Color(0xFF0F1419);
  static const brandDeep = Color(0xFF000000);
  static const accent = Color(0xFF536471);
  static const ink = Color(0xFF0F1419);
  static const subtle = Color(0xFF71767B);
  static const canvas = Color(0xFFFAFAFA);
  static const line = Color(0xFFEBEBEB);
  static const success = Color(0xFF1FA463);

  static const brandGradient = LinearGradient(
    colors: [Color(0xFF2B3036), Color(0xFF0F1419)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
}

final bool _isDesktop =
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// 内置衬线字体（pubspec 里的 YuanSerif = 思源宋体）。
const serifFamily = 'YuanSerif';

/// 两端两套风格（v0.29 统一纯平黑白灰哑光）：
/// - 电脑：Claude Desktop 版式，纯白 / 纯黑灰底，黑白反色点缀，正文衬线。
/// - 手机：Grok。纯白 / 纯黑，黑白高对比，标题衬线、正文无衬线。
class _Palette {
  const _Palette({
    required this.ink,
    required this.subtle,
    required this.canvas,
    required this.surface,
    required this.line,
    required this.chip,
    required this.chipHover,
    required this.accent,
  });

  final Color ink, subtle, canvas, surface, line, chip, chipHover, accent;

  static const claudeLight = _Palette(
    ink: Color(0xFF2B2A27),
    subtle: Color(0xFF65625D),
    canvas: Color(0xFFFFFFFF),
    surface: Color(0xFFFAFAFA),
    line: Color(0xFFE8E8E8),
    chip: Color(0xFFF0F0ED),
    chipHover: Color(0xFFE5E5E0),
    accent: Color(0xFF1C1B18),
  );
  static const claudeDark = _Palette(
    ink: Color(0xFFECE9E1),
    subtle: Color(0xFF9E9A90),
    canvas: Color(0xFF191919),
    surface: Color(0xFF1F1F1F),
    line: Color(0xFF333333),
    chip: Color(0xFF2A2A28),
    chipHover: Color(0xFF353532),
    accent: Color(0xFFF2F1ED),
  );
  static const grokLight = _Palette(
    ink: Color(0xFF0D0D0D),
    subtle: Color(0xFF63636A),
    canvas: Color(0xFFF8F8F5),
    surface: Color(0xFFFEFEFD),
    line: Color(0xFFE8E8E8),
    chip: Color(0xFFF0F0F0),
    chipHover: Color(0xFFE6E6E6),
    accent: Color(0xFF0D0D0D),
  );
  static const grokDark = _Palette(
    ink: Color(0xFFF5F5F5),
    subtle: Color(0xFF8E8E93),
    canvas: Color(0xFF181817),
    surface: Color(0xFF242423),
    line: Color(0xFF262626),
    chip: Color(0xFF1C1C1E),
    chipHover: Color(0xFF2A2A2C),
    accent: Color(0xFFF5F5F5),
  );

  static _Palette of(bool dark) => _isDesktop
      ? (dark ? claudeDark : claudeLight)
      : (dark ? grokDark : grokLight);
}

/// 随系统深浅色变化的颜色。
extension AppPalette on BuildContext {
  bool get isDark => Theme.of(this).brightness == Brightness.dark;
  _Palette get _p => _Palette.of(isDark);
  Color get ink => _p.ink;
  Color get subtle => _p.subtle;
  Color get canvas => _p.canvas;
  Color get surface => _p.surface;
  Color get line => _p.line;
  Color get chip => _p.chip;
  Color get chipHover => _p.chipHover;

  /// 危险色：删除/错误/未读提醒这类强调红，深色模式下用稍亮的红避免看不清。
  /// 修复：之前好几个页面各自写死 #E53935 这类红色，没有统一的危险色可用。
  Color get danger => isDark ? const Color(0xFFFF6B6B) : const Color(0xFFE53935);

  // 修复（审查反馈 8/9）：全项目字号有 237 处直接写的数字（24 种），圆角有 17 种，
  // 页面标题在不同页分别是 20/21/24/18。这里定 5 档字号 + 2 档圆角作为统一规范，
  // 新代码和逐步替换都用这几个，不再各自现写数字。
  TextStyle get pageTitleStyle => TextStyle(
      fontFamily: titleFont,
      fontSize: 20,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.2,
      color: ink);
  TextStyle get sectionTitleStyle =>
      TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: ink);
  TextStyle get bodyStyle => TextStyle(fontSize: 14, color: ink);
  TextStyle get captionStyle => TextStyle(fontSize: 12, color: subtle);
  TextStyle get tinyStyle => TextStyle(fontSize: 11, color: subtle);

  /// 统一卡片圆角：常规卡片用 16，小胶囊/按钮用 12。全项目逐步替换掉散落的
  /// BorderRadius.circular(12/16/22) 等写法时，优先用这两个。
  BorderRadius get cardRadius => BorderRadius.circular(16);
  BorderRadius get chipRadius => BorderRadius.circular(12);

  /// 点缀色：两端统一黑白灰哑光（浅色黑、深色白）。
  Color get accent => _p.accent;

  /// 主按钮 / 开关 / 勾选框：双端统一黑白反色高对比。
  /// 深色白底黑字（#F2F1ED / #141413），浅色黑底白字（#1C1B18 / #FFFFFF）。
  Color get accentFill =>
      isDark ? const Color(0xFFF2F1ED) : const Color(0xFF1C1B18);
  Color get onAccent =>
      isDark ? const Color(0xFF141413) : const Color(0xFFFFFFFF);

  /// 自己发出的气泡。
  Color get bubbleSend => _isDesktop
      ? _p.chip
      : (isDark ? const Color(0xFF2A2A2C) : const Color(0xFF0D0D0D));

  /// 标题字体：两端都用衬线。
  String get titleFont => serifFamily;

  /// 正文字体：电脑衬线（Claude），手机无衬线（Grok）。
  String? get bodyFont => _isDesktop ? serifFamily : null;
}

/// 回退字体链。Windows 上以前没把“微软雅黑 UI”放进回退，
/// 用户选了 Segoe UI 等西文字体、或某些字符缺字时会掉到宋体/等宽字体，
/// 字看起来又细又糙（截图里 ciallo 就是这样）。
const _fallbackFonts = [
  serifFamily,
  'Microsoft YaHei UI',
  'Microsoft YaHei',
  'PingFang SC',
  'Noto Sans CJK SC',
  'Noto Sans SC',
  'sans-serif',
];

ThemeData buildAppTheme(
    [Brightness brightness = Brightness.light, String? fontFamily]) {
  final dark = brightness == Brightness.dark;
  final palette = _Palette.of(dark);
  final ink = palette.ink;
  final subtle = palette.subtle;
  final canvas = palette.canvas;
  final surface = palette.surface;
  final line = palette.line;
  // 用户在设置里选了字体就用它；否则电脑正文衬线（Claude 风），
  // 手机正文用系统无衬线（Grok 风），标题另由 headline 样式套衬线。
  final font = fontFamily ?? (_isDesktop ? serifFamily : null);
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.brand,
    brightness: brightness,
  ).copyWith(
    primary: dark ? const Color(0xFFF2F1ED) : const Color(0xFF1C1B18),
    onPrimary: dark ? const Color(0xFF141413) : const Color(0xFFFFFFFF),
    surface: surface,
    onSurface: ink,
  );
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: font,
    fontFamilyFallback: _fallbackFonts,
    scaffoldBackgroundColor: canvas,
    canvasColor: canvas,
    visualDensity: VisualDensity.standard,
    splashFactory: InkRipple.splashFactory,
    hoverColor: dark ? const Color(0x14FFFFFF) : const Color(0x0A000000),
    highlightColor: Colors.transparent,
  );
  final radius12 = BorderRadius.circular(12);
  final radius16 = BorderRadius.circular(16);
  return base.copyWith(
    textTheme: _serifHeadlines(base.textTheme.apply(
      fontFamily: font,
      fontFamilyFallback: _fallbackFonts,
      bodyColor: ink,
      displayColor: ink,
    )),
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
        fontFamily: serifFamily,
        fontFamilyFallback: _fallbackFonts,
        fontSize: 18,
        fontWeight: FontWeight.w600,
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
        foregroundColor: scheme.onPrimary,
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        textStyle: TextStyle(
            fontFamily: font,
            fontFamilyFallback: _fallbackFonts,
            fontSize: 14,
            fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        textStyle: TextStyle(
            fontFamily: font,
            fontFamilyFallback: _fallbackFonts,
            fontSize: 14,
            fontWeight: FontWeight.w500),
        foregroundColor: scheme.primary,
        side: BorderSide(color: line),
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        textStyle: TextStyle(
            fontFamily: font,
            fontFamilyFallback: _fallbackFonts,
            fontSize: 14,
            fontWeight: FontWeight.w500),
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
      // 修复：聚焦态原来跟平时边框同色，看不出正在输入哪一框；
      // 换成点缀色 + 加粗，一眼能看出当前输入框。
      focusedBorder: OutlineInputBorder(
        borderRadius: radius16,
        borderSide: BorderSide(color: palette.accent, width: 1.6),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: surface,
      selectedColor: scheme.primary.withValues(alpha: 0.16),
      checkmarkColor: scheme.primary,
      side: BorderSide(color: line),
      shape: const StadiumBorder(),
      labelStyle: TextStyle(
          fontFamily: font,
          fontFamilyFallback: _fallbackFonts,
          fontWeight: FontWeight.w600,
          color: ink),
      secondaryLabelStyle: TextStyle(
          fontFamily: font,
          fontFamilyFallback: _fallbackFonts,
          fontWeight: FontWeight.w600,
          color: scheme.primary),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected) ? scheme.onPrimary : null),
      trackColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected) ? scheme.primary : null),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: radius12),
      iconColor: scheme.primary,
      textColor: ink,
    ),
    dividerTheme: DividerThemeData(color: line, space: 1, thickness: 1),
    // 滚动条：离窗口边缘留 6px（不和拉伸窗口的边框抢鼠标），粗一点好抓。
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.hovered) ||
                  states.contains(WidgetState.dragged)
              ? 9
              : 6),
      radius: const Radius.circular(8),
      crossAxisMargin: 6,
      mainAxisMargin: 6,
      interactive: true,
      thumbColor: WidgetStateProperty.resolveWith((states) =>
          subtle.withValues(
              alpha: states.contains(WidgetState.dragged)
                  ? 0.7
                  : states.contains(WidgetState.hovered)
                      ? 0.55
                      : 0.35)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF26292F) : AppColors.ink,
      shape: RoundedRectangleBorder(borderRadius: radius16),
      contentTextStyle: TextStyle(
        fontFamily: font,
        fontFamilyFallback: _fallbackFonts,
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
      textStyle: TextStyle(
          fontFamily: font,
          fontFamilyFallback: _fallbackFonts,
          color: Colors.white,
          fontSize: 12),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        textStyle: WidgetStatePropertyAll(TextStyle(
            fontFamily: font,
            fontFamilyFallback: _fallbackFonts,
            fontSize: 13.5,
            fontWeight: FontWeight.w500)),
      ),
    ),
  );
}

/// 标题、大字一律衬线（两端都是）。
TextTheme _serifHeadlines(TextTheme theme) {
  TextStyle? serif(TextStyle? style) => style?.copyWith(
      fontFamily: serifFamily,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.2);
  return theme.copyWith(
    displayLarge: serif(theme.displayLarge),
    displayMedium: serif(theme.displayMedium),
    displaySmall: serif(theme.displaySmall),
    headlineLarge: serif(theme.headlineLarge),
    headlineMedium: serif(theme.headlineMedium),
    headlineSmall: serif(theme.headlineSmall),
    titleLarge: serif(theme.titleLarge),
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
        color: context.isDark ? Colors.white : const Color(0xFF0F1419),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Icon(Icons.all_inclusive_rounded,
          color: context.isDark ? const Color(0xFF0F1419) : Colors.white, size: size * 0.58),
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
  bool _decided = false;

  // 修复：原来列表每一行进场都会播放回弹动画，也不看系统有没有开"减弱动画"（无障碍设置）。
  // 开了减弱动画就直接定格在终态，不播放这个动画；放到 didChangeDependencies 里判断，
  // 因为 initState 阶段 MediaQuery 不一定能稳定取到。
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decided) return;
    _decided = true;
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduceMotion) {
      _controller.value = 1;
      return;
    }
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
        CurvedAnimation(parent: _controller, curve: _isDesktop ? Curves.easeOutBack : Curves.easeOutCubic);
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
  bool _hover = false;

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
      onEnter: (_) {
        if (widget.onTap != null) setState(() => _hover = true);
      },
      onExit: (_) => setState(() => _hover = false),
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: <Type, GestureRecognizerFactory>{
          TapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            () => TapGestureRecognizer(
              debugOwner: this,
              // Windows 鼠标默认 slop 仅 1px，轻微手抖（2–6px）即取消点击；
              // 统一放宽至 10px（与左栏鼠标拖拽阈值配合）彻底防吞点击。
              preAcceptSlopTolerance: 10.0,
              postAcceptSlopTolerance: 10.0,
            ),
            (TapGestureRecognizer instance) {
              instance.onTapDown = (_) => _set(true);
              instance.onTapUp = (_) => _set(false);
              instance.onTapCancel = () => _set(false);
              instance.onTap = widget.onTap;
            },
          ),
        },
        child: AnimatedScale(
          scale: _down ? widget.scale : (_hover ? 1.04 : 1),
          duration: Duration(milliseconds: _down ? 90 : 320),
          curve: _down ? Curves.easeOut : Curves.easeOutBack,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 设备头像：有图片显示圆形图片，没有就显示设备图标。
class DeviceAvatar extends StatelessWidget {
  const DeviceAvatar({
    required this.icon,
    this.bytes,
    this.size = 40,
    super.key,
  });

  final Uint8List? bytes;
  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final data = bytes;
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: context.chip, shape: BoxShape.circle),
      child: data == null
          ? Icon(icon, size: size * 0.5, color: context.subtle)
          // gaplessPlayback：换图/重建时保留上一帧，不会先空白再出现。
          : Image.memory(data,
              fit: BoxFit.cover, gaplessPlayback: true, width: size, height: size),
    );
  }
}


/// 统一空状态组件（审查反馈 11）：图标 + 标题 + 可选说明 + 可选按钮。
/// 之前各页各写一套（待办的最完整，课表只有一行字连按钮都没给），统一成这一个，
/// 之后新页面的空状态/出错态都用它，出错时传 onRetry 就会带「重试」按钮。
class EmptyState extends StatelessWidget {
  const EmptyState({
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
    this.onRetry,
    super.key,
  });

  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: context.subtle),
            const SizedBox(height: 14),
            Text(title,
                textAlign: TextAlign.center, style: context.sectionTitleStyle),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(message!,
                  textAlign: TextAlign.center, style: context.captionStyle),
            ],
            if (onAction != null && actionLabel != null) ...[
              const SizedBox(height: 16),
              FilledButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重试'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
