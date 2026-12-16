import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart';

import '../services/app_state.dart';
import '../theme/app_theme.dart';

/// 微信式截图。
///
/// - 进入后鼠标移到哪个窗口就自动框住哪个窗口（窗口边框在截图那一刻一次性
///   记录好，移动鼠标只做内存里的矩形命中，不做实时探测，不会拖慢电脑）。
/// - 单击：确定当前吸附的窗口；按住拖动：自由框选。
/// - 选好后：拖框内移动、拖 8 个手柄调整大小。
/// - 完成：再按一次截图键（键盘快捷键或鼠标侧键，进来用的哪个都行）= 复制；
///   Enter = 直接发给手机；双击框内 = 发送。
/// - 右键：有选区时清除重选，没有选区时退出；Esc 直接退出。
/// - 跟随鼠标的放大镜显示坐标与颜色。
class ScreenshotOverlay extends StatefulWidget {
  const ScreenshotOverlay({required this.appState, super.key});

  final AppState appState;

  @override
  State<ScreenshotOverlay> createState() => _ScreenshotOverlayState();
}

enum _Drag { none, create, move, handle }

class _ScreenshotOverlayState extends State<ScreenshotOverlay> {
  final _focus = FocusNode();

  /// 画面状态放进 notifier，只重绘画布，不重建整棵树。
  final _view = ValueNotifier<_ViewState>(const _ViewState());

  Rect? _selection; // 已确定的选区（逻辑像素）
  Rect? _snap; // 未确定选区前，鼠标下的窗口
  _Drag _drag = _Drag.none;
  Offset _dragOrigin = Offset.zero;
  Rect _dragStartRect = Rect.zero;
  int _handle = -1;
  bool _moved = false;
  bool _busy = false;
  List<Rect> _windows = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focus.requestFocus();
      final dpr = MediaQuery.devicePixelRatioOf(context);
      _windows = [
        for (final r in widget.appState.screenshotWindows)
          Rect.fromLTRB(r.left / dpr, r.top / dpr, r.right / dpr, r.bottom / dpr),
      ];
    });
    widget.appState.onScreenshotKeyAgain = _onKeyAgain;
  }

  /// 再按一次截图键：有选区就复制并退出；还没框选就复制鼠标下吸附的窗口。
  void _onKeyAgain() {
    if (_busy) return;
    _selection ??= _snap;
    if (_selection == null) {
      _cancel();
      return;
    }
    unawaited(_finish(send: false));
  }

  @override
  void dispose() {
    if (widget.appState.onScreenshotKeyAgain == _onKeyAgain) {
      widget.appState.onScreenshotKeyAgain = null;
    }
    _focus.dispose();
    _view.dispose();
    _frameView.dispose();
    _cursorNotifier.dispose();
    super.dispose();
  }

  final _frameView = ValueNotifier<_ViewState>(const _ViewState());

  void _publish(Offset? cursor) {
    final frame = _ViewState(
      selection: _selection,
      snap: _selection == null ? _snap : null,
      dragging: _drag != _Drag.none,
    );
    final old = _frameView.value;
    if (old.selection != frame.selection ||
        old.snap != frame.snap ||
        old.dragging != frame.dragging) {
      _frameView.value = frame;
    }
    _view.value = _ViewState(
      selection: _selection,
      snap: _selection == null ? _snap : null,
      cursor: cursor,
      dragging: _drag != _Drag.none,
    );
  }

  Rect _fullScreen() => Offset.zero & MediaQuery.sizeOf(context);

  /// Z 序靠前的窗口优先；都不命中就是整个屏幕。
  Rect _windowAt(Offset point) {
    for (final rect in _windows) {
      if (rect.contains(point)) return rect;
    }
    return _fullScreen();
  }

  List<Offset> _handles(Rect r) => [
        r.topLeft,
        r.topCenter,
        r.topRight,
        r.centerRight,
        r.bottomRight,
        r.bottomCenter,
        r.bottomLeft,
        r.centerLeft,
      ];

  int _hitHandle(Offset p) {
    final r = _selection;
    if (r == null) return -1;
    final list = _handles(r);
    for (var i = 0; i < list.length; i++) {
      if ((list[i] - p).distance <= 9) return i;
    }
    return -1;
  }

  MouseCursor _cursorFor(Offset p) {
    final r = _selection;
    if (r == null) return SystemMouseCursors.precise;
    switch (_hitHandle(p)) {
      case 0:
      case 4:
        return SystemMouseCursors.resizeUpLeftDownRight;
      case 2:
      case 6:
        return SystemMouseCursors.resizeUpRightDownLeft;
      case 1:
      case 5:
        return SystemMouseCursors.resizeUpDown;
      case 3:
      case 7:
        return SystemMouseCursors.resizeLeftRight;
    }
    return r.contains(p) ? SystemMouseCursors.move : SystemMouseCursors.precise;
  }

  MouseCursor _cursor = SystemMouseCursors.precise;

  void _onHover(PointerHoverEvent e) {
    final p = e.localPosition;
    if (_selection == null) _snap = _windowAt(p);
    final next = _cursorFor(p);
    if (next != _cursor) {
      _cursor = next;
      _cursorNotifier.value = next;
    }
    _publish(p);
  }

  final _cursorNotifier =
      ValueNotifier<MouseCursor>(SystemMouseCursors.precise);

  void _onDown(PointerDownEvent e) {
    if (e.buttons != kPrimaryButton || _busy) return;
    final p = e.localPosition;
    _dragOrigin = p;
    _moved = false;
    final sel = _selection;
    if (sel != null) {
      _handle = _hitHandle(p);
      if (_handle >= 0) {
        _drag = _Drag.handle;
      } else if (sel.contains(p)) {
        _drag = _Drag.move;
      } else {
        // 微信行为：选区外按下不重选，避免误触丢掉选区。
        _drag = _Drag.none;
        return;
      }
      _dragStartRect = sel;
    } else {
      _drag = _Drag.create;
    }
    _publish(p);
  }

  void _onMove(PointerMoveEvent e) {
    if (_drag == _Drag.none) return;
    final p = e.localPosition;
    // 以前要先拖 3 像素才开始画框，手感像“粘”住了；现在 1 像素就跟手。
    if ((p - _dragOrigin).distance >= 1) _moved = true;
    if (!_moved) return;
    final bounds = _fullScreen();
    switch (_drag) {
      case _Drag.create:
        _selection = Rect.fromPoints(_clampTo(bounds, _dragOrigin),
            _clampTo(bounds, p));
        break;
      case _Drag.move:
        final delta = p - _dragOrigin;
        var r = _dragStartRect.shift(delta);
        final dx = r.left < 0
            ? -r.left
            : (r.right > bounds.right ? bounds.right - r.right : 0.0);
        final dy = r.top < 0
            ? -r.top
            : (r.bottom > bounds.bottom ? bounds.bottom - r.bottom : 0.0);
        r = r.shift(Offset(dx, dy));
        _selection = r;
        break;
      case _Drag.handle:
        _selection = _resize(_dragStartRect, _handle, _clampTo(bounds, p));
        break;
      case _Drag.none:
        break;
    }
    _publish(p);
  }

  void _onUp(PointerUpEvent e) {
    final drag = _drag;
    _drag = _Drag.none;
    if (drag == _Drag.create && !_moved) {
      // 单击 = 选中当前吸附的窗口。
      _selection = _snap ?? _windowAt(e.localPosition);
    }
    final sel = _selection;
    if (sel != null && (sel.width < 3 || sel.height < 3)) _selection = null;
    setState(() {}); // 工具栏显隐
    _publish(e.localPosition);
  }

  Offset _clampTo(Rect b, Offset p) =>
      Offset(p.dx.clamp(b.left, b.right), p.dy.clamp(b.top, b.bottom));

  Rect _resize(Rect r, int h, Offset p) {
    var l = r.left, t = r.top, rt = r.right, b = r.bottom;
    if (h == 0 || h == 6 || h == 7) l = p.dx;
    if (h == 2 || h == 3 || h == 4) rt = p.dx;
    if (h == 0 || h == 1 || h == 2) t = p.dy;
    if (h == 4 || h == 5 || h == 6) b = p.dy;
    return Rect.fromLTRB(
        math.min(l, rt), math.min(t, b), math.max(l, rt), math.max(t, b));
  }

  void _onRightClick() {
    if (_busy) return;
    if (_selection != null) {
      setState(() => _selection = null);
      _publish(_view.value.cursor);
    } else {
      _cancel();
    }
  }

  Future<void> _finish({required bool send}) async {
    if (_busy) return;
    final rect = _selection;
    if (rect == null) return;
    _busy = true;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    await widget.appState.finishScreenshot(
      Rect.fromLTRB(
          rect.left * dpr, rect.top * dpr, rect.right * dpr, rect.bottom * dpr),
      send: send,
    );
  }

  Future<void> _cancel() async {
    if (_busy) return;
    _busy = true;
    await widget.appState.finishScreenshot(null);
  }

  @override
  Widget build(BuildContext context) {
    final image = widget.appState.screenshotImage;
    if (image == null) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final sel = _selection;
    final showToolbar = sel != null && _drag == _Drag.none;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.escape) {
          _cancel();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) {
          _selection ??= _snap;
          _finish(send: true);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Material(
        color: Colors.black,
        child: ValueListenableBuilder<MouseCursor>(
          valueListenable: _cursorNotifier,
          builder: (context, cursor, child) => MouseRegion(
            cursor: cursor,
            onHover: _onHover,
            child: child,
          ),
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _onDown,
            onPointerMove: _onMove,
            onPointerUp: _onUp,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onSecondaryTap: _onRightClick,
              onDoubleTapDown: (d) {
                final r = _selection;
                if (r != null && r.contains(d.localPosition)) {
                  _finish(send: true);
                }
              },
              onDoubleTap: () {},
              child: Stack(
                children: [
                  // 冻结画面只画一次，单独一层，不随鼠标重绘。
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: RawImage(
                          image: image,
                          fit: BoxFit.fill,
                          filterQuality: FilterQuality.none),
                    ),
                  ),
                  // 遮罩和选框只在选区变化时重画；放大镜单独一层跟着鼠标走，
                  // 鼠标移动时不再把整屏遮罩重画一遍。
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _OverlayPainter(_frameView, image, dpr),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _LoupePainter(_view, image, dpr),
                      ),
                    ),
                  ),
                  if (showToolbar)
                    Positioned(
                      right: math.max(8, size.width - sel.right),
                      top: sel.bottom + 52 > size.height
                          ? math.max(8, sel.bottom - 48)
                          : sel.bottom + 8,
                      child: _Toolbar(
                        hotkey: widget.appState.mouseHotkey != 0
                            ? '截图键'
                            : widget.appState.screenshotHotkeyLabel,
                        onCancel: _cancel,
                        onCopy: () => _finish(send: false),
                        onSend: () => _finish(send: true),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

@immutable
class _ViewState {
  const _ViewState({
    this.selection,
    this.snap,
    this.cursor,
    this.dragging = false,
  });

  final Rect? selection;
  final Rect? snap;
  final Offset? cursor;
  final bool dragging;
}

class _OverlayPainter extends CustomPainter {
  _OverlayPainter(this.view, this.image, this.dpr) : super(repaint: view);

  final ValueNotifier<_ViewState> view;
  final ui.Image image;
  final double dpr;

  static const _frame = Color(0xFF000000);

  @override
  void paint(Canvas canvas, Size size) {
    final state = view.value;
    final rect = state.selection ?? state.snap;
    final mask = Paint()..color = const Color(0x80000000);
    final full = Offset.zero & size;
    if (rect == null) {
      canvas.drawRect(full, mask);
    } else {
      canvas.drawPath(
        Path.combine(
            ui.PathOperation.difference, Path()..addRect(full),
            Path()..addRect(rect)),
        mask,
      );
      // 黑色主框 + 外侧 1px 白描边：深色背景上也看得清。
      canvas.drawRect(
          rect.inflate(1.5),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = const Color(0xCCFFFFFF));
      canvas.drawRect(
          rect,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = state.selection != null ? 2 : 3
            ..color = _frame);
      if (state.selection != null) _paintHandles(canvas, rect);
      _paintSizeLabel(canvas, rect, size);
    }
  }

  void _paintHandles(Canvas canvas, Rect r) {
    final fill = Paint()..color = _frame;
    final edge = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final p in [
      r.topLeft,
      r.topCenter,
      r.topRight,
      r.centerRight,
      r.bottomRight,
      r.bottomCenter,
      r.bottomLeft,
      r.centerLeft,
    ]) {
      final h = Rect.fromCenter(center: p, width: 7, height: 7);
      canvas.drawRect(h, fill);
      canvas.drawRect(h, edge);
    }
  }

  void _paintSizeLabel(Canvas canvas, Rect r, Size size) {
    final text = '${(r.width * dpr).round()} × ${(r.height * dpr).round()}';
    final tp = TextPainter(
      text: TextSpan(
          text: text,
          style: const TextStyle(
              color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
      textDirection: TextDirection.ltr,
    )..layout();
    final box = Rect.fromLTWH(
        r.left, r.top - tp.height - 10 < 0 ? r.top + 4 : r.top - tp.height - 10,
        tp.width + 14, tp.height + 6);
    canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(4)),
        Paint()..color = const Color(0xD9000000));
    tp.paint(canvas, box.topLeft + const Offset(7, 3));
  }

  /// 放大镜：取光标周围 15×15 物理像素放大 8 倍，附坐标与 RGB。
  void _paintMagnifier(Canvas canvas, Offset c, Size size) {
    const cells = 15;
    const zoom = 8.0;
    const box = cells * zoom; // 120
    const infoH = 40.0;
    var left = c.dx + 20;
    var top = c.dy + 20;
    if (left + box > size.width) left = c.dx - 20 - box;
    if (top + box + infoH > size.height) top = c.dy - 20 - box - infoH;
    final dst = Rect.fromLTWH(left, top, box, box);
    final px = (c.dx * dpr).floorToDouble();
    final py = (c.dy * dpr).floorToDouble();
    final src = Rect.fromLTWH(px - cells ~/ 2, py - cells ~/ 2,
        cells.toDouble(), cells.toDouble());
    canvas.drawRect(dst.inflate(1), Paint()..color = Colors.black);
    canvas.drawImageRect(
        image, src, dst, Paint()..filterQuality = FilterQuality.none);
    final cross = Paint()
      ..color = const Color(0x8C000000)
      ..strokeWidth = zoom;
    canvas.drawLine(Offset(dst.left, dst.center.dy),
        Offset(dst.right, dst.center.dy), cross);
    canvas.drawLine(Offset(dst.center.dx, dst.top),
        Offset(dst.center.dx, dst.bottom), cross);
    canvas.drawRect(
        Rect.fromCenter(center: dst.center, width: zoom, height: zoom),
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
    final info = Rect.fromLTWH(left - 1, dst.bottom + 1, box + 2, infoH);
    canvas.drawRect(info, Paint()..color = const Color(0xE6000000));
    final tp = TextPainter(
      text: TextSpan(
        text: '(${px.toInt()}, ${py.toInt()})\n截图键 复制 · Enter 发送 · Esc 退出',
        style: const TextStyle(color: Colors.white, fontSize: 11, height: 1.45),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: box - 8);
    tp.paint(canvas, info.topLeft + const Offset(6, 4));
  }

  @override
  bool shouldRepaint(_OverlayPainter old) =>
      old.image != image || old.dpr != dpr || old.view != view;
}

/// 只画放大镜（跟着鼠标走的那一小块）。
class _LoupePainter extends CustomPainter {
  _LoupePainter(this.view, this.image, this.dpr) : super(repaint: view);

  final ValueNotifier<_ViewState> view;
  final ui.Image image;
  final double dpr;

  @override
  void paint(Canvas canvas, Size size) {
    final state = view.value;
    final cursor = state.cursor;
    if (cursor != null && (state.selection == null || state.dragging)) {
      _OverlayPainter(view, image, dpr)._paintMagnifier(canvas, cursor, size);
    }
  }

  @override
  bool shouldRepaint(_LoupePainter old) =>
      old.image != image || old.dpr != dpr || old.view != view;
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.hotkey,
    required this.onCancel,
    required this.onCopy,
    required this.onSend,
  });

  final String hotkey;
  final VoidCallback onCancel;
  final VoidCallback onCopy;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(6),
        boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 10)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ToolButton(
              icon: Icons.close_rounded, label: '退出截图（Esc）', onTap: onCancel),
          _ToolButton(
              icon: Icons.content_copy_rounded,
              label: '复制（再按一次 $hotkey）',
              onTap: onCopy),
          const SizedBox(width: 4),
          Tooltip(
            message: '发给手机（Enter）',
            child: Pressable(
            scale: 0.95,
            onTap: onSend,
            child: Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.ink,
                borderRadius: BorderRadius.circular(4),
              ),
              child: const Text('发送',
                  style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 13)),
            ),
          ),
          ),
          const SizedBox(width: 2),
        ],
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: Pressable(
        scale: 0.9,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
          child: Icon(icon, size: 19, color: AppColors.ink),
        ),
      ),
    );
  }
}
