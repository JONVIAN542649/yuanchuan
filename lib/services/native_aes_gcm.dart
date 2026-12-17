import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _BCryptOpenAlgNative = Int32 Function(
  Pointer<Pointer<Void>> phAlgorithm,
  Pointer<Utf16> pszAlgId,
  Pointer<Utf16> pszImplementation,
  Uint32 dwFlags,
);
typedef _BCryptOpenAlgDart = int Function(
  Pointer<Pointer<Void>> phAlgorithm,
  Pointer<Utf16> pszAlgId,
  Pointer<Utf16> pszImplementation,
  int dwFlags,
);

typedef _BCryptCloseAlgNative = Int32 Function(
  Pointer<Void> hAlgorithm,
  Uint32 dwFlags,
);
typedef _BCryptCloseAlgDart = int Function(
  Pointer<Void> hAlgorithm,
  int dwFlags,
);

typedef _BCryptSetPropNative = Int32 Function(
  Pointer<Void> hObject,
  Pointer<Utf16> pszProperty,
  Pointer<Uint8> pbInput,
  Uint32 cbInput,
  Uint32 dwFlags,
);
typedef _BCryptSetPropDart = int Function(
  Pointer<Void> hObject,
  Pointer<Utf16> pszProperty,
  Pointer<Uint8> pbInput,
  int cbInput,
  int dwFlags,
);

typedef _BCryptGenKeyNative = Int32 Function(
  Pointer<Void> hAlgorithm,
  Pointer<Pointer<Void>> phKey,
  Pointer<Uint8> pbKeyObject,
  Uint32 cbKeyObject,
  Pointer<Uint8> pbSecret,
  Uint32 cbSecret,
  Uint32 dwFlags,
);
typedef _BCryptGenKeyDart = int Function(
  Pointer<Void> hAlgorithm,
  Pointer<Pointer<Void>> phKey,
  Pointer<Uint8> pbKeyObject,
  int cbKeyObject,
  Pointer<Uint8> pbSecret,
  int cbSecret,
  int dwFlags,
);

typedef _BCryptDestroyKeyNative = Int32 Function(Pointer<Void> hKey);
typedef _BCryptDestroyKeyDart = int Function(Pointer<Void> hKey);

typedef _BCryptCryptNative = Int32 Function(
  Pointer<Void> hKey,
  Pointer<Uint8> pbInput,
  Uint32 cbInput,
  Pointer<Uint8> pPaddingInfo,
  Pointer<Uint8> pbIV,
  Uint32 cbIV,
  Pointer<Uint8> pbOutput,
  Uint32 cbOutput,
  Pointer<Uint32> pcbResult,
  Uint32 dwFlags,
);
typedef _BCryptCryptDart = int Function(
  Pointer<Void> hKey,
  Pointer<Uint8> pbInput,
  int cbInput,
  Pointer<Uint8> pPaddingInfo,
  Pointer<Uint8> pbIV,
  int cbIV,
  Pointer<Uint8> pbOutput,
  int cbOutput,
  Pointer<Uint32> pcbResult,
  int dwFlags,
);

/// Windows CNG (`bcrypt.dll`) hardware-accelerated AES-256-GCM.
///
/// Wire format matches pure-Dart `AesGcm`: `[12B nonce][cipherText][16B tag]`.
class WindowsCngAesGcm {
  WindowsCngAesGcm._(
    this._alg,
    this._closeAlg,
    this._genKey,
    this._destroyKey,
    this._encrypt,
    this._decrypt,
  );

  static const _nonceLength = 12;
  static const _tagLength = 16;
  static const _authInfoSize = 88; // x64 BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO

  final Pointer<Void> _alg;
  final _BCryptCloseAlgDart _closeAlg;
  final _BCryptGenKeyDart _genKey;
  final _BCryptDestroyKeyDart _destroyKey;
  final _BCryptCryptDart _encrypt;
  final _BCryptCryptDart _decrypt;

  Pointer<Void>? _cachedKeyHandle;
  Uint8List? _cachedKeyBytes;
  bool _closed = false;

  static WindowsCngAesGcm? tryCreate() {
    if (!Platform.isWindows || sizeOf<IntPtr>() != 8) return null;
    try {
      final lib = DynamicLibrary.open('bcrypt.dll');
      final openAlg =
          lib.lookupFunction<_BCryptOpenAlgNative, _BCryptOpenAlgDart>(
              'BCryptOpenAlgorithmProvider');
      final closeAlg =
          lib.lookupFunction<_BCryptCloseAlgNative, _BCryptCloseAlgDart>(
              'BCryptCloseAlgorithmProvider');
      final setProp =
          lib.lookupFunction<_BCryptSetPropNative, _BCryptSetPropDart>(
              'BCryptSetProperty');
      final genKey = lib.lookupFunction<_BCryptGenKeyNative, _BCryptGenKeyDart>(
          'BCryptGenerateSymmetricKey');
      final destroyKey =
          lib.lookupFunction<_BCryptDestroyKeyNative, _BCryptDestroyKeyDart>(
              'BCryptDestroyKey');
      final encrypt = lib.lookupFunction<_BCryptCryptNative, _BCryptCryptDart>(
          'BCryptEncrypt');
      final decrypt = lib.lookupFunction<_BCryptCryptNative, _BCryptCryptDart>(
          'BCryptDecrypt');

      final phAlg = calloc<Pointer<Void>>();
      final algId = 'AES'.toNativeUtf16();
      final propName = 'ChainingMode'.toNativeUtf16();
      final propVal = 'ChainingModeGCM'.toNativeUtf16();
      try {
        if (openAlg(phAlg, algId, nullptr, 0) != 0) return null;
        final alg = phAlg.value;
        final valBytes = ('ChainingModeGCM'.length + 1) * 2;
        if (setProp(alg, propName, propVal.cast<Uint8>(), valBytes, 0) != 0) {
          closeAlg(alg, 0);
          return null;
        }
        return WindowsCngAesGcm._(
          alg,
          closeAlg,
          genKey,
          destroyKey,
          encrypt,
          decrypt,
        );
      } finally {
        calloc.free(phAlg);
        calloc.free(algId);
        calloc.free(propName);
        calloc.free(propVal);
      }
    } catch (_) {
      return null;
    }
  }

  Pointer<Void> _keyFor(Uint8List keyBytes) {
    final cached = _cachedKeyBytes;
    if (_cachedKeyHandle != null &&
        cached != null &&
        cached.length == keyBytes.length) {
      var same = true;
      for (var i = 0; i < keyBytes.length; i++) {
        if (cached[i] != keyBytes[i]) {
          same = false;
          break;
        }
      }
      if (same) return _cachedKeyHandle!;
    }
    if (_cachedKeyHandle != null) {
      _destroyKey(_cachedKeyHandle!);
      _cachedKeyHandle = null;
      _cachedKeyBytes = null;
    }
    final phKey = calloc<Pointer<Void>>();
    final pSecret = calloc<Uint8>(keyBytes.length);
    try {
      pSecret.asTypedList(keyBytes.length).setAll(0, keyBytes);
      final status =
          _genKey(_alg, phKey, nullptr, 0, pSecret, keyBytes.length, 0);
      if (status != 0) {
        throw StateError('BCryptGenerateSymmetricKey failed: 0x${status.toRadixString(16)}');
      }
      _cachedKeyHandle = phKey.value;
      _cachedKeyBytes = Uint8List.fromList(keyBytes);
      return _cachedKeyHandle!;
    } finally {
      calloc.free(phKey);
      calloc.free(pSecret);
    }
  }

  void _fillAuthInfo(
    Pointer<Uint8> info,
    Pointer<Uint8> pNonce,
    Pointer<Uint8> pTag,
  ) {
    final bd = info.asTypedList(_authInfoSize).buffer.asByteData();
    bd.setUint32(0, _authInfoSize, Endian.little);
    bd.setUint32(4, 1, Endian.little); // BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO_VERSION
    bd.setUint64(8, pNonce.address, Endian.little);
    bd.setUint32(16, _nonceLength, Endian.little);
    bd.setUint64(40, pTag.address, Endian.little);
    bd.setUint32(48, _tagLength, Endian.little);
  }

  Uint8List encrypt(Uint8List plain, Uint8List keyBytes, Uint8List nonce) {
    if (_closed) throw StateError('WindowsCngAesGcm 已关闭');
    if (nonce.length != _nonceLength) {
      throw ArgumentError.value(nonce.length, 'nonce.length');
    }
    final key = _keyFor(keyBytes);
    final inLen = plain.length;
    final pIn = calloc<Uint8>(inLen == 0 ? 1 : inLen);
    final pOut = calloc<Uint8>(inLen == 0 ? 1 : inLen);
    final pNonce = calloc<Uint8>(_nonceLength);
    final pTag = calloc<Uint8>(_tagLength);
    final pInfo = calloc<Uint8>(_authInfoSize);
    final pWritten = calloc<Uint32>();
    try {
      if (inLen > 0) pIn.asTypedList(inLen).setAll(0, plain);
      pNonce.asTypedList(_nonceLength).setAll(0, nonce);
      _fillAuthInfo(pInfo, pNonce, pTag);
      final status = _encrypt(
        key,
        pIn,
        inLen,
        pInfo,
        nullptr,
        0,
        pOut,
        inLen,
        pWritten,
        0,
      );
      if (status != 0) {
        throw StateError('BCryptEncrypt failed: 0x${status.toRadixString(16)}');
      }
      final cipherLen = pWritten.value;
      final frame = Uint8List(_nonceLength + cipherLen + _tagLength);
      frame.setRange(0, _nonceLength, nonce);
      if (cipherLen > 0) {
        frame.setRange(_nonceLength, _nonceLength + cipherLen,
            pOut.asTypedList(cipherLen));
      }
      frame.setRange(
          _nonceLength + cipherLen, frame.length, pTag.asTypedList(_tagLength));
      return frame;
    } finally {
      calloc.free(pIn);
      calloc.free(pOut);
      calloc.free(pNonce);
      calloc.free(pTag);
      calloc.free(pInfo);
      calloc.free(pWritten);
    }
  }

  Uint8List decrypt(Uint8List frame, Uint8List keyBytes) {
    if (_closed) throw StateError('WindowsCngAesGcm 已关闭');
    if (frame.length < _nonceLength + _tagLength) {
      throw const FormatException('AES-GCM 帧长度不足');
    }
    final key = _keyFor(keyBytes);
    final cipherLen = frame.length - _nonceLength - _tagLength;
    final pIn = calloc<Uint8>(cipherLen == 0 ? 1 : cipherLen);
    final pOut = calloc<Uint8>(cipherLen == 0 ? 1 : cipherLen);
    final pNonce = calloc<Uint8>(_nonceLength);
    final pTag = calloc<Uint8>(_tagLength);
    final pInfo = calloc<Uint8>(_authInfoSize);
    final pWritten = calloc<Uint32>();
    try {
      pNonce.asTypedList(_nonceLength).setRange(0, _nonceLength, frame, 0);
      if (cipherLen > 0) {
        pIn.asTypedList(cipherLen).setRange(0, cipherLen, frame, _nonceLength);
      }
      pTag
          .asTypedList(_tagLength)
          .setRange(0, _tagLength, frame, _nonceLength + cipherLen);
      _fillAuthInfo(pInfo, pNonce, pTag);
      final status = _decrypt(
        key,
        pIn,
        cipherLen,
        pInfo,
        nullptr,
        0,
        pOut,
        cipherLen,
        pWritten,
        0,
      );
      if (status != 0) {
        throw StateError('AES-GCM 认证校验失败');
      }
      final plainLen = pWritten.value;
      return Uint8List.fromList(pOut.asTypedList(plainLen));
    } finally {
      calloc.free(pIn);
      calloc.free(pOut);
      calloc.free(pNonce);
      calloc.free(pTag);
      calloc.free(pInfo);
      calloc.free(pWritten);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (_cachedKeyHandle != null) {
      _destroyKey(_cachedKeyHandle!);
      _cachedKeyHandle = null;
      _cachedKeyBytes = null;
    }
    _closeAlg(_alg, 0);
  }
}
