import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;

/// Windows 截图：GDI 抓取主屏原始像素（不依赖系统截图工具），
/// 由应用内全屏遮罩完成框选，再裁剪存成 PNG。
class ScreenshotService {
  ScreenshotService._();

  /// 抓取主显示器（物理像素）。返回的图片由调用方负责 dispose。
  static Future<ui.Image?> captureScreen() async {
    if (!Platform.isWindows) return null;
    final width = win32.GetSystemMetrics(win32.SM_CXSCREEN);
    final height = win32.GetSystemMetrics(win32.SM_CYSCREEN);
    if (width <= 0 || height <= 0) return null;
    final screenDc = win32.GetDC(0);
    final memoryDc = win32.CreateCompatibleDC(screenDc);
    final bitmap = win32.CreateCompatibleBitmap(screenDc, width, height);
    final previous = win32.SelectObject(memoryDc, bitmap);
    final info = calloc<win32.BITMAPINFO>();
    final buffer = calloc<ffi.Uint8>(width * height * 4);
    try {
      // 0x40000000 = CAPTUREBLT：把分层窗口（浮窗、提示）一并截进来。
      win32.BitBlt(memoryDc, 0, 0, width, height, screenDc, 0, 0,
          win32.SRCCOPY | 0x40000000);
      info.ref.bmiHeader.biSize = ffi.sizeOf<win32.BITMAPINFOHEADER>();
      info.ref.bmiHeader.biWidth = width;
      info.ref.bmiHeader.biHeight = -height; // 负数 = 自上而下
      info.ref.bmiHeader.biPlanes = 1;
      info.ref.bmiHeader.biBitCount = 32;
      info.ref.bmiHeader.biCompression = win32.BI_RGB;
      win32.GetDIBits(memoryDc, bitmap, 0, height, buffer.cast(), info,
          win32.DIB_RGB_COLORS);
      final pixels = Uint8List.fromList(buffer.asTypedList(width * height * 4));
      // GDI 的 alpha 通道是 0，直接用会变成全透明。
      for (var index = 3; index < pixels.length; index += 4) {
        pixels[index] = 255;
      }
      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        pixels,
        width,
        height,
        ui.PixelFormat.bgra8888,
        completer.complete,
      );
      return await completer.future;
    } finally {
      win32.SelectObject(memoryDc, previous);
      win32.DeleteObject(bitmap);
      win32.DeleteDC(memoryDc);
      win32.ReleaseDC(0, screenDc);
      calloc.free(info);
      calloc.free(buffer);
    }
  }

  /// 按物理像素区域裁剪并保存为 PNG，返回文件路径。
  static Future<String> saveRegion(ui.Image image, ui.Rect region) async {
    final clamped = region.intersect(ui.Rect.fromLTWH(
        0, 0, image.width.toDouble(), image.height.toDouble()));
    final width = clamped.width.round().clamp(1, image.width);
    final height = clamped.height.round().clamp(1, image.height);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      image,
      clamped,
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.none,
    );
    final cropped = await recorder.endRecording().toImage(width, height);
    final png = await cropped.toByteData(format: ui.ImageByteFormat.png);
    cropped.dispose();
    final directory =
        Directory(p.join(Directory.systemTemp.path, 'YuanChuan', 'screenshots'));
    await directory.create(recursive: true);
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp = '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final file = File(p.join(directory.path, '截图_$stamp.png'));
    await file.writeAsBytes(png!.buffer.asUint8List(), flush: true);
    return file.path;
  }

  /// CF_DIB 前补 14 字节 BITMAPFILEHEADER 即为合法 BMP（保留给测试与兼容）。
  static Uint8List dibToBmp(Uint8List dib) {
    final view = ByteData.sublistView(dib);
    final headerSize = view.getUint32(0, Endian.little);
    final bitCount = view.getUint16(14, Endian.little);
    final compression = view.getUint32(16, Endian.little);
    final colorsUsed = headerSize >= 36 ? view.getUint32(32, Endian.little) : 0;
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
}
