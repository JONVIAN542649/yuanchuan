import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'sodium_ffi.dart';

/// Platform-abstracted local secret protector (Android Keystore / Windows DPAPI).
abstract class LocalKeyProtector {
  Uint8List protect(Uint8List plaintext);
  Uint8List unprotect(Uint8List sealed);
}

/// Deterministic in-memory key protector for cross-platform unit tests.
class TestLocalKeyProtector implements LocalKeyProtector {
  TestLocalKeyProtector(this._sodium, this._deviceKey32);

  final SodiumFfi _sodium;
  final Uint8List _deviceKey32;
  bool simulateKeyLoss = false;

  @override
  Uint8List protect(Uint8List plaintext) {
    if (simulateKeyLoss) {
      throw StateError('Simulated local Keystore/DPAPI key loss');
    }
    final nonce = _sodium.randomBytes(24);
    final cipher = _sodium.xchacha20Poly1305Encrypt(
      key32: _deviceKey32,
      nonce24: nonce,
      plaintext: plaintext,
      aad: Uint8List.fromList('yc-vault/test-local-protector'.codeUnits),
    );
    return Uint8List.fromList(<int>[...nonce, ...cipher]);
  }

  @override
  Uint8List unprotect(Uint8List sealed) {
    if (simulateKeyLoss || sealed.length < 24 + 16) {
      throw StateError('Local Keystore/DPAPI unprotect failed');
    }
    final nonce = Uint8List.sublistView(sealed, 0, 24);
    final cipher = Uint8List.sublistView(sealed, 24);
    return _sodium.xchacha20Poly1305Decrypt(
      key32: _deviceKey32,
      nonce24: nonce,
      ciphertextAndTag: cipher,
      aad: Uint8List.fromList('yc-vault/test-local-protector'.codeUnits),
    );
  }
}

final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

typedef _CryptProtectDataNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Utf16> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);
typedef _CryptProtectDataDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Utf16> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _CryptUnprotectDataNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Pointer<Utf16>> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);
typedef _CryptUnprotectDataDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Pointer<Utf16>> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void> hMem);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void> hMem);

/// Windows DPAPI (`CryptProtectData` / `CryptUnprotectData`) protector for local
/// device Ed25519 seeds & watermark MAC keys (RFC v2.4 §3.2).
class WindowsDpapiKeyProtector implements LocalKeyProtector {
  WindowsDpapiKeyProtector() {
    if (!Platform.isWindows) {
      throw UnsupportedError('WindowsDpapiKeyProtector requires Windows');
    }
    final crypt32 = DynamicLibrary.open('crypt32.dll');
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    _protect = crypt32.lookupFunction<_CryptProtectDataNative,
        _CryptProtectDataDart>('CryptProtectData');
    _unprotect = crypt32.lookupFunction<_CryptUnprotectDataNative,
        _CryptUnprotectDataDart>('CryptUnprotectData');
    _localFree =
        kernel32.lookupFunction<_LocalFreeNative, _LocalFreeDart>('LocalFree');
  }

  static const int _cryptProtectUiForbidden = 0x1;

  late final _CryptProtectDataDart _protect;
  late final _CryptUnprotectDataDart _unprotect;
  late final _LocalFreeDart _localFree;

  @override
  Uint8List protect(Uint8List plaintext) {
    final inBuf = calloc<Uint8>(plaintext.isEmpty ? 1 : plaintext.length);
    final inBlob = calloc<_DataBlob>();
    final outBlob = calloc<_DataBlob>();
    try {
      if (plaintext.isNotEmpty) {
        inBuf.asTypedList(plaintext.length).setAll(0, plaintext);
      }
      inBlob.ref.cbData = plaintext.length;
      inBlob.ref.pbData = inBuf;
      final ok = _protect(
        inBlob,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        outBlob,
      );
      if (ok == 0) {
        throw StateError('CryptProtectData failed');
      }
      final outBytes = Uint8List.fromList(
          outBlob.ref.pbData.asTypedList(outBlob.ref.cbData));
      _localFree(outBlob.ref.pbData.cast<Void>());
      return outBytes;
    } finally {
      if (plaintext.isNotEmpty) {
        inBuf.asTypedList(plaintext.length).fillRange(0, plaintext.length, 0);
      }
      calloc.free(inBuf);
      calloc.free(inBlob);
      calloc.free(outBlob);
    }
  }

  @override
  Uint8List unprotect(Uint8List sealed) {
    final inBuf = calloc<Uint8>(sealed.isEmpty ? 1 : sealed.length);
    final inBlob = calloc<_DataBlob>();
    final outBlob = calloc<_DataBlob>();
    try {
      if (sealed.isNotEmpty) {
        inBuf.asTypedList(sealed.length).setAll(0, sealed);
      }
      inBlob.ref.cbData = sealed.length;
      inBlob.ref.pbData = inBuf;
      final ok = _unprotect(
        inBlob,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        outBlob,
      );
      if (ok == 0) {
        throw StateError('CryptUnprotectData failed');
      }
      final outBytes = Uint8List.fromList(
          outBlob.ref.pbData.asTypedList(outBlob.ref.cbData));
      outBlob.ref.pbData.asTypedList(outBlob.ref.cbData).fillRange(
            0,
            outBlob.ref.cbData,
            0,
          );
      _localFree(outBlob.ref.pbData.cast<Void>());
      return outBytes;
    } finally {
      calloc.free(inBuf);
      calloc.free(inBlob);
      calloc.free(outBlob);
    }
  }
}
