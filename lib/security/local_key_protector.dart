// Local key protectors for update-verification secrets (moved out of
// lib/vault during the vault decoupling; behavior unchanged).
//
// Contents:
//  - LocalKeyProtector / TestLocalKeyProtector / WindowsDpapiKeyProtector
//    (formerly lib/vault/windows_dpapi.dart)
//  - KeystoreBackend / MethodChannelKeystoreBackend /
//    AndroidKeystoreKeyProtector (formerly lib/vault/android_keystore.dart)
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

import 'atomic_fs.dart';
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

/// Platform channel abstraction over Android Keystore AES-GCM sealing.
abstract class KeystoreBackend {
  Future<Uint8List> protect(Uint8List plaintext);
  Future<Uint8List> unprotect(Uint8List sealed);
  Future<void> deleteKey();
  Future<bool> isStrongBoxBacked();
}

/// Production [KeystoreBackend] backed by `MainActivity` -> `VaultKeystore.kt`.
class MethodChannelKeystoreBackend implements KeystoreBackend {
  MethodChannelKeystoreBackend({
    MethodChannel channel = const MethodChannel('local_file_drop/vault_keystore'),
  }) : _channel = channel;

  final MethodChannel _channel;

  @override
  Future<Uint8List> protect(Uint8List plaintext) async {
    final res = await _channel.invokeMethod<Uint8List>('protect', {
      'plaintext': plaintext,
    });
    if (res == null) {
      throw StateError('AndroidKeyStore protect returned null');
    }
    return res;
  }

  @override
  Future<Uint8List> unprotect(Uint8List sealed) async {
    final res = await _channel.invokeMethod<Uint8List>('unprotect', {
      'sealed': sealed,
    });
    if (res == null) {
      throw StateError('AndroidKeyStore unprotect returned null');
    }
    return res;
  }

  @override
  Future<void> deleteKey() async {
    await _channel.invokeMethod<void>('deleteKey');
  }

  @override
  Future<bool> isStrongBoxBacked() async {
    final res = await _channel.invokeMethod<bool>('isStrongBoxBacked');
    return res ?? false;
  }
}

/// Android Keystore-backed [LocalKeyProtector] (RFC v2.4.2 §3.2).
///
/// The hardware-backed Keystore key seals a random 32-byte local wrap key
/// stored in [sealedWrapKeyFile]. Once opened, synchronous `protect`/`unprotect`
/// calls seal secrets via `libsodium` XChaCha20-Poly1305 using that wrap key so
/// [VaultEngine] keeps a uniform synchronous [LocalKeyProtector] API across
/// Windows DPAPI and Android Keystore.
class AndroidKeystoreKeyProtector implements LocalKeyProtector {
  AndroidKeystoreKeyProtector._(this._sodium, this._wrapKey32);

  static const _aadBytes = <int>[
    0x79, 0x63, 0x2d, 0x76, 0x61, 0x75, 0x6c, 0x74, // yc-vault
    0x2f, 0x61, 0x6e, 0x64, 0x72, 0x6f, 0x69, 0x64, // /android
    0x2d, 0x6b, 0x73, 0x2d, 0x77, 0x72, 0x61, 0x70, // -ks-wrap
    0x2f, 0x76, 0x31, // /v1
  ];

  final SodiumFfi _sodium;
  final Uint8List _wrapKey32;
  bool _disposed = false;

  /// Opens or initializes the Android Keystore wrap key.
  ///
  /// Throws [StateError] if [sealedWrapKeyFile] exists but cannot be unwrapped
  /// (e.g., hardware Keystore key invalidated or wiped), allowing callers to
  /// enter `WatermarkState.unverifiable` cleanly.
  static Future<AndroidKeystoreKeyProtector> open({
    required SodiumFfi sodium,
    required KeystoreBackend backend,
    required File sealedWrapKeyFile,
  }) async {
    if (sealedWrapKeyFile.existsSync()) {
      final sealed = sealedWrapKeyFile.readAsBytesSync();
      try {
        final wrapKey = await backend.unprotect(sealed);
        if (wrapKey.length != 32) {
          throw StateError(
              'Invalid unwrapped Keystore wrap key length: ${wrapKey.length}');
        }
        return AndroidKeystoreKeyProtector._(sodium, wrapKey);
      } catch (e) {
        throw StateError('AndroidKeyStore unwrap failed: $e');
      }
    }

    final wrapKey = sodium.randomBytes(32);
    try {
      final sealed = await backend.protect(wrapKey);
      AtomicFs.writeBytesAtomic(sealedWrapKeyFile, sealed);
      return AndroidKeystoreKeyProtector._(
        sodium,
        Uint8List.fromList(wrapKey),
      );
    } finally {
      sodium.memzeroBytes(wrapKey);
    }
  }

  @override
  Uint8List protect(Uint8List plaintext) {
    if (_disposed) {
      throw StateError('AndroidKeystoreKeyProtector has been disposed');
    }
    final nonce = _sodium.randomBytes(SodiumFfi.xchachaNonceBytes);
    final cipher = _sodium.xchacha20Poly1305Encrypt(
      key32: _wrapKey32,
      nonce24: nonce,
      plaintext: plaintext,
      aad: Uint8List.fromList(_aadBytes),
    );
    return Uint8List.fromList(<int>[...nonce, ...cipher]);
  }

  @override
  Uint8List unprotect(Uint8List sealed) {
    if (_disposed) {
      throw StateError('AndroidKeystoreKeyProtector has been disposed');
    }
    if (sealed.length <
        SodiumFfi.xchachaNonceBytes + SodiumFfi.xchachaTagBytes) {
      throw StateError('Invalid Keystore-protected blob length');
    }
    final nonce = Uint8List.sublistView(sealed, 0, SodiumFfi.xchachaNonceBytes);
    final cipher = Uint8List.sublistView(sealed, SodiumFfi.xchachaNonceBytes);
    return _sodium.xchacha20Poly1305Decrypt(
      key32: _wrapKey32,
      nonce24: nonce,
      ciphertextAndTag: cipher,
      aad: Uint8List.fromList(_aadBytes),
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sodium.memzeroBytes(_wrapKey32);
  }
}
