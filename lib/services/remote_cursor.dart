import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;

/// 旧版本（v0.15.0-beta.1 起）在远控启动时用 SetSystemCursor 把 Windows 系统
/// 指针替换成固定 96×96 的高对比指针，断开或重连后本机光标大小与系统设置不一致。
/// 现在不再替换系统指针：本机光标大小始终由 Windows 自身的设置决定。
/// 这里只保留一件事——把旧版本可能留下的替换状态清回系统指针。
class RemoteCursor {
  RemoteCursor._();

  static const int _spiSetCursors = 0x0057;

  /// 旧版本替换系统指针时写下的标记；存在即表示系统指针被改过。
  static File markerFile() {
    final base =
        Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    return File(p.join(base, 'YuanChuan', 'Apollo', '.cursor_active'));
  }

  /// 把旧版本遗留的系统指针还原为 Windows 当前设置；没有遗留时什么都不做。
  static void restoreIfNeeded() {
    if (!Platform.isWindows) return;
    try {
      final marker = markerFile();
      if (!marker.existsSync()) return;
      if (win32.SystemParametersInfo(_spiSetCursors, 0, ffi.nullptr, 0) == 0) {
        return;
      }
      marker.deleteSync();
    } catch (_) {
      // 清理失败不影响远控主流程。
    }
  }
}
