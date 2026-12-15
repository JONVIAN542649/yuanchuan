import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../services/window_presenter.dart';
import 'media_util.dart';

/// 应用内看图 + 简单编辑（画笔标注）。手机和电脑共用。
/// 点开图片不再跳到别的应用：原地全屏预览，双指 / 滚轮缩放，双击放大。

const _system = MethodChannel('local_file_drop/system');

/// 消息里图片的字节：本地文件直接读；手机自己发出的（content://）让系统解码一张大图。
Future<Uint8List?> loadMessageImageBytes(ChatMessage message) async {
  final local = localPathOf(message);
  if (local != null) {
    try {
      return await File(local).readAsBytes();
    } catch (_) {
      return null;
    }
  }
  final uri = contentUriOf(message);
  if (uri != null && Platform.isAndroid) {
    try {
      return await _system
          .invokeMethod<Uint8List>('thumbnail', {'uri': uri, 'size': 2400});
    } catch (_) {}
  }
  return null;
}

String _stamp() {
  final n = DateTime.now();
  String t(int v) => v.toString().padLeft(2, '0');
  return '${n.year}${t(n.month)}${t(n.day)}_${t(n.hour)}${t(n.minute)}${t(n.second)}';
}

Future<String> _uniquePath(String dir, String name) async {
  await Directory(dir).create(recursive: true);
  final base = p.basenameWithoutExtension(name);
  final ext = p.extension(name);
  var candidate = p.join(dir, name);
  var i = 1;
  while (await File(candidate).exists()) {
    candidate = p.join(dir, '$base ($i)$ext');
    i++;
  }
  return candidate;
}

/// 手机：保存收到的图片 / 文件。图片放进相册（Pictures/YuanChuan）；
/// 文件本来就在 下载/YuanChuan，刷新一下媒体库即可。返回保存位置。
Future<String?> saveMessageToPhone(AppState app, ChatMessage message) async {
  final local = localPathOf(message);
  if (local == null) return null;
  if (message.kind != ChatKind.image) {
    await app.gateway.scanMedia(local);
    return local;
  }
  final target = await _uniquePath(
      '/storage/emulated/0/Pictures/YuanChuan', p.basename(local));
  await File(local).copy(target);
  await app.gateway.scanMedia(target);
  return target;
}

void _toast(BuildContext context, String text) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 2)));

/// 打开应用内看图。
Future<void> showImageViewer(
    BuildContext context, AppState app, ChatMessage message) {
  app.chatStore.markFileOpened(message.id);
  return Navigator.of(context).push(PageRouteBuilder<void>(
    opaque: false,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 240),
    reverseTransitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (_, __, ___) =>
        ImageViewerPage(appState: app, message: message),
    transitionsBuilder: (_, animation, __, child) {
      final curved =
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween(begin: 0.94, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  ));
}

class ImageViewerPage extends StatefulWidget {
  const ImageViewerPage(
      {required this.appState, required this.message, super.key});

  final AppState appState;
  final ChatMessage message;

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> {
  late final Future<Uint8List?> _bytes = loadMessageImageBytes(widget.message);
  final _transform = TransformationController();
  final _focus = FocusNode();
  Offset _tapAt = Offset.zero;
  bool _chrome = true;

  ChatMessage get m => widget.message;
  AppState get app => widget.appState;

  @override
  void dispose() {
    _transform.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _toggleZoom() {
    if (_transform.value.getMaxScaleOnAxis() > 1.01) {
      _transform.value = Matrix4.identity();
      return;
    }
    const s = 2.6;
    _transform.value = Matrix4.diagonal3Values(s, s, 1)
      ..setTranslationRaw(-_tapAt.dx * (s - 1), -_tapAt.dy * (s - 1), 0);
  }

  Future<void> _edit(Uint8List bytes) async {
    final path = await Navigator.of(context).push<String>(MaterialPageRoute(
      builder: (_) => ImageEditorPage(bytes: bytes),
    ));
    if (path == null || !mounted) return;
    DiscoveredDevice? device;
    for (final item in app.devices) {
      if (item.device.id == m.deviceId) device = item;
    }
    if (Platform.isWindows) {
      try {
        await WindowPresenter.copyFilesToClipboard([path]);
      } catch (_) {}
    }
    if (device == null) {
      _toast(context, '已保存：$path');
      return;
    }
    final items = await app.gateway.itemsFromPaths([path]);
    await app.chatStore.sendFiles(device, items);
    if (mounted) {
      _toast(
          context,
          Platform.isWindows
              ? '已发送，并复制到剪贴板'
              : '已发送给 ${device.device.name}');
    }
  }

  Future<void> _save() async {
    try {
      final saved = await saveMessageToPhone(app, m);
      if (!mounted) return;
      _toast(context, saved == null ? '这张图本来就在手机里' : '已保存到相册');
    } catch (error) {
      if (mounted) _toast(context, '保存失败：$error');
    }
  }

  Future<void> _copy(String path) async {
    try {
      await WindowPresenter.copyFilesToClipboard([path]);
      app.markFilesUsed([path]);
      if (mounted) _toast(context, '已复制');
    } catch (error) {
      if (mounted) _toast(context, '复制失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final local = localPathOf(m);
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          Navigator.of(context).maybePop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Material(
        color: Colors.black,
        child: FutureBuilder<Uint8List?>(
          future: _bytes,
          builder: (context, snapshot) {
            final bytes = snapshot.data;
            final actions = <Widget>[
              if (bytes != null)
                _ViewerAction(
                    icon: Icons.edit_outlined,
                    label: '编辑',
                    onTap: () => unawaited(_edit(bytes))),
              if (Platform.isAndroid && local != null)
                _ViewerAction(
                    icon: Icons.download_rounded,
                    label: '保存',
                    onTap: () => unawaited(_save())),
              if (Platform.isWindows && local != null)
                _ViewerAction(
                    icon: Icons.content_copy_rounded,
                    label: '复制',
                    onTap: () => unawaited(_copy(local))),
              if (Platform.isWindows && local != null)
                _ViewerAction(
                    icon: Icons.folder_open_rounded,
                    label: '所在文件夹',
                    onTap: () => unawaited(revealMessageFile(context, m))),
              _ViewerAction(
                  icon: Icons.open_in_new_rounded,
                  label: '其他应用',
                  onTap: () => unawaited(openMessageFile(context, m))),
            ];
            return Stack(
              children: [
                Positioned.fill(
                  child: GestureDetector(
                    onTap: () => setState(() => _chrome = !_chrome),
                    onDoubleTapDown: (details) =>
                        _tapAt = details.localPosition,
                    onDoubleTap: _toggleZoom,
                    child: InteractiveViewer(
                      transformationController: _transform,
                      minScale: 1,
                      maxScale: 8,
                      child: Center(
                        child: bytes != null
                            ? Image.memory(bytes,
                                fit: BoxFit.contain, gaplessPlayback: true)
                            : snapshot.connectionState == ConnectionState.done
                                ? const Text('图片打不开',
                                    style: TextStyle(color: Colors.white70))
                                : const CircularProgressIndicator(
                                    color: Colors.white70, strokeWidth: 2),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: _Fade(
                    visible: _chrome,
                    child: Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0xAA000000), Color(0x00000000)],
                        ),
                      ),
                      child: SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(6, 4, 16, 28),
                          child: Row(
                            children: [
                              IconButton(
                                tooltip: '关闭（Esc）',
                                icon: const Icon(Icons.close_rounded,
                                    color: Colors.white),
                                onPressed: () =>
                                    Navigator.of(context).maybePop(),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  m.fileName ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _Fade(
                    visible: _chrome,
                    child: Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [Color(0xAA000000), Color(0x00000000)],
                        ),
                      ),
                      child: SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 28, 12, 14),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: actions,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Fade extends StatelessWidget {
  const _Fade({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: const Duration(milliseconds: 180),
          child: child,
        ),
      );
}

class _ViewerAction extends StatelessWidget {
  const _ViewerAction(
      {required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: SizedBox(
        width: 76,
        height: 60,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: Colors.white, size: 22),
            const SizedBox(height: 5),
            Text(label,
                style: const TextStyle(color: Colors.white70, fontSize: 11.5)),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────── 简单编辑：画笔标注 ─────────────────────────

class _Stroke {
  _Stroke(this.color, this.width);

  final Color color;
  final double width;
  final List<Offset> points = [];
}

void _paintStrokes(Canvas canvas, List<_Stroke> strokes) {
  for (final stroke in strokes) {
    final paint = Paint()
      ..color = stroke.color
      ..strokeWidth = stroke.width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    if (stroke.points.length == 1) {
      canvas.drawCircle(stroke.points.first, stroke.width / 2,
          Paint()..color = stroke.color);
      continue;
    }
    final path = Path()..moveTo(stroke.points.first.dx, stroke.points.first.dy);
    for (final point in stroke.points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    canvas.drawPath(path, paint);
  }
}

/// 在图片上画笔标注，完成后导出 PNG（原图分辨率），返回文件路径。
class ImageEditorPage extends StatefulWidget {
  const ImageEditorPage({required this.bytes, super.key});

  final Uint8List bytes;

  @override
  State<ImageEditorPage> createState() => _ImageEditorPageState();
}

class _ImageEditorPageState extends State<ImageEditorPage> {
  static const _colors = [
    Color(0xFFE5484D),
    Color(0xFFFFC53D),
    Color(0xFF3E9BFF),
    Color(0xFF30C26B),
    Colors.white,
    Colors.black,
  ];

  ui.Image? _image;
  final _strokes = <_Stroke>[];
  Color _color = _colors.first;
  double _size = 6;
  double _scale = 1;
  Offset _origin = Offset.zero;
  bool _saving = false;
  int _tick = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_decode());
  }

  Future<void> _decode() async {
    final codec = await ui.instantiateImageCodec(widget.bytes);
    final frame = await codec.getNextFrame();
    if (mounted) setState(() => _image = frame.image);
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Offset _toImage(Offset point) => (point - _origin) / _scale;

  Future<void> _done() async {
    final image = _image;
    if (image == null || _saving) return;
    setState(() => _saving = true);
    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImage(image, Offset.zero, Paint());
      _paintStrokes(canvas, _strokes);
      final out =
          await recorder.endRecording().toImage(image.width, image.height);
      final png = await out.toByteData(format: ui.ImageByteFormat.png);
      out.dispose();
      if (png == null) throw StateError('导出失败');
      final path = await _uniquePath(
          p.join(Directory.systemTemp.path, 'YuanChuan', 'edited'),
          '编辑_${_stamp()}.png');
      await File(path).writeAsBytes(png.buffer.asUint8List(), flush: true);
      if (mounted) Navigator.of(context).pop(path);
    } catch (error) {
      if (mounted) {
        setState(() => _saving = false);
        _toast(context, '保存失败：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 10, 4),
              child: Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消',
                        style: TextStyle(color: Colors.white70)),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '撤销',
                    onPressed: _strokes.isEmpty
                        ? null
                        : () => setState(() {
                              _strokes.removeLast();
                              _tick++;
                            }),
                    icon: Icon(Icons.undo_rounded,
                        color: _strokes.isEmpty
                            ? Colors.white24
                            : Colors.white),
                  ),
                  IconButton(
                    tooltip: '清空',
                    onPressed: _strokes.isEmpty
                        ? null
                        : () => setState(() {
                              _strokes.clear();
                              _tick++;
                            }),
                    icon: Icon(Icons.layers_clear_outlined,
                        color: _strokes.isEmpty
                            ? Colors.white24
                            : Colors.white),
                  ),
                  const SizedBox(width: 6),
                  FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black),
                    onPressed: image == null || _saving ? null : _done,
                    child: Text(_saving ? '保存中…' : '完成并发送'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: image == null
                  ? const Center(
                      child: CircularProgressIndicator(
                          color: Colors.white70, strokeWidth: 2))
                  : LayoutBuilder(builder: (context, constraints) {
                      final maxW = constraints.maxWidth;
                      final maxH = constraints.maxHeight;
                      final iw = image.width.toDouble();
                      final ih = image.height.toDouble();
                      final s = (maxW / iw < maxH / ih) ? maxW / iw : maxH / ih;
                      _scale = s;
                      _origin = Offset((maxW - iw * s) / 2, (maxH - ih * s) / 2);
                      return GestureDetector(
                        onPanStart: (details) => setState(() {
                          _strokes.add(_Stroke(_color, _size / _scale)
                            ..points.add(_toImage(details.localPosition)));
                          _tick++;
                        }),
                        onPanUpdate: (details) => setState(() {
                          _strokes.last.points
                              .add(_toImage(details.localPosition));
                          _tick++;
                        }),
                        child: CustomPaint(
                          size: Size(maxW, maxH),
                          painter: _EditorPainter(
                              image, _strokes, _scale, _origin, _tick),
                        ),
                      );
                    }),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final color in _colors)
                    GestureDetector(
                      onTap: () => setState(() => _color = color),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        width: _color == color ? 32 : 26,
                        height: _color == color ? 32 : 26,
                        margin: const EdgeInsets.symmetric(horizontal: 7),
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: _color == color
                                  ? Colors.white
                                  : Colors.white24,
                              width: _color == color ? 3 : 1),
                        ),
                      ),
                    ),
                  const SizedBox(width: 14),
                  for (final size in const [4.0, 8.0, 14.0])
                    GestureDetector(
                      onTap: () => setState(() => _size = size),
                      child: Container(
                        width: 34,
                        height: 34,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: _size == size
                              ? Colors.white12
                              : Colors.transparent,
                          shape: BoxShape.circle,
                        ),
                        child: Container(
                          width: size + 2,
                          height: size + 2,
                          decoration: const BoxDecoration(
                              color: Colors.white, shape: BoxShape.circle),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EditorPainter extends CustomPainter {
  _EditorPainter(this.image, this.strokes, this.scale, this.origin, this.tick);

  final ui.Image image;
  final List<_Stroke> strokes;
  final double scale;
  final Offset origin;
  final int tick;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    canvas.scale(scale);
    canvas.drawImage(
        image, Offset.zero, Paint()..filterQuality = FilterQuality.medium);
    _paintStrokes(canvas, strokes);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_EditorPainter old) =>
      old.tick != tick || old.image != image || old.scale != scale;
}
