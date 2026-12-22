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
