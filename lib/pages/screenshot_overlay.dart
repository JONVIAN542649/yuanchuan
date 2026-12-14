import 'dart:math' as math;
import 'dart:ui' as ui;

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_state.dart';
import '../theme/app_theme.dart';

/// 微信式截图：全屏冻结画面 → 拖动框选 → 发送 / 复制 / 取消。
/// Enter 或双击发送，Esc 或右键取消。
class ScreenshotOverlay extends StatefulWidget {
  const ScreenshotOverlay({required this.appState, super.key});

  final AppState appState;

  @override
  State<ScreenshotOverlay> createState() => _ScreenshotOverlayState();
}

class _ScreenshotOverlayState extends State<ScreenshotOverlay> {
  Offset? _start;
  Offset? _end;
  bool _dragging = false;
  bool _busy = false;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Rect? get _rect {
    final start = _start;
    final end = _end;
    if (start == null || end == null) return null;
    final rect = Rect.fromPoints(start, end);
    if (rect.width < 3 || rect.height < 3) return null;
    return rect;
  }

  Future<void> _finish({required bool send}) async {
    if (_busy) return;
    final rect = _rect;
    if (rect == null) {
      if (!send) await widget.appState.finishScreenshot(null);
      return;
    }
    _busy = true;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final region = Rect.fromLTRB(
      rect.left * dpr,
      rect.top * dpr,
      rect.right * dpr,
      rect.bottom * dpr,
    );
    await widget.appState.finishScreenshot(region, send: send);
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
    final rect = _rect;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          _cancel();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) {
          _finish(send: true);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Material(
        color: Colors.black,
        child: MouseRegion(
          cursor: SystemMouseCursors.precise,
          child: Stack(
            children: [
              Positioned.fill(
                child: RawImage(image: image, fit: BoxFit.fill),
              ),
              Positioned.fill(
                child: CustomPaint(painter: _MaskPainter(rect)),
              ),
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (details) => setState(() {
                    _start = details.localPosition;
                    _end = details.localPosition;
                    _dragging = true;
                  }),
                  onPanUpdate: (details) =>
                      setState(() => _end = details.localPosition),
                  onPanEnd: (_) => setState(() => _dragging = false),
                  onDoubleTap: () => _finish(send: true),
                  onSecondaryTap: _cancel,
                ),
              ),
              if (rect == null)
                Positioned(
                  top: 28,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: _Hint(
                      text: '拖动选择截图区域  ·  Enter 发送  ·  Esc 取消',
                    ),
                  ),
                ),
              if (rect != null)
                Positioned(
                  left: rect.left,
                  top: math.max(4, rect.top - 30),
                  child: _Hint(
                    text:
                        '${(rect.width * dpr).round()} × ${(rect.height * dpr).round()}',
                    small: true,
                  ),
                ),
              if (rect != null && !_dragging)
                Positioned(
                  right: math.max(8, size.width - rect.right),
                  top: rect.bottom + 56 > size.height
                      ? math.max(8, rect.bottom - 52)
                      : rect.bottom + 8,
                  child: _Toolbar(
                    onCancel: _cancel,
                    onCopy: () => _finish(send: false),
                    onSend: () => _finish(send: true),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MaskPainter extends CustomPainter {
  _MaskPainter(this.rect);

  final Rect? rect;

  @override
  void paint(Canvas canvas, Size size) {
    final full = Path()..addRect(Offset.zero & size);
    final mask = Paint()..color = Colors.black.withValues(alpha: 0.48);
    final selection = rect;
    if (selection == null) {
      canvas.drawPath(full, mask);
      return;
    }
    canvas.drawPath(
      Path.combine(ui.PathOperation.difference, full,
          Path()..addRect(selection)),
      mask,
    );
    canvas.drawRect(
      selection,
      Paint()
        ..color = const Color(0xFF2CC3BD)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    final handle = Paint()..color = const Color(0xFF2CC3BD);
    for (final point in [
      selection.topLeft,
      selection.topRight,
      selection.bottomLeft,
      selection.bottomRight,
      selection.centerLeft,
      selection.centerRight,
      selection.topCenter,
      selection.bottomCenter,
    ]) {
      canvas.drawCircle(point, 4, handle);
    }
  }

  @override
  bool shouldRepaint(_MaskPainter oldDelegate) => oldDelegate.rect != rect;
}

class _Hint extends StatelessWidget {
  const _Hint({required this.text, this.small = false});

  final String text;
  final bool small;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: small ? 8 : 16, vertical: small ? 4 : 9),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(small ? 6 : 20),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: Colors.white,
          fontSize: small ? 12 : 13.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.onCancel,
    required this.onCopy,
    required this.onSend,
  });

  final VoidCallback onCancel;
  final VoidCallback onCopy;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return Entrance(
      child: Container(
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          color: const Color(0xFF1C1E22),
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [
            BoxShadow(color: Color(0x66000000), blurRadius: 18),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ToolButton(icon: Icons.close_rounded, label: '取消', onTap: onCancel),
            _ToolButton(icon: Icons.copy_rounded, label: '复制', onTap: onCopy),
            const SizedBox(width: 4),
            Pressable(
              onTap: onSend,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  gradient: AppColors.brandGradient,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.send_rounded, size: 16, color: Colors.white),
                    SizedBox(width: 6),
                    Text('发送',
                        style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 13)),
                  ],
                ),
              ),
            ),
          ],
        ),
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
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(icon, size: 18, color: Colors.white70),
        ),
      ),
    );
  }
}
