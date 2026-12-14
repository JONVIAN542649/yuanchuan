import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;

/// Windows 截图：调起系统截图工具（与 Win+Shift+S 相同的框选界面），
/// 等剪贴板出现新的位图后存成 PNG。用户按 Esc 取消或 60 秒无结果时返回 null。
///
/// 不自己实现框选浮层：系统工具支持多屏、高 DPI、窗口/矩形/任意形状，
/// 且截图本身也留在剪贴板里，可以照常粘贴到别处。
class ScreenshotService {
  ScreenshotService._();

  static const _cfDib = 8;

  static Future<String?> capture({
    Duration timeout = const Duration(seconds: 60),
  }) async {
    if (!Platform.isWindows) return null;
    final before = win32.GetClipboardSequenceNumber();
    await Process.start('explorer.exe', ['ms-screenclip:']);
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (win32.GetClipboardSequenceNumber() == before) continue;
      if (win32.IsClipboardFormatAvailable(_cfDib) == 0) continue;
      final dib = _readDib();
      if (dib == null) continue;
      return _save(dib);
    }
    return null;
  }

  static Uint8List? _readDib() {
    if (win32.OpenClipboard(0) == 0) return null;
    try {
      final handle = win32.GetClipboardData(_cfDib);
      if (handle == 0) return null;
      final hMem = ffi.Pointer.fromAddress(handle);
      final size = win32.GlobalSize(hMem);
      final locked = win32.GlobalLock(hMem);
      if (locked.address == 0 || size <= 40) return null;
      try {
        return Uint8List.fromList(locked.cast<ffi.Uint8>().asTypedList(size));
      } finally {
        win32.GlobalUnlock(hMem);
      }
    } finally {
      win32.CloseClipboard();
    }
  }

  /// CF_DIB 前补 14 字节 BITMAPFILEHEADER 即为合法 BMP。
  static Uint8List dibToBmp(Uint8List dib) {
    final view = ByteData.sublistView(dib);
    final headerSize = view.getUint32(0, Endian.little);
    final bitCount = view.getUint16(14, Endian.little);
    final compression = view.getUint32(16, Endian.little);
    final colorsUsed = headerSize >= 36 ? view.getUint32(32, Endian.little) : 0;
    // BI_BITFIELDS 且为 40 字节头时，紧跟 3 个 DWORD 掩码。
    final masks = (compression == 3 && headerSize == 40) ? 12 : 0;
    final palette =
        bitCount <= 8 ? (colorsUsed == 0 ? 1 << bitCount : colorsUsed) * 4 : 0;
    final offset = 14 + headerSize + masks + palette;
    final file = ByteData(14)
      ..setUint8(0, 0x42)
      ..setUint8(1, 0x4D)
      ..setUint32(2, 14 + dib.length, Endian.little)
      ..setUint32(10, offset, Endian.little);
    return (BytesBuilder()
          ..add(file.buffer.asUint8List())
          ..add(dib))
        .takeBytes();
  }

  static Future<String> _save(Uint8List dib) async {
    final directory =
        Directory(p.join(Directory.systemTemp.path, 'YuanChuan', 'screenshots'));
    await directory.create(recursive: true);
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp = '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final bmp = dibToBmp(dib);
    try {
      final codec = await ui.instantiateImageCodec(bmp);
      final frame = await codec.getNextFrame();
      final png = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      codec.dispose();
      if (png != null) {
        final file = File(p.join(directory.path, '截图_$stamp.png'));
        await file.writeAsBytes(png.buffer.asUint8List(), flush: true);
        return file.path;
      }
    } catch (_) {
      // 解码失败时退回原始 BMP，保证截图不丢。
    }
    final file = File(p.join(directory.path, '截图_$stamp.bmp'));
    await file.writeAsBytes(bmp, flush: true);
    return file.path;
  }
}
