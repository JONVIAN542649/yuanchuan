import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _MoveFileExWNative = Int32 Function(
  Pointer<Utf16> lpExistingFileName,
  Pointer<Utf16> lpNewFileName,
  Uint32 dwFlags,
);
typedef _MoveFileExWDart = int Function(
  Pointer<Utf16> lpExistingFileName,
  Pointer<Utf16> lpNewFileName,
  int dwFlags,
);

typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastErrorDart = int Function();

/// Crash point identifiers for 2PC crash-injection tests (RFC v2.4 Gate #15).
enum VaultCrashPoint {
  afterCounterReserve,
  afterEntryWrite,
  afterHeaderWrite,
  afterManifestWrite,
  afterHeadSwap,
  afterWatermarkUpdate,
}

class SimulatedCrashException implements Exception {
  SimulatedCrashException(this.point);
  final VaultCrashPoint point;

  @override
  String toString() => 'SimulatedCrashException($point)';
}

typedef CrashHook = void Function(VaultCrashPoint point);

typedef _PosixOpenNative = Int32 Function(Pointer<Utf8> pathname, Int32 flags);
typedef _PosixOpenDart = int Function(Pointer<Utf8> pathname, int flags);
typedef _PosixFsyncNative = Int32 Function(Int32 fd);
typedef _PosixFsyncDart = int Function(int fd);
typedef _PosixCloseNative = Int32 Function(Int32 fd);
typedef _PosixCloseDart = int Function(int fd);

/// Durable atomic file writer using Windows `MoveFileExW(..., WRITE_THROUGH)`
/// with AV-lock retry, and POSIX rename + parent-dir `fsync` on non-Windows.
class AtomicFs {
  AtomicFs._();

  static const int _moveFileReplaceExisting = 0x00000001;
  static const int _moveFileWriteThrough = 0x00000008;

  static DynamicLibrary? _kernel32;
  static _MoveFileExWDart? _moveFileExW;
  static _GetLastErrorDart? _getLastError;
  static _PosixOpenDart? _posixOpen;
  static _PosixFsyncDart? _posixFsync;
  static _PosixCloseDart? _posixClose;

  static void _ensureWin32Loaded() {
    if (_moveFileExW != null) return;
    final k32 = DynamicLibrary.open('kernel32.dll');
    _kernel32 = k32;
    _moveFileExW =
        k32.lookupFunction<_MoveFileExWNative, _MoveFileExWDart>('MoveFileExW');
    _getLastError =
        k32.lookupFunction<_GetLastErrorNative, _GetLastErrorDart>(
            'GetLastError');
  }

  static void _ensurePosixLoaded() {
    if (_posixOpen != null) return;
    final proc = DynamicLibrary.process();
    _posixOpen = proc.lookupFunction<_PosixOpenNative, _PosixOpenDart>('open');
    _posixFsync =
        proc.lookupFunction<_PosixFsyncNative, _PosixFsyncDart>('fsync');
    _posixClose =
        proc.lookupFunction<_PosixCloseNative, _PosixCloseDart>('close');
  }

  static void _fsyncParentDirPosix(Directory parent) {
    if (!(Platform.isAndroid || Platform.isLinux)) return;
    _ensurePosixLoaded();
    final pathPtr = parent.path.toNativeUtf8();
    var fd = -1;
    try {
      // O_RDONLY (0) works for directory fsync across all Linux architectures.
      fd = _posixOpen!(pathPtr, 0);
      if (fd >= 0) {
        _posixFsync!(fd);
      }
    } finally {
      if (fd >= 0) {
        _posixClose!(fd);
      }
      calloc.free(pathPtr);
    }
  }

  static void writeBytesAtomic(File target, Uint8List bytes) {
    target.parent.createSync(recursive: true);
    final tmp = File(
        '${target.path}.tmp.${DateTime.now().microsecondsSinceEpoch}.$pid');
    final raf = tmp.openSync(mode: FileMode.writeOnly);
    try {
      raf.writeFromSync(bytes);
      raf.flushSync();
    } finally {
      raf.closeSync();
    }

    if (Platform.isWindows) {
      _moveReplaceWindows(tmp.path, target.path);
    } else {
      tmp.renameSync(target.path);
      _fsyncParentDirPosix(target.parent);
    }
  }

  static void _moveReplaceWindows(String srcPath, String dstPath) {
    _ensureWin32Loaded();
    final srcPtr = srcPath.toNativeUtf16();
    final dstPtr = dstPath.toNativeUtf16();
    try {
      const flags = _moveFileReplaceExisting | _moveFileWriteThrough;
      for (var attempt = 0; attempt < 6; attempt++) {
        final ok = _moveFileExW!(srcPtr, dstPtr, flags);
        if (ok != 0) return;
        final err = _getLastError!();
        // Retry briefly on ERROR_SHARING_VIOLATION (32) or ERROR_ACCESS_DENIED (5)
        // caused by transient Windows Defender scans.
        if ((err == 32 || err == 5) && attempt < 5) {
          sleep(Duration(milliseconds: 10 * (attempt + 1)));
          continue;
        }
        throw FileSystemException(
            'MoveFileExW failed (Win32 error $err)', dstPath);
      }
    } finally {
      calloc.free(srcPtr);
      calloc.free(dstPtr);
    }
    assert(_kernel32 != null);
  }
}
