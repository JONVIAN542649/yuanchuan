import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _SodiumInitNative = Int32 Function();
typedef _SodiumInitDart = int Function();

typedef _SodiumVersionStrNative = Pointer<Utf8> Function();
typedef _SodiumVersionStrDart = Pointer<Utf8> Function();

typedef _SodiumVersionIntNative = Int32 Function();
typedef _SodiumVersionIntDart = int Function();

typedef _RandomBytesBufNative = Void Function(Pointer<Uint8> buf, Size size);
typedef _RandomBytesBufDart = void Function(Pointer<Uint8> buf, int size);

typedef _SodiumMallocNative = Pointer<Uint8> Function(Size size);
typedef _SodiumMallocDart = Pointer<Uint8> Function(int size);

typedef _SodiumFreeNative = Void Function(Pointer<Void> ptr);
typedef _SodiumFreeDart = void Function(Pointer<Void> ptr);

typedef _SodiumMemzeroNative = Void Function(Pointer<Uint8> pnt, Size len);
typedef _SodiumMemzeroDart = void Function(Pointer<Uint8> pnt, int len);

typedef _SodiumMemcmpNative = Int32 Function(
    Pointer<Uint8> b1, Pointer<Uint8> b2, Size len);
typedef _SodiumMemcmpDart = int Function(
    Pointer<Uint8> b1, Pointer<Uint8> b2, int len);

typedef _CryptoPwhashNative = Int32 Function(
  Pointer<Uint8> out,
  Uint64 outlen,
  Pointer<Uint8> passwd,
  Uint64 passwdlen,
  Pointer<Uint8> salt,
  Uint64 opslimit,
  Size memlimit,
  Int32 alg,
);
typedef _CryptoPwhashDart = int Function(
  Pointer<Uint8> out,
  int outlen,
  Pointer<Uint8> passwd,
  int passwdlen,
  Pointer<Uint8> salt,
  int opslimit,
  int memlimit,
  int alg,
);

typedef _HkdfExtractNative = Int32 Function(
  Pointer<Uint8> prk,
  Pointer<Uint8> salt,
  Size saltLen,
  Pointer<Uint8> ikm,
  Size ikmLen,
);
typedef _HkdfExtractDart = int Function(
  Pointer<Uint8> prk,
  Pointer<Uint8> salt,
  int saltLen,
  Pointer<Uint8> ikm,
  int ikmLen,
);

typedef _HkdfExpandNative = Int32 Function(
  Pointer<Uint8> out,
  Size outLen,
  Pointer<Uint8> ctx,
  Size ctxLen,
  Pointer<Uint8> prk,
);
typedef _HkdfExpandDart = int Function(
  Pointer<Uint8> out,
  int outLen,
  Pointer<Uint8> ctx,
  int ctxLen,
  Pointer<Uint8> prk,
);

typedef _XChaChaEncryptNative = Int32 Function(
  Pointer<Uint8> c,
  Pointer<Uint64> clenP,
  Pointer<Uint8> m,
  Uint64 mlen,
  Pointer<Uint8> ad,
  Uint64 adlen,
  Pointer<Uint8> nsec,
  Pointer<Uint8> npub,
  Pointer<Uint8> k,
);
typedef _XChaChaEncryptDart = int Function(
  Pointer<Uint8> c,
  Pointer<Uint64> clenP,
  Pointer<Uint8> m,
  int mlen,
  Pointer<Uint8> ad,
  int adlen,
  Pointer<Uint8> nsec,
  Pointer<Uint8> npub,
  Pointer<Uint8> k,
);

typedef _XChaChaDecryptNative = Int32 Function(
  Pointer<Uint8> m,
  Pointer<Uint64> mlenP,
  Pointer<Uint8> nsec,
  Pointer<Uint8> c,
  Uint64 clen,
  Pointer<Uint8> ad,
  Uint64 adlen,
  Pointer<Uint8> npub,
  Pointer<Uint8> k,
);
typedef _XChaChaDecryptDart = int Function(
  Pointer<Uint8> m,
  Pointer<Uint64> mlenP,
  Pointer<Uint8> nsec,
  Pointer<Uint8> c,
  int clen,
  Pointer<Uint8> ad,
  int adlen,
  Pointer<Uint8> npub,
  Pointer<Uint8> k,
);

typedef _SignSeedKeypairNative = Int32 Function(
    Pointer<Uint8> pk, Pointer<Uint8> sk, Pointer<Uint8> seed);
typedef _SignSeedKeypairDart = int Function(
    Pointer<Uint8> pk, Pointer<Uint8> sk, Pointer<Uint8> seed);

typedef _SignDetachedNative = Int32 Function(
  Pointer<Uint8> sig,
  Pointer<Uint64> siglenP,
  Pointer<Uint8> m,
  Uint64 mlen,
  Pointer<Uint8> sk,
);
typedef _SignDetachedDart = int Function(
  Pointer<Uint8> sig,
  Pointer<Uint64> siglenP,
  Pointer<Uint8> m,
  int mlen,
  Pointer<Uint8> sk,
);

typedef _SignVerifyDetachedNative = Int32 Function(
  Pointer<Uint8> sig,
  Pointer<Uint8> m,
  Uint64 mlen,
  Pointer<Uint8> pk,
);
typedef _SignVerifyDetachedDart = int Function(
  Pointer<Uint8> sig,
  Pointer<Uint8> m,
  int mlen,
  Pointer<Uint8> pk,
);

typedef _AuthHmacSha256Native = Int32 Function(
    Pointer<Uint8> out, Pointer<Uint8> input, Uint64 inlen, Pointer<Uint8> k);
typedef _AuthHmacSha256Dart = int Function(
    Pointer<Uint8> out, Pointer<Uint8> input, int inlen, Pointer<Uint8> k);

typedef _AuthHmacSha256VerifyNative = Int32 Function(
    Pointer<Uint8> h, Pointer<Uint8> input, Uint64 inlen, Pointer<Uint8> k);
typedef _AuthHmacSha256VerifyDart = int Function(
    Pointer<Uint8> h, Pointer<Uint8> input, int inlen, Pointer<Uint8> k);

typedef _HashSha256Native = Int32 Function(
    Pointer<Uint8> out, Pointer<Uint8> input, Uint64 inlen);
typedef _HashSha256Dart = int Function(
    Pointer<Uint8> out, Pointer<Uint8> input, int inlen);

class SodiumException implements Exception {
  SodiumException(this.message);
  final String message;

  @override
  String toString() => 'SodiumException: $message';
}

/// FFI bindings to `libsodium >= 1.0.19` for the YuanChuan password vault.
class SodiumFfi {
  SodiumFfi._(DynamicLibrary lib)
      : _init = lib.lookupFunction<_SodiumInitNative, _SodiumInitDart>(
            'sodium_init'),
        _versionString =
            lib.lookupFunction<_SodiumVersionStrNative, _SodiumVersionStrDart>(
                'sodium_version_string'),
        _versionMajor =
            lib.lookupFunction<_SodiumVersionIntNative, _SodiumVersionIntDart>(
                'sodium_library_version_major'),
        _versionMinor =
            lib.lookupFunction<_SodiumVersionIntNative, _SodiumVersionIntDart>(
                'sodium_library_version_minor'),
        _randomBytesBuf =
            lib.lookupFunction<_RandomBytesBufNative, _RandomBytesBufDart>(
                'randombytes_buf'),
        _sodiumMalloc =
            lib.lookupFunction<_SodiumMallocNative, _SodiumMallocDart>(
                'sodium_malloc'),
        _sodiumFree = lib.lookupFunction<_SodiumFreeNative, _SodiumFreeDart>(
            'sodium_free'),
        _sodiumMemzero =
            lib.lookupFunction<_SodiumMemzeroNative, _SodiumMemzeroDart>(
                'sodium_memzero'),
        _sodiumMemcmp =
            lib.lookupFunction<_SodiumMemcmpNative, _SodiumMemcmpDart>(
                'sodium_memcmp'),
        _cryptoPwhash =
            lib.lookupFunction<_CryptoPwhashNative, _CryptoPwhashDart>(
                'crypto_pwhash'),
        _hkdfExtract =
            lib.lookupFunction<_HkdfExtractNative, _HkdfExtractDart>(
                'crypto_kdf_hkdf_sha256_extract'),
        _hkdfExpand = lib.lookupFunction<_HkdfExpandNative, _HkdfExpandDart>(
            'crypto_kdf_hkdf_sha256_expand'),
        _xchachaEncrypt =
            lib.lookupFunction<_XChaChaEncryptNative, _XChaChaEncryptDart>(
                'crypto_aead_xchacha20poly1305_ietf_encrypt'),
        _xchachaDecrypt =
            lib.lookupFunction<_XChaChaDecryptNative, _XChaChaDecryptDart>(
                'crypto_aead_xchacha20poly1305_ietf_decrypt'),
        _signSeedKeypair =
            lib.lookupFunction<_SignSeedKeypairNative, _SignSeedKeypairDart>(
                'crypto_sign_seed_keypair'),
        _signDetached =
            lib.lookupFunction<_SignDetachedNative, _SignDetachedDart>(
                'crypto_sign_detached'),
        _signVerifyDetached = lib.lookupFunction<_SignVerifyDetachedNative,
            _SignVerifyDetachedDart>('crypto_sign_verify_detached'),
        _hmacSha256 =
            lib.lookupFunction<_AuthHmacSha256Native, _AuthHmacSha256Dart>(
                'crypto_auth_hmacsha256'),
        _hmacSha256Verify = lib.lookupFunction<_AuthHmacSha256VerifyNative,
            _AuthHmacSha256VerifyDart>('crypto_auth_hmacsha256_verify'),
        _sha256 = lib.lookupFunction<_HashSha256Native, _HashSha256Dart>(
            'crypto_hash_sha256');

  static const int argon2id13Alg = 2;
  static const int xchachaKeyBytes = 32;
  static const int xchachaNonceBytes = 24;
  static const int xchachaTagBytes = 16;
  static const int ed25519SeedBytes = 32;
  static const int ed25519PublicKeyBytes = 32;
  static const int ed25519SecretKeyBytes = 64;
  static const int ed25519SignatureBytes = 64;
  static const int hmacSha256Bytes = 32;
  static const int sha256Bytes = 32;

  static SodiumFfi? _instance;

  final _SodiumInitDart _init;
  final _SodiumVersionStrDart _versionString;
  final _SodiumVersionIntDart _versionMajor;
  final _SodiumVersionIntDart _versionMinor;
  final _RandomBytesBufDart _randomBytesBuf;
  final _SodiumMallocDart _sodiumMalloc;
  final _SodiumFreeDart _sodiumFree;
  final _SodiumMemzeroDart _sodiumMemzero;
  final _SodiumMemcmpDart _sodiumMemcmp;
  final _CryptoPwhashDart _cryptoPwhash;
  final _HkdfExtractDart _hkdfExtract;
  final _HkdfExpandDart _hkdfExpand;
  final _XChaChaEncryptDart _xchachaEncrypt;
  final _XChaChaDecryptDart _xchachaDecrypt;
  final _SignSeedKeypairDart _signSeedKeypair;
  final _SignDetachedDart _signDetached;
  final _SignVerifyDetachedDart _signVerifyDetached;
  final _AuthHmacSha256Dart _hmacSha256;
  final _AuthHmacSha256VerifyDart _hmacSha256Verify;
  final _HashSha256Dart _sha256;

  /// Optional test hook simulating CSPRNG failure (fail-closed).
  bool simulateCsprngFailure = false;

  static SodiumFfi open() {
    final existing = _instance;
    if (existing != null) return existing;

    final lib = _loadLibrary();
    final sodium = SodiumFfi._(lib);
    final rc = sodium._init();
    if (rc < 0) {
      throw SodiumException('sodium_init() failed with code $rc');
    }

    // Enforce libsodium >= 1.0.19 (required for HKDF-SHA256).
    final verStr = sodium.versionString;
    if (!_isVersionAtLeast1019(verStr)) {
      throw SodiumException(
          'libsodium >= 1.0.19 required, found "$verStr" (${sodium.libraryVersionMajor}.${sodium.libraryVersionMinor})');
    }
    _instance = sodium;
    return sodium;
  }

  static DynamicLibrary _loadLibrary() {
    if (Platform.isWindows) {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final candidates = <String>[
        '$exeDir\\libsodium.dll',
        '${Directory.current.path}\\third_party\\libsodium\\windows\\x64\\libsodium.dll',
        'libsodium.dll',
      ];
      for (final path in candidates) {
        if (path == 'libsodium.dll' || File(path).existsSync()) {
          try {
            return DynamicLibrary.open(path);
          } catch (_) {
            // Try next candidate.
          }
        }
      }
      throw SodiumException('Could not locate libsodium.dll');
    }
    if (Platform.isAndroid || Platform.isLinux) {
      return DynamicLibrary.open('libsodium.so');
    }
    throw SodiumException('Unsupported platform: ${Platform.operatingSystem}');
  }

  static bool _isVersionAtLeast1019(String ver) {
    final parts = ver.split('.');
    if (parts.length < 3) return false;
    final major = int.tryParse(parts[0]) ?? 0;
    final minor = int.tryParse(parts[1]) ?? 0;
    final patch = int.tryParse(parts[2].split('-').first) ?? 0;
    if (major != 1) return major > 1;
    if (minor != 0) return minor > 0;
    return patch >= 19;
  }

  String get versionString => _versionString().toDartString();
  int get libraryVersionMajor => _versionMajor();
  int get libraryVersionMinor => _versionMinor();

  /// Fail-closed CSPRNG backed by `randombytes_buf`.
  Uint8List randomBytes(int length) {
    if (length < 0) throw ArgumentError.value(length, 'length');
    if (simulateCsprngFailure) {
      throw SodiumException('OS CSPRNG entropy failure (fail-closed)');
    }
    if (length == 0) return Uint8List(0);
    final ptr = calloc<Uint8>(length);
    try {
      _randomBytesBuf(ptr, length);
      return Uint8List.fromList(ptr.asTypedList(length));
    } finally {
      _sodiumMemzero(ptr, length);
      calloc.free(ptr);
    }
  }

  /// Generates a 16-byte RFC 4122 UUID v4 using the fail-closed CSPRNG.
  Uint8List randomUuidV4() {
    final b = randomBytes(16);
    b[6] = (b[6] & 0x0F) | 0x40;
    b[8] = (b[8] & 0x3F) | 0x80;
    return b;
  }

  void memzeroPointer(Pointer<Uint8> ptr, int length) {
    if (ptr != nullptr && length > 0) {
      _sodiumMemzero(ptr, length);
    }
  }

  void memzeroBytes(Uint8List bytes) {
    bytes.fillRange(0, bytes.length, 0);
  }

  bool constantTimeEquals(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    if (a.isEmpty) return true;
    final pa = calloc<Uint8>(a.length);
    final pb = calloc<Uint8>(b.length);
    try {
      pa.asTypedList(a.length).setAll(0, a);
      pb.asTypedList(b.length).setAll(0, b);
      return _sodiumMemcmp(pa, pb, a.length) == 0;
    } finally {
      _sodiumMemzero(pa, a.length);
      _sodiumMemzero(pb, b.length);
      calloc.free(pa);
      calloc.free(pb);
    }
  }

  Uint8List sha256(Uint8List data) {
    final outPtr = calloc<Uint8>(sha256Bytes);
    final inPtr = calloc<Uint8>(data.isEmpty ? 1 : data.length);
    try {
      if (data.isNotEmpty) {
        inPtr.asTypedList(data.length).setAll(0, data);
      }
      final rc = _sha256(outPtr, inPtr, data.length);
      if (rc != 0) throw SodiumException('crypto_hash_sha256 failed ($rc)');
      return Uint8List.fromList(outPtr.asTypedList(sha256Bytes));
    } finally {
      if (data.isNotEmpty) _sodiumMemzero(inPtr, data.length);
      _sodiumMemzero(outPtr, sha256Bytes);
      calloc.free(inPtr);
      calloc.free(outPtr);
    }
  }

  Uint8List hmacSha256(Uint8List key32, Uint8List data) {
    if (key32.length != 32) {
      throw ArgumentError.value(key32.length, 'key32.length', 'Must be 32B');
    }
    final keyPtr = calloc<Uint8>(32);
    final inPtr = calloc<Uint8>(data.isEmpty ? 1 : data.length);
    final outPtr = calloc<Uint8>(hmacSha256Bytes);
    try {
      keyPtr.asTypedList(32).setAll(0, key32);
      if (data.isNotEmpty) {
        inPtr.asTypedList(data.length).setAll(0, data);
      }
      final rc = _hmacSha256(outPtr, inPtr, data.length, keyPtr);
      if (rc != 0) {
        throw SodiumException('crypto_auth_hmacsha256 failed ($rc)');
      }
      return Uint8List.fromList(outPtr.asTypedList(hmacSha256Bytes));
    } finally {
      _sodiumMemzero(keyPtr, 32);
      if (data.isNotEmpty) _sodiumMemzero(inPtr, data.length);
      _sodiumMemzero(outPtr, hmacSha256Bytes);
      calloc.free(keyPtr);
      calloc.free(inPtr);
      calloc.free(outPtr);
    }
  }

  bool hmacSha256Verify(Uint8List key32, Uint8List data, Uint8List mac32) {
    if (key32.length != 32 || mac32.length != 32) return false;
    final keyPtr = calloc<Uint8>(32);
    final macPtr = calloc<Uint8>(32);
    final inPtr = calloc<Uint8>(data.isEmpty ? 1 : data.length);
    try {
      keyPtr.asTypedList(32).setAll(0, key32);
      macPtr.asTypedList(32).setAll(0, mac32);
      if (data.isNotEmpty) {
        inPtr.asTypedList(data.length).setAll(0, data);
      }
      return _hmacSha256Verify(macPtr, inPtr, data.length, keyPtr) == 0;
    } finally {
      _sodiumMemzero(keyPtr, 32);
      _sodiumMemzero(macPtr, 32);
      if (data.isNotEmpty) _sodiumMemzero(inPtr, data.length);
      calloc.free(keyPtr);
      calloc.free(macPtr);
      calloc.free(inPtr);
    }
  }

  /// Argon2id v0x13 (`p == 1`, 16B salt, 32B output).
  void argon2idInto({
    required Uint8List passwordUtf8,
    required Uint8List salt16,
    required int mKiB,
    required int t,
    required Pointer<Uint8> outPtr,
    int outLen = 32,
  }) {
    if (salt16.length != 16) {
      throw ArgumentError.value(salt16.length, 'salt16.length', 'Must be 16B');
    }
    final pwdPtr =
        calloc<Uint8>(passwordUtf8.isEmpty ? 1 : passwordUtf8.length);
    final saltPtr = calloc<Uint8>(16);
    try {
      if (passwordUtf8.isNotEmpty) {
        pwdPtr.asTypedList(passwordUtf8.length).setAll(0, passwordUtf8);
      }
      saltPtr.asTypedList(16).setAll(0, salt16);
      final rc = _cryptoPwhash(
        outPtr,
        outLen,
        pwdPtr,
        passwordUtf8.length,
        saltPtr,
        t,
        mKiB * 1024,
        argon2id13Alg,
      );
      if (rc != 0) {
        throw SodiumException('crypto_pwhash(Argon2id) failed ($rc)');
      }
    } finally {
      if (passwordUtf8.isNotEmpty) {
        _sodiumMemzero(pwdPtr, passwordUtf8.length);
      }
      _sodiumMemzero(saltPtr, 16);
      calloc.free(pwdPtr);
      calloc.free(saltPtr);
    }
  }

  Uint8List argon2id({
    required Uint8List passwordUtf8,
    required Uint8List salt16,
    required int mKiB,
    required int t,
    int outLen = 32,
  }) {
    final outPtr = calloc<Uint8>(outLen);
    try {
      argon2idInto(
        passwordUtf8: passwordUtf8,
        salt16: salt16,
        mKiB: mKiB,
        t: t,
        outPtr: outPtr,
        outLen: outLen,
      );
      return Uint8List.fromList(outPtr.asTypedList(outLen));
    } finally {
      _sodiumMemzero(outPtr, outLen);
      calloc.free(outPtr);
    }
  }

  void hkdfSha256Into({
    required Pointer<Uint8> ikmPtr,
    required int ikmLen,
    required Uint8List salt,
    required Uint8List info,
    required Pointer<Uint8> outPtr,
    int outLen = 32,
  }) {
    final prkPtr = calloc<Uint8>(32);
    final saltPtr = calloc<Uint8>(salt.isEmpty ? 1 : salt.length);
    final infoPtr = calloc<Uint8>(info.isEmpty ? 1 : info.length);
    try {
      if (salt.isNotEmpty) {
        saltPtr.asTypedList(salt.length).setAll(0, salt);
      }
      if (info.isNotEmpty) {
        infoPtr.asTypedList(info.length).setAll(0, info);
      }
      final rc1 = _hkdfExtract(
        prkPtr,
        salt.isEmpty ? nullptr : saltPtr,
        salt.length,
        ikmPtr,
        ikmLen,
      );
      if (rc1 != 0) {
        throw SodiumException('crypto_kdf_hkdf_sha256_extract failed ($rc1)');
      }
      final rc2 = _hkdfExpand(
        outPtr,
        outLen,
        info.isEmpty ? nullptr : infoPtr,
        info.length,
        prkPtr,
      );
      if (rc2 != 0) {
        throw SodiumException('crypto_kdf_hkdf_sha256_expand failed ($rc2)');
      }
    } finally {
      _sodiumMemzero(prkPtr, 32);
      if (salt.isNotEmpty) _sodiumMemzero(saltPtr, salt.length);
      if (info.isNotEmpty) _sodiumMemzero(infoPtr, info.length);
      calloc.free(prkPtr);
      calloc.free(saltPtr);
      calloc.free(infoPtr);
    }
  }

  Uint8List hkdfSha256({
    required Uint8List ikm,
    required Uint8List salt,
    required Uint8List info,
    int outLen = 32,
  }) {
    final ikmPtr = calloc<Uint8>(ikm.isEmpty ? 1 : ikm.length);
    final outPtr = calloc<Uint8>(outLen);
    try {
      if (ikm.isNotEmpty) {
        ikmPtr.asTypedList(ikm.length).setAll(0, ikm);
      }
      hkdfSha256Into(
        ikmPtr: ikmPtr,
        ikmLen: ikm.length,
        salt: salt,
        info: info,
        outPtr: outPtr,
        outLen: outLen,
      );
      return Uint8List.fromList(outPtr.asTypedList(outLen));
    } finally {
      if (ikm.isNotEmpty) _sodiumMemzero(ikmPtr, ikm.length);
      _sodiumMemzero(outPtr, outLen);
      calloc.free(ikmPtr);
      calloc.free(outPtr);
    }
  }

  Uint8List xchacha20Poly1305EncryptWithKeyPtr({
    required Pointer<Uint8> keyPtr,
    required Uint8List nonce24,
    required Uint8List plaintext,
    required Uint8List aad,
  }) {
    if (nonce24.length != xchachaNonceBytes) {
      throw ArgumentError.value(
          nonce24.length, 'nonce24.length', 'Must be 24B');
    }
    final ptPtr = calloc<Uint8>(plaintext.isEmpty ? 1 : plaintext.length);
    final adPtr = calloc<Uint8>(aad.isEmpty ? 1 : aad.length);
    final npubPtr = calloc<Uint8>(xchachaNonceBytes);
    final outLen = plaintext.length + xchachaTagBytes;
    final cPtr = calloc<Uint8>(outLen);
    final clenP = calloc<Uint64>(1);
    try {
      if (plaintext.isNotEmpty) {
        ptPtr.asTypedList(plaintext.length).setAll(0, plaintext);
      }
      if (aad.isNotEmpty) {
        adPtr.asTypedList(aad.length).setAll(0, aad);
      }
      npubPtr.asTypedList(xchachaNonceBytes).setAll(0, nonce24);
      final rc = _xchachaEncrypt(
        cPtr,
        clenP,
        plaintext.isEmpty ? nullptr : ptPtr,
        plaintext.length,
        aad.isEmpty ? nullptr : adPtr,
        aad.length,
        nullptr,
        npubPtr,
        keyPtr,
      );
      if (rc != 0) {
        throw SodiumException('XChaCha20-Poly1305 encrypt failed ($rc)');
      }
      return Uint8List.fromList(cPtr.asTypedList(clenP.value));
    } finally {
      if (plaintext.isNotEmpty) _sodiumMemzero(ptPtr, plaintext.length);
      if (aad.isNotEmpty) _sodiumMemzero(adPtr, aad.length);
      _sodiumMemzero(npubPtr, xchachaNonceBytes);
      calloc.free(ptPtr);
      calloc.free(adPtr);
      calloc.free(npubPtr);
      calloc.free(cPtr);
      calloc.free(clenP);
    }
  }

  Uint8List xchacha20Poly1305DecryptWithKeyPtr({
    required Pointer<Uint8> keyPtr,
    required Uint8List nonce24,
    required Uint8List ciphertextAndTag,
    required Uint8List aad,
  }) {
    if (nonce24.length != xchachaNonceBytes) {
      throw ArgumentError.value(
          nonce24.length, 'nonce24.length', 'Must be 24B');
    }
    if (ciphertextAndTag.length < xchachaTagBytes) {
      throw SodiumException('Ciphertext shorter than 16B Poly1305 tag');
    }
    final cPtr = calloc<Uint8>(ciphertextAndTag.length);
    final adPtr = calloc<Uint8>(aad.isEmpty ? 1 : aad.length);
    final npubPtr = calloc<Uint8>(xchachaNonceBytes);
    final maxPtLen = ciphertextAndTag.length - xchachaTagBytes;
    final mPtr = calloc<Uint8>(maxPtLen == 0 ? 1 : maxPtLen);
    final mlenP = calloc<Uint64>(1);
    try {
      cPtr.asTypedList(ciphertextAndTag.length).setAll(0, ciphertextAndTag);
      if (aad.isNotEmpty) {
        adPtr.asTypedList(aad.length).setAll(0, aad);
      }
      npubPtr.asTypedList(xchachaNonceBytes).setAll(0, nonce24);
      final rc = _xchachaDecrypt(
        maxPtLen == 0 ? nullptr : mPtr,
        mlenP,
        nullptr,
        cPtr,
        ciphertextAndTag.length,
        aad.isEmpty ? nullptr : adPtr,
        aad.length,
        npubPtr,
        keyPtr,
      );
      if (rc != 0) {
        throw SodiumException('XChaCha20-Poly1305 authentication failed');
      }
      return Uint8List.fromList(mPtr.asTypedList(mlenP.value));
    } finally {
      _sodiumMemzero(cPtr, ciphertextAndTag.length);
      if (aad.isNotEmpty) _sodiumMemzero(adPtr, aad.length);
      _sodiumMemzero(npubPtr, xchachaNonceBytes);
      if (maxPtLen > 0) _sodiumMemzero(mPtr, maxPtLen);
      calloc.free(cPtr);
      calloc.free(adPtr);
      calloc.free(npubPtr);
      calloc.free(mPtr);
      calloc.free(mlenP);
    }
  }

  Uint8List xchacha20Poly1305Encrypt({
    required Uint8List key32,
    required Uint8List nonce24,
    required Uint8List plaintext,
    required Uint8List aad,
  }) {
    if (key32.length != xchachaKeyBytes) {
      throw ArgumentError.value(key32.length, 'key32.length', 'Must be 32B');
    }
    final keyPtr = calloc<Uint8>(32);
    try {
      keyPtr.asTypedList(32).setAll(0, key32);
      return xchacha20Poly1305EncryptWithKeyPtr(
        keyPtr: keyPtr,
        nonce24: nonce24,
        plaintext: plaintext,
        aad: aad,
      );
    } finally {
      _sodiumMemzero(keyPtr, 32);
      calloc.free(keyPtr);
    }
  }

  Uint8List xchacha20Poly1305Decrypt({
    required Uint8List key32,
    required Uint8List nonce24,
    required Uint8List ciphertextAndTag,
    required Uint8List aad,
  }) {
    if (key32.length != xchachaKeyBytes) {
      throw ArgumentError.value(key32.length, 'key32.length', 'Must be 32B');
    }
    final keyPtr = calloc<Uint8>(32);
    try {
      keyPtr.asTypedList(32).setAll(0, key32);
      return xchacha20Poly1305DecryptWithKeyPtr(
        keyPtr: keyPtr,
        nonce24: nonce24,
        ciphertextAndTag: ciphertextAndTag,
        aad: aad,
      );
    } finally {
      _sodiumMemzero(keyPtr, 32);
      calloc.free(keyPtr);
    }
  }

  ({Uint8List publicKey32, Uint8List secretKey64}) ed25519KeypairFromSeed(
      Uint8List seed32) {
    if (seed32.length != ed25519SeedBytes) {
      throw ArgumentError.value(
          seed32.length, 'seed32.length', 'Must be 32B');
    }
    final seedPtr = calloc<Uint8>(32);
    final pkPtr = calloc<Uint8>(32);
    final skPtr = calloc<Uint8>(64);
    try {
      seedPtr.asTypedList(32).setAll(0, seed32);
      final rc = _signSeedKeypair(pkPtr, skPtr, seedPtr);
      if (rc != 0) {
        throw SodiumException('crypto_sign_seed_keypair failed ($rc)');
      }
      return (
        publicKey32: Uint8List.fromList(pkPtr.asTypedList(32)),
        secretKey64: Uint8List.fromList(skPtr.asTypedList(64)),
      );
    } finally {
      _sodiumMemzero(seedPtr, 32);
      _sodiumMemzero(pkPtr, 32);
      _sodiumMemzero(skPtr, 64);
      calloc.free(seedPtr);
      calloc.free(pkPtr);
      calloc.free(skPtr);
    }
  }

  Uint8List ed25519SignDetached(Uint8List message, Uint8List secretKey64) {
    if (secretKey64.length != ed25519SecretKeyBytes) {
      throw ArgumentError.value(
          secretKey64.length, 'secretKey64.length', 'Must be 64B');
    }
    final msgPtr = calloc<Uint8>(message.isEmpty ? 1 : message.length);
    final skPtr = calloc<Uint8>(64);
    final sigPtr = calloc<Uint8>(64);
    final sigLenP = calloc<Uint64>(1);
    try {
      if (message.isNotEmpty) {
        msgPtr.asTypedList(message.length).setAll(0, message);
      }
      skPtr.asTypedList(64).setAll(0, secretKey64);
      final rc = _signDetached(
        sigPtr,
        sigLenP,
        message.isEmpty ? nullptr : msgPtr,
        message.length,
        skPtr,
      );
      if (rc != 0) {
        throw SodiumException('crypto_sign_detached failed ($rc)');
      }
      return Uint8List.fromList(sigPtr.asTypedList(sigLenP.value));
    } finally {
      if (message.isNotEmpty) _sodiumMemzero(msgPtr, message.length);
      _sodiumMemzero(skPtr, 64);
      calloc.free(msgPtr);
      calloc.free(skPtr);
      calloc.free(sigPtr);
      calloc.free(sigLenP);
    }
  }

  /// Strict libsodium Ed25519 verification (rejects non-canonical S & small-order points).
  bool ed25519VerifyDetached(
      Uint8List signature64, Uint8List message, Uint8List publicKey32) {
    if (signature64.length != ed25519SignatureBytes ||
        publicKey32.length != ed25519PublicKeyBytes) {
      return false;
    }
    final sigPtr = calloc<Uint8>(64);
    final msgPtr = calloc<Uint8>(message.isEmpty ? 1 : message.length);
    final pkPtr = calloc<Uint8>(32);
    try {
      sigPtr.asTypedList(64).setAll(0, signature64);
      if (message.isNotEmpty) {
        msgPtr.asTypedList(message.length).setAll(0, message);
      }
      pkPtr.asTypedList(32).setAll(0, publicKey32);
      return _signVerifyDetached(
            sigPtr,
            message.isEmpty ? nullptr : msgPtr,
            message.length,
            pkPtr,
          ) ==
          0;
    } finally {
      _sodiumMemzero(sigPtr, 64);
      if (message.isNotEmpty) _sodiumMemzero(msgPtr, message.length);
      _sodiumMemzero(pkPtr, 32);
      calloc.free(sigPtr);
      calloc.free(msgPtr);
      calloc.free(pkPtr);
    }
  }

  Pointer<Uint8> _allocLockedOrFallback(
    int size, {
    bool simulateMemlockFailure = false,
  }) {
    if (!simulateMemlockFailure) {
      final locked = _sodiumMalloc(size);
      if (locked != nullptr) {
        return locked;
      }
    }
    return nullptr;
  }
}

/// Fixed 2-buffer native memory pool per unlocked vault (RFC v2.4 Bug 4 fix).
///
/// Never allocates `sodium_malloc` per entry/objectId; avoids `RLIMIT_MEMLOCK` OOM.
class VaultNativePool {
  VaultNativePool._(
    this._sodium,
    this.keySlotPtr,
    this._keySlotIsSodiumLocked,
    this.workBufferPtr,
    this._workBufferIsSodiumLocked,
  );

  static const int keySlotBytes = 256;
  static const int workBufferBytes = 64 * 1024;

  static const int offsetDek = 0;
  static const int offsetManifestKey = 32;
  static const int offsetConflictAliasKey = 64;
  static const int offsetScratchObjKey = 96;
  static const int offsetScratchKek = 128;

  final SodiumFfi _sodium;
  final Pointer<Uint8> keySlotPtr;
  final bool _keySlotIsSodiumLocked;
  final Pointer<Uint8> workBufferPtr;
  final bool _workBufferIsSodiumLocked;
  bool _disposed = false;

  factory VaultNativePool.allocate(
    SodiumFfi sodium, {
    bool simulateMemlockFailure = false,
  }) {
    var keyLocked = true;
    var keyPtr = sodium._allocLockedOrFallback(
      keySlotBytes,
      simulateMemlockFailure: simulateMemlockFailure,
    );
    if (keyPtr == nullptr) {
      keyLocked = false;
      keyPtr = calloc<Uint8>(keySlotBytes);
    }

    var workLocked = true;
    var workPtr = sodium._allocLockedOrFallback(
      workBufferBytes,
      simulateMemlockFailure: simulateMemlockFailure,
    );
    if (workPtr == nullptr) {
      workLocked = false;
      workPtr = calloc<Uint8>(workBufferBytes);
    }

    return VaultNativePool._(sodium, keyPtr, keyLocked, workPtr, workLocked);
  }

  bool get isDisposed => _disposed;
  bool get isKeySlotLocked => _keySlotIsSodiumLocked;
  bool get isWorkBufferLocked => _workBufferIsSodiumLocked;

  Pointer<Uint8> get dekPtr {
    _checkAlive();
    return Pointer<Uint8>.fromAddress(keySlotPtr.address + offsetDek);
  }

  Pointer<Uint8> get manifestKeyPtr {
    _checkAlive();
    return Pointer<Uint8>.fromAddress(keySlotPtr.address + offsetManifestKey);
  }

  Pointer<Uint8> get conflictAliasKeyPtr {
    _checkAlive();
    return Pointer<Uint8>.fromAddress(
        keySlotPtr.address + offsetConflictAliasKey);
  }

  Pointer<Uint8> get scratchObjKeyPtr {
    _checkAlive();
    return Pointer<Uint8>.fromAddress(keySlotPtr.address + offsetScratchObjKey);
  }

  Pointer<Uint8> get scratchKekPtr {
    _checkAlive();
    return Pointer<Uint8>.fromAddress(keySlotPtr.address + offsetScratchKek);
  }

  void writeSlot(int offset, Uint8List bytes32) {
    _checkAlive();
    if (bytes32.length != 32) {
      throw ArgumentError.value(bytes32.length, 'bytes32.length', 'Must be 32');
    }
    keySlotPtr.asTypedList(keySlotBytes).setRange(offset, offset + 32, bytes32);
  }

  Uint8List copySlot(int offset) {
    _checkAlive();
    return Uint8List.fromList(
        keySlotPtr.asTypedList(keySlotBytes).sublist(offset, offset + 32));
  }

  void wipeSlot(int offset, [int length = 32]) {
    if (_disposed) return;
    _sodium.memzeroPointer(
      Pointer<Uint8>.fromAddress(keySlotPtr.address + offset),
      length,
    );
  }

  void _checkAlive() {
    if (_disposed) {
      throw StateError('VaultNativePool has been disposed');
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sodium.memzeroPointer(keySlotPtr, keySlotBytes);
    _sodium.memzeroPointer(workBufferPtr, workBufferBytes);
    if (_keySlotIsSodiumLocked) {
      _sodium._sodiumFree(keySlotPtr.cast<Void>());
    } else {
      calloc.free(keySlotPtr);
    }
    if (_workBufferIsSodiumLocked) {
      _sodium._sodiumFree(workBufferPtr.cast<Void>());
    } else {
      calloc.free(workBufferPtr);
    }
  }
}
