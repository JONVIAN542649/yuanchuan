import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;

typedef _SetSystemCursorNative = ffi.Int32 Function(
    ffi.IntPtr hcur, ffi.Uint32 id);
typedef _SetSystemCursorDart = int Function(int hcur, int id);

/// 远程桌面运行期间的高对比度主机鼠标指针（96×96）：
/// 橙红核心（#FF4D00）+ 纯白描边（#FFFFFF）+ 纯黑外框（#000000），
/// 在深色或纯白界面下都能清晰可见；停止远控或异常重启后自动还原系统默认指针。
class RemoteCursor {
  RemoteCursor._();

  static const int size = 96;
  static const int _ocrNormal = 32512;
  static const int _ocrIbeam = 32513;
  static const int _ocrHand = 32649;
  static const int _spiSetCursors = 0x0057;

  static bool _active = false;
  static _SetSystemCursorDart? _setSystemCursorFn;

  static bool get isActive => _active;

  static File _markerFile() {
    final base = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    return File(p.join(base, 'YuanChuan', 'Apollo', '.cursor_active'));
  }

  static _SetSystemCursorDart? _loadSetSystemCursor() {
    if (_setSystemCursorFn != null) return _setSystemCursorFn;
    try {
      final user32 = ffi.DynamicLibrary.open('user32.dll');
      _setSystemCursorFn = user32
          .lookupFunction<_SetSystemCursorNative, _SetSystemCursorDart>(
              'SetSystemCursor');
      return _setSystemCursorFn;
    } catch (_) {
      return null;
    }
  }

  /// 上次异常退出若未还原鼠标指针，启动时自动恢复系统默认指针。
  static void recoverIfNeeded() {
    if (!Platform.isWindows || _active) return;
    try {
      final marker = _markerFile();
      if (marker.existsSync()) {
        restore();
      }
    } catch (_) {}
  }

  /// 启用高对比度远控鼠标指针（仅 Windows）。
  static void enable() {
    if (!Platform.isWindows || _active) return;
    try {
      final setCursor = _loadSetSystemCursor();
      if (setCursor == null) return;
      final marker = _markerFile();
      marker.parent.createSync(recursive: true);
      marker.writeAsStringSync('1');

      final specs = <(int id, int hotX, int hotY, Uint8List pixels)>[
        (_ocrNormal, 8, 6, buildArrowPixels()),
        (_ocrIbeam, 48, 48, buildIBeamPixels()),
        (_ocrHand, 36, 8, buildHandPixels()),
      ];
      var applied = false;
      for (final (id, hotX, hotY, pixels) in specs) {
        final hCursor = _createCursor(pixels, hotX, hotY);
        if (hCursor == 0) continue;
        final ok = setCursor(hCursor, id);
        if (ok == 0) {
          win32.DestroyIcon(hCursor);
        } else {
          applied = true;
        }
      }
      _active = applied;
    } catch (_) {
      // 不影响远控主流程。
    }
  }

  /// 还原 Windows 系统默认鼠标指针。
  static void restore() {
    if (!Platform.isWindows) return;
    try {
      if (!_active && !_markerFile().existsSync()) return;
      if (win32.SystemParametersInfo(_spiSetCursors, 0, ffi.nullptr, 0) == 0) {
        return;
      }
    } catch (_) {
      return;
    }
    _active = false;
    try {
      final marker = _markerFile();
      if (marker.existsSync()) marker.deleteSync();
    } catch (_) {}
  }

  static int _createCursor(Uint8List bgra, int hotX, int hotY) {
    final bmi = calloc<win32.BITMAPINFO>();
    final bitsPtr = calloc<ffi.Pointer<ffi.Void>>();
    var hColor = 0;
    var hMask = 0;
    try {
      bmi.ref.bmiHeader.biSize = ffi.sizeOf<win32.BITMAPINFOHEADER>();
      bmi.ref.bmiHeader.biWidth = size;
      bmi.ref.bmiHeader.biHeight = -size; // top-down DIB
      bmi.ref.bmiHeader.biPlanes = 1;
      bmi.ref.bmiHeader.biBitCount = 32;
      bmi.ref.bmiHeader.biCompression = win32.BI_RGB;

      final hdc = win32.GetDC(0);
      try {
        hColor = win32.CreateDIBSection(
            hdc, bmi, win32.DIB_RGB_COLORS, bitsPtr, 0, 0);
      } finally {
        win32.ReleaseDC(0, hdc);
      }
      if (hColor == 0 || bitsPtr.value.address == 0) return 0;

      bitsPtr.value.cast<ffi.Uint8>().asTypedList(bgra.length).setAll(0, bgra);

      // 32 位带 Alpha 通道指针的 1bpp AND 掩码全 0 即可。
      hMask = win32.CreateBitmap(size, size, 1, 1, ffi.nullptr);
      if (hMask == 0) return 0;

      final iconInfo = calloc<win32.ICONINFO>();
      try {
        iconInfo.ref.fIcon = 0; // FALSE => cursor
        iconInfo.ref.xHotspot = hotX;
        iconInfo.ref.yHotspot = hotY;
        iconInfo.ref.hbmMask = hMask;
        iconInfo.ref.hbmColor = hColor;
        return win32.CreateIconIndirect(iconInfo);
      } finally {
        calloc.free(iconInfo);
      }
    } finally {
      if (hColor != 0) win32.DeleteObject(hColor);
      if (hMask != 0) win32.DeleteObject(hMask);
      calloc.free(bitsPtr);
      calloc.free(bmi);
    }
  }

  @visibleForTesting
  static Uint8List buildArrowPixels() {
    const poly = <(double, double)>[
      (4, 3),
      (4, 36),
      (13, 27),
      (19, 41),
      (24, 39),
      (18, 25),
      (30, 25),
    ];
    return _rasterize((x, y) => _sdPolygon(x, y, poly));
  }

  @visibleForTesting
  static Uint8List buildIBeamPixels() {
    return _rasterize((x, y) {
      final top = _sdBox(x, y, 15, 8, 33, 11);
      final stem = _sdBox(x, y, 22.5, 9, 25.5, 39);
      final bottom = _sdBox(x, y, 15, 37, 33, 40);
      return math.min(top, math.min(stem, bottom));
    });
  }

  @visibleForTesting
  static Uint8List buildHandPixels() {
    const poly = <(double, double)>[
      (18, 4),
      (15, 7),
      (15, 22),
      (10, 18),
      (7, 20),
      (13, 32),
      (16, 40),
      (32, 40),
      (35, 31),
      (35, 19),
      (32, 17),
      (30, 19),
      (30, 16),
      (27, 15),
      (25, 17),
      (25, 14),
      (22, 13),
      (21, 16),
      (21, 7),
    ];
    return _rasterize((x, y) => _sdPolygon(x, y, poly));
  }

  static Uint8List _rasterize(double Function(double x, double y) sdf) {
    final out = Uint8List(size * size * 4);
    for (var py = 0; py < size; py++) {
      final y = py + 0.5;
      for (var px = 0; px < size; px++) {
        final x = px + 0.5;
        final d = sdf(x / 2, y / 2);
        final idx = (py * size + px) * 4;
        if (d <= 0.0) {
          // 橙红核心 #FF4D00
          out[idx] = 0x00;
          out[idx + 1] = 0x4D;
          out[idx + 2] = 0xFF;
          out[idx + 3] = 0xFF;
        } else if (d < 0.9) {
          // 核心到白边平滑过渡
          final t = d / 0.9;
          out[idx] = (0xFF * t).round();
          out[idx + 1] = (0x4D + (0xFF - 0x4D) * t).round();
          out[idx + 2] = 0xFF;
          out[idx + 3] = 0xFF;
        } else if (d <= 2.4) {
          // 纯白内描边 #FFFFFF
          out[idx] = 0xFF;
          out[idx + 1] = 0xFF;
          out[idx + 2] = 0xFF;
          out[idx + 3] = 0xFF;
        } else if (d < 3.0) {
          // 白边到黑框平滑过渡
          final t = 1.0 - (d - 2.4) / 0.6;
          final c = (0xFF * t).round();
          out[idx] = c;
          out[idx + 1] = c;
          out[idx + 2] = c;
          out[idx + 3] = 0xFF;
        } else if (d <= 3.6) {
          // 纯黑外框 #000000
          out[idx] = 0x00;
          out[idx + 1] = 0x00;
          out[idx + 2] = 0x00;
          out[idx + 3] = 0xFF;
        } else if (d < 4.3) {
          // 外框边缘抗锯齿透明（premultiplied black => RGB=0）
          final a = (0xFF * (1.0 - (d - 3.6) / 0.7)).round().clamp(0, 255);
          out[idx] = 0x00;
          out[idx + 1] = 0x00;
          out[idx + 2] = 0x00;
          out[idx + 3] = a;
        }
      }
    }
    return out;
  }

  static double _sdBox(
      double x, double y, double left, double top, double right, double bottom) {
    final cx = (left + right) * 0.5;
    final cy = (top + bottom) * 0.5;
    final hx = (right - left) * 0.5;
    final hy = (bottom - top) * 0.5;
    final dx = (x - cx).abs() - hx;
    final dy = (y - cy).abs() - hy;
    final ox = math.max(dx, 0.0);
    final oy = math.max(dy, 0.0);
    return math.sqrt(ox * ox + oy * oy) + math.min(math.max(dx, dy), 0.0);
  }

  static double _sdPolygon(double px, double py, List<(double, double)> poly) {
    final n = poly.length;
    var minDistSq = double.infinity;
    var inside = false;
    for (var i = 0, j = n - 1; i < n; j = i++) {
      final (ax, ay) = poly[j];
      final (bx, by) = poly[i];
      final ex = bx - ax;
      final ey = by - ay;
      final wx = px - ax;
      final wy = py - ay;
      final lenSq = ex * ex + ey * ey;
      final t = lenSq > 0 ? ((wx * ex + wy * ey) / lenSq).clamp(0.0, 1.0) : 0.0;
      final dx = wx - ex * t;
      final dy = wy - ey * t;
      final dSq = dx * dx + dy * dy;
      if (dSq < minDistSq) minDistSq = dSq;

      final intersect = ((ay > py) != (by > py)) &&
          (px < (bx - ax) * (py - ay) / (by - ay) + ax);
      if (intersect) inside = !inside;
    }
    final dist = math.sqrt(minDistSq);
    return inside ? -dist : dist;
  }
}
