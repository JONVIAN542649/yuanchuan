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

enum _Drag { none, create, move, handle, annotate }

enum _EditTool { pen, rect, arrow, text }

sealed class _Annotation {
  const _Annotation(this.color);
  final Color color;
}

class _PenAnnotation extends _Annotation {
  const _PenAnnotation(super.color, this.points);
  final List<Offset> points;
}

class _RectAnnotation extends _Annotation {
  const _RectAnnotation(super.color, this.start, this.end);
  final Offset start;
  final Offset end;
}

class _ArrowAnnotation extends _Annotation {
  const _ArrowAnnotation(super.color, this.start, this.end);
  final Offset start;
  final Offset end;
}

class _TextAnnotation extends _Annotation {
  const _TextAnnotation(super.color, this.position, this.text);
  final Offset position;
  final String text;
}

const List<Color> _editColors = [
  Color(0xFFE53935),
  Color(0xFF111111),
  Color(0xFFFFFFFF),
  Color(0xFF1E88E5),
];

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

  bool _editing = false;
  _EditTool _tool = _EditTool.pen;
  Color _editColor = _editColors.first;
  final List<_Annotation> _annotations = [];
  _Annotation? _draft;
  Offset? _textAnchor;
  DateTime? _lastTextCommitAt;
  final _textBoxKey = GlobalKey();
  final _textController = TextEditingController();
  final _textFocus = FocusNode();
  final _annoTick = ValueNotifier<int>(0);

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
    _textController.dispose();
    _textFocus.dispose();
    _annoTick.dispose();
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
    if (_editing && r.contains(p)) {
      return _tool == _EditTool.text
          ? SystemMouseCursors.text
          : SystemMouseCursors.precise;
    }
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

  bool _isInsideTextBox(Offset globalPosition) {
    final render = _textBoxKey.currentContext?.findRenderObject();
    if (render is! RenderBox || !render.attached) return false;
    final local = render.globalToLocal(globalPosition);
    return (Offset.zero & render.size).contains(local);
  }

  void _shiftAnnotations(Offset delta) {
    if (delta == Offset.zero || _annotations.isEmpty) return;
    for (var i = 0; i < _annotations.length; i++) {
      final a = _annotations[i];
      if (a is _PenAnnotation) {
        _annotations[i] = _PenAnnotation(
          a.color,
          [for (final pt in a.points) pt + delta],
        );
      } else if (a is _RectAnnotation) {
        _annotations[i] = _RectAnnotation(a.color, a.start + delta, a.end + delta);
      } else if (a is _ArrowAnnotation) {
        _annotations[i] = _ArrowAnnotation(a.color, a.start + delta, a.end + delta);
      } else if (a is _TextAnnotation) {
        _annotations[i] = _TextAnnotation(a.color, a.position + delta, a.text);
      }
    }
    _annoTick.value++;
  }

  void _commitPendingText() {
    final anchor = _textAnchor;
    final text = _textController.text.trim();
    if (anchor != null && text.isNotEmpty) {
      _annotations.add(_TextAnnotation(_editColor, anchor, text));
      _annoTick.value++;
    }
    _textAnchor = null;
    _lastTextCommitAt = DateTime.now();
    _textController.clear();
    _focus.requestFocus();
    setState(() {});
  }

  void _undoAnnotation() {
    if (_textAnchor != null) {
      setState(() {
        _textAnchor = null;
        _textController.clear();
      });
      _focus.requestFocus();
      return;
    }
    if (_annotations.isEmpty) return;
    _annotations.removeLast();
    _annoTick.value++;
    setState(() {});
  }

  void _onDown(PointerDownEvent e) {
    if (e.buttons != kPrimaryButton || _busy) return;
    if (_textAnchor != null && _isInsideTextBox(e.position)) {
      // Allow clicking/selecting inside the active text box without clearing it.
      return;
    }
    final p = e.localPosition;
    _dragOrigin = p;
    _moved = false;
    final sel = _selection;
    if (_editing && sel != null && sel.contains(p)) {
      if (_tool == _EditTool.text) {
        if (_textAnchor != null) _commitPendingText();
        setState(() => _textAnchor = p);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _textFocus.requestFocus();
        });
        return;
      }
      _drag = _Drag.annotate;
      _draft = switch (_tool) {
        _EditTool.pen => _PenAnnotation(_editColor, [p]),
        _EditTool.rect => _RectAnnotation(_editColor, p, p),
        _EditTool.arrow => _ArrowAnnotation(_editColor, p, p),
        _EditTool.text => null,
      };
      _annoTick.value++;
      return;
    }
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
    if (_drag == _Drag.annotate) {
      final sel = _selection;
      if (sel == null) return;
      final clamped = _clampTo(sel, p);
      final current = _draft;
      if (current is _PenAnnotation) {
        current.points.add(clamped);
      } else if (current is _RectAnnotation) {
        _draft = _RectAnnotation(current.color, current.start, clamped);
      } else if (current is _ArrowAnnotation) {
        _draft = _ArrowAnnotation(current.color, current.start, clamped);
      }
      _annoTick.value++;
      return;
    }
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
        final oldSelection = _selection;
        _selection = r;
        if (oldSelection != null) {
          _shiftAnnotations(r.topLeft - oldSelection.topLeft);
        }
        break;
      case _Drag.handle:
        _selection = _resize(_dragStartRect, _handle, _clampTo(bounds, p));
        break;
      case _Drag.annotate:
      case _Drag.none:
        break;
    }
    _publish(p);
  }

  void _onUp(PointerUpEvent e) {
    final drag = _drag;
    _drag = _Drag.none;
    if (drag == _Drag.annotate) {
      final done = _draft;
      _draft = null;
      if (done != null) {
        _annotations.add(done);
        _annoTick.value++;
      }
      setState(() {});
      return;
    }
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

  Future<Uint8List?> _renderEditedPng(
      ui.Image image, Rect logicalRect, double dpr) async {
    if (_annotations.isEmpty) return null;
    final src = Rect.fromLTRB(
      logicalRect.left * dpr,
      logicalRect.top * dpr,
      logicalRect.right * dpr,
      logicalRect.bottom * dpr,
    ).intersect(
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    );
    final w = src.width.round();
    final h = src.height.round();
    if (w <= 0 || h <= 0) return null;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImageRect(
      image,
      src,
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Paint()..filterQuality = FilterQuality.none,
    );
    canvas.save();
    canvas.translate(-src.left, -src.top);
    canvas.scale(dpr, dpr);
    for (final a in _annotations) {
      _paintAnnotation(canvas, a);
    }
    canvas.restore();
    final rendered = await recorder.endRecording().toImage(w, h);
    final png = await rendered.toByteData(format: ui.ImageByteFormat.png);
    rendered.dispose();
    return png?.buffer.asUint8List();
  }

  Future<void> _finish({required bool send}) async {
    if (_busy) return;
    if (_textAnchor != null) _commitPendingText();
    final rect = _selection;
    if (rect == null) return;
    _busy = true;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final image = widget.appState.screenshotImage;
    final editedPng =
        image != null ? await _renderEditedPng(image, rect, dpr) : null;
    await widget.appState.finishScreenshot(
      Rect.fromLTRB(
          rect.left * dpr, rect.top * dpr, rect.right * dpr, rect.bottom * dpr),
      send: send,
      editedPng: editedPng,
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
          if (_textAnchor != null) {
            setState(() {
              _textAnchor = null;
              _textController.clear();
            });
            return KeyEventResult.handled;
          }
          _cancel();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.keyZ &&
            HardwareKeyboard.instance.isControlPressed) {
          _undoAnnotation();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) {
          final committedRecently = _lastTextCommitAt != null &&
              DateTime.now().difference(_lastTextCommitAt!) <
                  const Duration(milliseconds: 200);
          if (_textAnchor != null || _textFocus.hasFocus || committedRecently) {
            return KeyEventResult.handled;
          }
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
                  if (sel != null)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ClipRect(
                          clipper: _RectClipper(sel),
                          child: CustomPaint(
                            painter: _AnnotationPainter(
                              _annoTick,
                              _annotations,
                              () => _draft,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_textAnchor != null)
                    Positioned(
                      left: _textAnchor!.dx.clamp(8.0, size.width - 180.0),
                      top: _textAnchor!.dy.clamp(8.0, size.height - 44.0),
                      child: Material(
                        key: _textBoxKey,
                        color: Colors.white,
                        elevation: 4,
                        borderRadius: BorderRadius.circular(4),
                        child: SizedBox(
                          width: 170,
                          child: TextField(
                            controller: _textController,
                            focusNode: _textFocus,
                            autofocus: true,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: _editColor == Colors.white
                                  ? Colors.black
                                  : _editColor,
                            ),
                            decoration: const InputDecoration(
                              isDense: true,
                              hintText: '输入文字，回车确认',
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              border: InputBorder.none,
                            ),
                            onSubmitted: (_) => _commitPendingText(),
                          ),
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
                          ? math.max(8, sel.bottom - (_editing ? 92 : 48))
                          : sel.bottom + 8,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_editing) ...[
                            _EditBar(
                              tool: _tool,
                              color: _editColor,
                              canUndo:
                                  _annotations.isNotEmpty || _textAnchor != null,
                              onSelectTool: (t) => setState(() {
                                if (_textAnchor != null) _commitPendingText();
                                _tool = t;
                              }),
                              onSelectColor: (c) =>
                                  setState(() => _editColor = c),
                              onUndo: _undoAnnotation,
                            ),
                            const SizedBox(height: 6),
                          ],
                          _Toolbar(
                            editing: _editing,
                            hotkey: widget.appState.mouseHotkey != 0
                                ? '截图键'
                                : widget.appState.screenshotHotkeyLabel,
                            onEdit: () => setState(() {
                              if (_textAnchor != null) _commitPendingText();
                              _editing = !_editing;
                            }),
                            onCopy: () => _finish(send: false),
                            onSend: () => _finish(send: true),
                          ),
                        ],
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
    required this.editing,
    required this.hotkey,
    required this.onEdit,
    required this.onCopy,
    required this.onSend,
  });

  final bool editing;
  final String hotkey;
  final VoidCallback onEdit;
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
            icon: Icons.edit_outlined,
            label: editing ? '完成编辑' : '编辑',
            active: editing,
            onTap: onEdit,
          ),
          _ToolButton(
            icon: Icons.content_copy_rounded,
            label: '复制（再按一次 $hotkey）',
            onTap: onCopy,
          ),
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

class _EditBar extends StatelessWidget {
  const _EditBar({
    required this.tool,
    required this.color,
    required this.canUndo,
    required this.onSelectTool,
    required this.onSelectColor,
    required this.onUndo,
  });

  final _EditTool tool;
  final Color color;
  final bool canUndo;
  final ValueChanged<_EditTool> onSelectTool;
  final ValueChanged<Color> onSelectColor;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(6),
        boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 10)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ToolButton(
            icon: Icons.brush_outlined,
            label: '画笔',
            active: tool == _EditTool.pen,
            onTap: () => onSelectTool(_EditTool.pen),
          ),
          _ToolButton(
            icon: Icons.crop_square_rounded,
            label: '矩形',
            active: tool == _EditTool.rect,
            onTap: () => onSelectTool(_EditTool.rect),
          ),
          _ToolButton(
            icon: Icons.arrow_outward_rounded,
            label: '箭头',
            active: tool == _EditTool.arrow,
            onTap: () => onSelectTool(_EditTool.arrow),
          ),
          _ToolButton(
            icon: Icons.text_fields_rounded,
            label: '文字',
            active: tool == _EditTool.text,
            onTap: () => onSelectTool(_EditTool.text),
          ),
          Container(
            width: 1,
            height: 18,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            color: const Color(0xFFE0E0E0),
          ),
          for (final c in _editColors)
            GestureDetector(
              onTap: () => onSelectColor(c),
              child: Container(
                width: 16,
                height: 16,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: c,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: color == c
                        ? AppColors.ink
                        : const Color(0xFFBDBDBD),
                    width: color == c ? 2 : 1,
                  ),
                ),
              ),
            ),
          Container(
            width: 1,
            height: 18,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            color: const Color(0xFFE0E0E0),
          ),
          _ToolButton(
            icon: Icons.undo_rounded,
            label: '撤销（Ctrl+Z）',
            onTap: canUndo ? onUndo : () {},
          ),
        ],
      ),
    );
  }
}

class _RectClipper extends CustomClipper<Rect> {
  const _RectClipper(this.rect);
  final Rect rect;

  @override
  Rect getClip(Size size) => rect;

  @override
  bool shouldReclip(_RectClipper old) => old.rect != rect;
}

class _AnnotationPainter extends CustomPainter {
  _AnnotationPainter(this.tick, this.items, this.draft) : super(repaint: tick);

  final ValueNotifier<int> tick;
  final List<_Annotation> items;
  final _Annotation? Function() draft;

  @override
  void paint(Canvas canvas, Size size) {
    for (final a in items) {
      _paintAnnotation(canvas, a);
    }
    final d = draft();
    if (d != null) _paintAnnotation(canvas, d);
  }

  @override
  bool shouldRepaint(_AnnotationPainter old) => true;
}

void _paintAnnotation(Canvas canvas, _Annotation annotation) {
  final paint = Paint()
    ..color = annotation.color
    ..strokeWidth = 2.6
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  if (annotation is _PenAnnotation) {
    if (annotation.points.length < 2) {
      if (annotation.points.isNotEmpty) {
        canvas.drawCircle(
          annotation.points.first,
          1.5,
          Paint()..color = annotation.color,
        );
      }
      return;
    }
    final path = Path()
      ..moveTo(annotation.points.first.dx, annotation.points.first.dy);
    for (var i = 1; i < annotation.points.length; i++) {
      path.lineTo(annotation.points[i].dx, annotation.points[i].dy);
    }
    canvas.drawPath(path, paint);
  } else if (annotation is _RectAnnotation) {
    canvas.drawRect(Rect.fromPoints(annotation.start, annotation.end), paint);
  } else if (annotation is _ArrowAnnotation) {
    canvas.drawLine(annotation.start, annotation.end, paint);
    final delta = annotation.end - annotation.start;
    if (delta.distance > 4) {
      final angle = math.atan2(delta.dy, delta.dx);
      const head = 12.0;
      const spread = 0.45;
      final p1 = annotation.end -
          Offset(
            head * math.cos(angle - spread),
            head * math.sin(angle - spread),
          );
      final p2 = annotation.end -
          Offset(
            head * math.cos(angle + spread),
            head * math.sin(angle + spread),
          );
      canvas.drawLine(annotation.end, p1, paint);
      canvas.drawLine(annotation.end, p2, paint);
    }
  } else if (annotation is _TextAnnotation) {
    final tp = TextPainter(
      text: TextSpan(
        text: annotation.text,
        style: TextStyle(
          color: annotation.color,
          fontSize: 16,
          fontWeight: FontWeight.w600,
          shadows: [
            Shadow(
              color: annotation.color == Colors.black
                  ? Colors.white70
                  : Colors.black54,
              blurRadius: 2,
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, annotation.position);
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: Pressable(
        scale: 0.9,
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 1),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: active ? const Color(0xFFEDEDED) : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Icon(icon, size: 19, color: AppColors.ink),
        ),
      ),
    );
  }
}
