import 'package:flutter/widgets.dart';

/// 鼠标滚轮平滑滚动。
///
/// Flutter 在 Windows 上默认把滚轮的每一格直接“跳”过去（没有过渡），
/// 所以用滚轮滚列表会一顿一顿的；拖滚动条则是逐像素跟手，所以很顺。
/// 这里把滚轮的每一格改成一小段缓动动画，连续滚动时目标位置累加，
/// 不会断断续续。拖滚动条、触摸板、手机触摸都不受影响。
class SmoothScrollController extends ScrollController {
  SmoothScrollController({
    super.initialScrollOffset,
    super.keepScrollOffset,
    super.debugLabel,
  });

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) =>
      _SmoothScrollPosition(
        physics: physics,
        context: context,
        initialPixels: initialScrollOffset,
        keepScrollOffset: keepScrollOffset,
        oldPosition: oldPosition,
        debugLabel: debugLabel,
      );
}

class _SmoothScrollPosition extends ScrollPositionWithSingleContext {
  _SmoothScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  double? _target;

  @override
  void pointerScroll(double delta) {
    if (delta == 0) return;
    // 上一段动画还没走完时，在它的终点上继续累加：连续滚动不会“回弹”。
    final base = _target != null && isScrollingNotifier.value ? _target! : pixels;
    final next = (base + delta).clamp(minScrollExtent, maxScrollExtent);
    if ((next - pixels).abs() < 0.5) return;
    _target = next;
    // T51 修复：用户原话要求"所有涉及滑动滚轮的页面，滚动间隔统一改为 0.05s"，
    // 这里就是那个滚动间隔——从 150ms 改成 50ms，滚轮响应更跟手，动画也更短促。
    animateTo(next,
        duration: const Duration(milliseconds: 50),
        curve: Curves.easeOutCubic);
  }
}
