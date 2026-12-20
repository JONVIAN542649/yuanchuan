import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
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

  @override
  void pointerScroll(double delta) => _wheel(this, delta);
}

final _targets = Expando<double>();
double wheelStep(double delta, double viewport) {
  final limit = (viewport * .18).clamp(1.0, 120.0);
  return delta.clamp(-limit, limit);
}

void _wheel(ScrollPosition p, double delta) {
  if (delta == 0) {
    p.jumpTo(p.pixels);
    return;
  }
  final base =
      p.isScrollingNotifier.value ? (_targets[p] ?? p.pixels) : p.pixels;
  final next = (base + wheelStep(delta, p.viewportDimension))
      .clamp(p.minScrollExtent, p.maxScrollExtent);
  _targets[p] = next;
  if ((next - p.pixels).abs() < .5) return;
  p.animateTo(next,
      duration: const Duration(milliseconds: 150), curve: Curves.easeOutCubic);
}

/// Resolve vertical wheel events on the innermost eligible viewport. Keep
/// horizontal input, trackpad gestures and text selection on Flutter's path.
class DesktopBinding extends WidgetsFlutterBinding {
  @override
  void dispatchEvent(PointerEvent event, HitTestResult? hitTestResult) {
    if (event is PointerScrollEvent &&
        hitTestResult != null &&
        event.scrollDelta.dy != 0 &&
        !platformDispatcher.accessibilityFeatures.disableAnimations) {
      for (final hit in hitTestResult.path) {
        final target = hit.target;
        if (target is! RenderViewportBase) continue;
        final p = target.offset;
        if (p is! ScrollPosition ||
            !p.hasContentDimensions ||
            p.axis != Axis.vertical ||
            !p.physics.shouldAcceptUserOffset(p)) {
          continue;
        }
        final delta = event.scrollDelta.dy *
            (p.axisDirection == AxisDirection.up ? -1 : 1);
        if ((delta > 0 && p.extentAfter <= 0) ||
            (delta < 0 && p.extentBefore <= 0)) {
          continue;
        }
        pointerSignalResolver.register(event, (_) => _wheel(p, delta));
        break;
      }
    }
    super.dispatchEvent(event, hitTestResult);
  }
}
