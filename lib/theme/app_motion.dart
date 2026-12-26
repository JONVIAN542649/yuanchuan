// v0.28 M2 (T-UI-03): 统一 Curve B 动效系统。
//
// - 位移 / 尺寸 / 缩放：Curve B = Cubic(0.22, 1.15, 0.36, 1.0)，300ms，带轻微回弹。
// - 透明度：Cubic(0.22, 1.0, 0.36, 1.0)，严格落在 0.0..1.0，避免 FadeTransition /
//   Opacity 收到 >1.0 的回弹值而抛断言。
// 全部组件都遵循系统「减弱动画」设置（MediaQuery.disableAnimationsOf）。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Curve B 时长：所有统一动效均为 300ms。
const Duration kMotionDuration = Duration(milliseconds: 300);

/// Curve B：用于位移 / 尺寸 / 缩放 / 滑动（允许轻微回弹）。
const Curve kMotionCurve = Cubic(0.22, 1.15, 0.36, 1.0);

/// Curve B 的透明度安全版本：输出严格限制在 0.0..1.0。
const Curve kMotionOpacityCurve = Cubic(0.22, 1.0, 0.36, 1.0);

/// 根据系统的「减弱动画」设置返回时长。
Duration motionDurationOf(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : kMotionDuration;

/// 根据系统的「减弱动画」设置返回动画曲线。
Curve motionCurveOf(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ? Curves.linear : kMotionCurve;

/// `AnimatedSwitcher` 的标准过渡：透明度用安全曲线，位移与缩放用 Curve B。
///
/// 传入的 [animation] 必须是线性的（`switchInCurve` / `switchOutCurve` 保持
/// [Curves.linear]），这样透明度与位移各自施加自己的曲线。
Widget motionSwitcherTransition(Widget child, Animation<double> animation) {
  final fade = animation.drive(CurveTween(curve: kMotionOpacityCurve));
  final motion = animation.drive(CurveTween(curve: kMotionCurve));
  return FadeTransition(
    opacity: fade,
    child: SlideTransition(
      position: Tween(begin: const Offset(0.015, 0), end: Offset.zero)
          .animate(motion),
      child: ScaleTransition(
        scale: Tween(begin: 0.985, end: 1.0).animate(motion),
        child: child,
      ),
    ),
  );
}

/// `AnimatedSwitcher` 的布局：只显示当前子节点，避免过渡期间新旧同文案节点并存。
Widget motionSwitcherLayoutBuilder(
  Widget? currentChild,
  List<Widget> previousChildren,
) {
  return Stack(
    alignment: Alignment.center,
    children: <Widget>[
      if (currentChild != null) currentChild,
    ],
  );
}

/// 统一的弹窗 / 浮层入口：300ms Curve B 缩放 + 滑动，透明度用安全曲线。
Future<T?> showMotionDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useSafeArea = true,
  RouteSettings? routeSettings,
}) {
  final disable = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: barrierLabel ??
        MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: barrierColor ?? Colors.black54,
    routeSettings: routeSettings,
    transitionDuration: disable ? Duration.zero : kMotionDuration,
    pageBuilder: (dialogContext, _, __) {
      final child = builder(dialogContext);
      return useSafeArea ? SafeArea(child: child) : child;
    },
    transitionBuilder: (dialogContext, animation, _, child) {
      if (disable || MediaQuery.disableAnimationsOf(dialogContext)) {
        return child;
      }
      final fade = animation.drive(CurveTween(curve: kMotionOpacityCurve));
      final motion = animation.drive(CurveTween(curve: kMotionCurve));
      return FadeTransition(
        opacity: fade,
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0).animate(motion),
          child: SlideTransition(
            position:
                Tween(begin: const Offset(0, 0.03), end: Offset.zero)
                    .animate(motion),
            child: child,
          ),
        ),
      );
    },
  );
}

/// 统一的页面路由：300ms Curve B 滑动 + 透明度安全淡入。
PageRoute<T> motionPageRoute<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  RouteSettings? settings,
  bool fullscreenDialog = false,
  Offset slideFrom = const Offset(0.04, 0),
}) {
  final disable = MediaQuery.disableAnimationsOf(context);
  return PageRouteBuilder<T>(
    settings: settings,
    fullscreenDialog: fullscreenDialog,
    transitionDuration: disable ? Duration.zero : kMotionDuration,
    reverseTransitionDuration: disable ? Duration.zero : kMotionDuration,
    pageBuilder: (routeContext, _, __) => builder(routeContext),
    transitionsBuilder: (routeContext, animation, secondary, child) {
      if (disable || MediaQuery.disableAnimationsOf(routeContext)) {
        return child;
      }
      final fade = animation.drive(CurveTween(curve: kMotionOpacityCurve));
      final motion = animation.drive(CurveTween(curve: kMotionCurve));
      return FadeTransition(
        opacity: fade,
        child: SlideTransition(
          position: Tween(begin: slideFrom, end: Offset.zero).animate(motion),
          child: child,
        ),
      );
    },
  );
}

/// v0.29 零重叠序列切页时长：旧页 90ms 退场并卸载，新页 180ms 淡入归位。
const Duration kSequentialPaneExitDuration = Duration(milliseconds: 90);
const Duration kSequentialPaneEnterDuration = Duration(milliseconds: 180);
const Curve kSequentialPaneEnterCurve = Cubic(0.22, 1.0, 0.36, 1.0);

/// v0.29 手机底栏 3 Tab 纯淡入时长（零位移、零叠字）。
const Duration kMobileTabFadeDuration = Duration(milliseconds: 120);

/// 零重叠序列切页组件（PC 主内容区 / 会话区）。
///
/// 当 [child] 的 key 变化时：
/// 1. 旧页先以 90ms（[Curves.easeIn]）`opacity: 1 -> 0`、`translateY: 0 -> -4px`
///    退场并彻底卸载；
/// 2. 卸载后才挂载新页，以 180ms（[kSequentialPaneEnterCurve]）
///    `opacity: 0 -> 1`、`translateY: 6px -> 0` 淡入归位。
///
/// 任意时刻树中最多只有一个 child（0ms 新旧重叠）；快速连续切换时只保留最新
/// 目标并在当前退场结束后直接切入，不会卡死。系统开启「减弱动画」时瞬间切换。
class SequentialPaneSwitcher extends StatefulWidget {
  const SequentialPaneSwitcher({required this.child, super.key});

  final Widget child;

  @override
  State<SequentialPaneSwitcher> createState() => _SequentialPaneSwitcherState();
}

class _SequentialPaneSwitcherState extends State<SequentialPaneSwitcher>
    with TickerProviderStateMixin {
  late final AnimationController _exitController;
  late final AnimationController _enterController;

  Widget? _current;
  Widget? _target;
  bool _exiting = false;
  bool _disableAnimations = false;

  @override
  void initState() {
    super.initState();
    _current = widget.child;
    _target = widget.child;
    _exitController = AnimationController(
      vsync: this,
      duration: kSequentialPaneExitDuration,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) _onExitComplete();
      });
    _enterController = AnimationController(
      vsync: this,
      duration: kSequentialPaneEnterDuration,
      value: 1,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disable = MediaQuery.disableAnimationsOf(context);
    if (disable && !_disableAnimations) {
      _finishImmediately();
    }
    _disableAnimations = disable;
  }

  void _finishImmediately() {
    _exitController.stop();
    _exitController.value = 0;
    _enterController.stop();
    _enterController.value = 1;
    _exiting = false;
    _current = _target ?? widget.child;
    _target = _current;
  }

  void _onExitComplete() {
    if (!mounted || !_exiting) return;
    setState(() {
      _current = _target;
      _exiting = false;
    });
    final current = _current;
    if (current == null) return;
    if (_disableAnimations) {
      _enterController.value = 1;
    } else {
      _enterController.forward(from: 0);
    }
  }

  @override
  void didUpdateWidget(covariant SequentialPaneSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.child;
    final nextKey = next.key;
    final currentKey = _current?.key;
    final previousTargetKey = _target?.key;
    _target = next;
    if (nextKey == previousTargetKey) {
      if (!_exiting) _current = next;
      return;
    }
    if (_disableAnimations || MediaQuery.disableAnimationsOf(context)) {
      _finishImmediately();
      return;
    }
    if (_exiting) {
      if (nextKey == currentKey) {
        // 退场途中又点回旧页：取消退场，直接保留旧页。
        _exitController.stop();
        _exitController.value = 0;
        _enterController.stop();
        _enterController.value = 1;
        _exiting = false;
        _current = next;
        _target = next;
      }
      // 否则旧页继续退场，卸载后只切到最新 _target。
      return;
    }
    // 稳定态或新页入场途中再次切页：先让当前页退场。
    _exiting = true;
    _enterController.stop();
    _enterController.value = 0;
    _exitController.forward(from: 0);
  }

  @override
  void dispose() {
    _exitController.dispose();
    _enterController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = _current;
    if (child == null) return const SizedBox.shrink();
    if (_exiting) {
      return Stack(
        fit: StackFit.expand,
        children: [
          AnimatedBuilder(
            animation: _exitController,
            child: child,
            builder: (context, child) {
              final t = Curves.easeIn
                  .transform(_exitController.value)
                  .clamp(0.0, 1.0)
                  .toDouble();
              return Opacity(
                opacity: 1 - t,
                child: Transform.translate(
                  offset: Offset(0, -4 * t),
                  child: child,
                ),
              );
            },
          ),
        ],
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedBuilder(
          animation: _enterController,
          child: child,
          builder: (context, child) {
            final t = kSequentialPaneEnterCurve
                .transform(_enterController.value)
                .clamp(0.0, 1.0)
                .toDouble();
            return Opacity(
              opacity: t,
              child: Transform.translate(
                offset: Offset(0, 6 * (1 - t)),
                child: child,
              ),
            );
          },
        ),
      ],
    );
  }
}

/// 手机底栏 3 Tab 的 120ms 纯淡入过渡。
///
/// 只做 [FadeTransition]（零位移）；外层 [IndexedStack] 保持三个 Tab 常驻，
/// 切换瞬间旧 Tab 立即隐藏、新 Tab 从透明淡入，因此不会出现新旧文字叠在一起。
class MobileTabFadeSwitcher extends StatefulWidget {
  const MobileTabFadeSwitcher({
    required this.index,
    required this.child,
    super.key,
  });

  final int index;
  final Widget child;

  @override
  State<MobileTabFadeSwitcher> createState() => _MobileTabFadeSwitcherState();
}

class _MobileTabFadeSwitcherState extends State<MobileTabFadeSwitcher>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _opacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: kMobileTabFadeDuration,
      value: 1,
    );
    _opacity = CurvedAnimation(parent: _controller, curve: Curves.easeOut);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(covariant MobileTabFadeSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index == oldWidget.index) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _opacity.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(opacity: _opacity, child: widget.child);
  }
}

/// 统一的按压反馈：按下缩小、松开以 Curve B 回弹。
///
/// 可以直接给按钮本体（传 [onTap]），也可以只包在已有可点击组件外层
/// （不传 [onTap]，仅用指针监听提供按压回弹，不抢手势）。
class MotionPressable extends StatefulWidget {
  const MotionPressable({
    required this.child,
    this.onTap,
    this.scale = 0.96,
    this.hoverScale = 1.0,
    super.key,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double scale;
  final double hoverScale;

  @override
  State<MotionPressable> createState() => _MotionPressableState();
}

class _MotionPressableState extends State<MotionPressable> {
  bool _down = false;
  bool _hover = false;

  void _setDown(bool value) {
    if (_down == value) return;
    setState(() => _down = value);
  }

  @override
  Widget build(BuildContext context) {
    final disable = MediaQuery.disableAnimationsOf(context);
    final scale = _down ? widget.scale : (_hover ? widget.hoverScale : 1.0);
    Widget content = AnimatedScale(
      scale: scale,
      duration: disable ? Duration.zero : kMotionDuration,
      curve: disable ? Curves.linear : kMotionCurve,
      child: widget.child,
    );
    if (widget.onTap != null) {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: content,
      );
    }
    content = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setDown(true),
      onPointerUp: (_) => _setDown(false),
      onPointerCancel: (_) => _setDown(false),
      child: content,
    );
    return MouseRegion(
      cursor: widget.onTap == null
          ? MouseCursor.defer
          : SystemMouseCursors.click,
      onEnter: (_) {
        if (widget.onTap != null && widget.hoverScale != 1.0) {
          setState(() => _hover = true);
        }
      },
      onExit: (_) {
        if (_hover) setState(() => _hover = false);
      },
      child: content,
    );
  }
}
