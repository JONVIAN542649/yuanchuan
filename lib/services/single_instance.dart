import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;

/// Windows 单实例锁：同名互斥量已存在说明原传已在运行。
///
/// 双开会导致 UDP/TCP 端口绑定失败与窗口状态错乱（曾表现为启动即崩），
/// 因此第二实例直接退出；锁随进程结束由系统释放，无需手动清理。
class SingleInstance {
  SingleInstance._();

  static const _mutexName = 'Local\\YuanChuan_SingleInstance_47653';
  static const _errorAlreadyExists = 183;

  /// 调用方须在 Platform.isWindows 为真时使用；其他平台恒返回 true。
  static bool acquire() {
    if (!Platform.isWindows) return true;
    final kernel32 = ffi.DynamicLibrary.open('kernel32.dll');
    final createMutex = kernel32.lookupFunction<
        ffi.Pointer Function(ffi.Pointer, ffi.Int32, ffi.Pointer<Utf16>),
        ffi.Pointer Function(ffi.Pointer, int, ffi.Pointer<Utf16>)>(
      'CreateMutexW',
    );
    final getLastError = kernel32
        .lookupFunction<ffi.Uint32 Function(), int Function()>('GetLastError');
    final name = _mutexName.toNativeUtf16();
    final handle = createMutex(ffi.nullptr, 0, name);
    // GetLastError 必须紧跟 CreateMutexW 取：中间任何分配/释放都会洗掉错误码。
    final alreadyExists = getLastError() == _errorAlreadyExists;
    calloc.free(name);
    return handle.address != 0 && !alreadyExists;
  }

  /// 第二次双击 exe 时：找到已运行实例的主窗口并显示到前台（含托盘隐藏状态）。
  static void activateExisting() {
    if (!Platform.isWindows) return;
    final className = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
    try {
      final hwnd = win32.FindWindow(className, ffi.nullptr);
      if (hwnd == 0) return;
      win32.ShowWindow(hwnd, win32.SW_SHOW);
      win32.ShowWindow(hwnd, win32.SW_RESTORE);
      win32.SetForegroundWindow(hwnd);
    } catch (_) {
      // 找不到窗口时什么也不做。
    } finally {
      calloc.free(className);
    }
  }
}
