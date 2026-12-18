import 'dart:io';

import 'package:flutter/services.dart';

import 'atomic_fs.dart';
import 'sodium_ffi.dart';
import 'windows_dpapi.dart';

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
