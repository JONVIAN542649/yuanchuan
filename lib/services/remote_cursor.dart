import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;

/// 旧版本（v0.15.0-beta.1 ~ v0.15.1）在远控启动时用 SetSystemCursor 把 Windows
/// 系统指针替换成固定 96×96 的位图，并写下 [markerFile]。
///
/// 当前版本不再替换系统指针：本机光标的大小、颜色和方案始终由 Windows 自身的
/// 设置决定。这里只保留对旧版残留的处理——只读检查那个可信标记；只有用户明确
/// 点击「恢复系统光标」才执行一次 SPI_SETCURSORS，成功后才清除标记。
class RemoteCursor {
  RemoteCursor._();

  static const int _spiSetCursors = 0x0057;

  /// 旧版替换系统指针时写下的标记（可信的旧版残留标记）。
  static File markerFile() {
    final base =
        Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    return File(p.join(base, 'YuanChuan', 'Apollo', '.cursor_active'));
  }

  /// 新版启动时调用（不必先开远控）：只读标记文件，绝不改动系统指针。
  static bool hasLegacyMarker() {
    if (!Platform.isWindows) return false;
    return RemoteCursorCleanup(
      marker: markerFile(),
      isWindows: true,
      setCursors: _systemParametersInfo,
    ).hasLegacyMarker;
  }

  /// 用户明确点击「恢复系统光标」后才调用一次。
  /// SPI_SETCURSORS 成功后才删除标记；失败保留标记，下次可重试。
  static bool restoreSystemCursors() {
    if (!Platform.isWindows) return false;
    return RemoteCursorCleanup(
      marker: markerFile(),
      isWindows: true,
      setCursors: _systemParametersInfo,
    ).restoreSystemCursors();
  }

  static int _systemParametersInfo() =>
      win32.SystemParametersInfo(_spiSetCursors, 0, ffi.nullptr, 0);
}

/// [RemoteCursor] 的同一套逻辑，依赖可注入，供隔离测试使用。
@visibleForTesting
class RemoteCursorCleanup {
  RemoteCursorCleanup({
    required this.marker,
    required this.isWindows,
    required this.setCursors,
  });

  final File marker;
  final bool isWindows;

  /// 对应 SPI_SETCURSORS：返回非 0 表示 Windows 接受了这次恢复。
  final int Function() setCursors;

  bool get hasLegacyMarker {
    if (!isWindows) return false;
    try {
      return marker.existsSync();
    } catch (_) {
      return false;
    }
  }

  bool restoreSystemCursors() {
    if (!hasLegacyMarker) return false;
    if (setCursors() == 0) return false;
    try {
      marker.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }
}
