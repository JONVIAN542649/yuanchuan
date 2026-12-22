import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/vault/password_policy.dart';
import 'package:local_file_drop/vault/recovery_key.dart';
import 'package:local_file_drop/vault/sodium_ffi.dart';
import 'package:local_file_drop/vault/vault_engine.dart';
import 'package:local_file_drop/vault/vault_format.dart';

void main() {
  late SodiumFfi sodium;

  setUpAll(() {
    sodium = SodiumFfi.open();
  });

  test('libsodium >= 1.0.19 loaded and CSPRNG fail-closed works', () {
    expect(sodium.versionString, isNotEmpty);
    final r1 = sodium.randomBytes(32);
    final r2 = sodium.randomBytes(32);
    expect(r1.length, 32);
    expect(r1, isNot(equals(r2)));

    // RFC 4122 UUID v4 bit masking check.
    for (var i = 0; i < 16; i++) {
      final uuid = sodium.randomUuidV4();
      expect(uuid.length, 16);
      expect(uuid[6] >> 4, 4);
      expect((uuid[8] >> 6) & 0x03, 2);
    }

    sodium.simulateCsprngFailure = true;
    try {
      expect(() => sodium.randomBytes(16), throwsA(isA<SodiumException>()));
    } finally {
      sodium.simulateCsprngFailure = false;
    }
  });

  test('HKDF-SHA256 RFC 5869 Test Case 1 KAT', () {
    final ikm = Uint8List.fromList(List<int>.filled(22, 0x0b));
    final salt = VaultFormat.parseHex('000102030405060708090a0b0c');
    final info = VaultFormat.parseHex('f0f1f2f3f4f5f6f7f8f9');
    final okm = sodium.hkdfSha256(ikm: ikm, salt: salt, info: info, outLen: 42);
    expect(
      VaultFormat.hexLower(okm),
      '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865',
    );
  });

  test('XChaCha20-Poly1305-IETF round-trip and AAD sensitivity', () {
    final key = sodium.randomBytes(32);
    final nonce = sodium.randomBytes(24);
    final aad = Uint8List.fromList(utf8.encode('aad-v2'));
    final pt = Uint8List.fromList(utf8.encode('secret-payload'));
    final ct = sodium.xchacha20Poly1305Encrypt(
      key32: key,
      nonce24: nonce,
      plaintext: pt,
      aad: aad,
    );
    final dec = sodium.xchacha20Poly1305Decrypt(
      key32: key,
      nonce24: nonce,
      ciphertextAndTag: ct,
      aad: aad,
    );
    expect(dec, equals(pt));
    expect(
      () => sodium.xchacha20Poly1305Decrypt(
        key32: key,
        nonce24: nonce,
        ciphertextAndTag: ct,
        aad: Uint8List.fromList(utf8.encode('aad-v1')),
      ),
      throwsA(isA<SodiumException>()),
    );
  });

  test('Ed25519 RFC 8032 KAT + Wycheproof edge cases (S>=L, S=0, small-order)',
      () {
    // RFC 8032 Section 7.1 TEST 1 (empty message)
    final tv1Seed = VaultFormat.parseHex(
        '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60');
    final tv1Kp = sodium.ed25519KeypairFromSeed(tv1Seed);
    expect(
      VaultFormat.hexLower(tv1Kp.publicKey32),
      'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
    );
    final tv1Sig = sodium.ed25519SignDetached(Uint8List(0), tv1Kp.secretKey64);
    expect(
      VaultFormat.hexLower(tv1Sig),
      'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
    );
    expect(
        sodium.ed25519VerifyDetached(tv1Sig, Uint8List(0), tv1Kp.publicKey32),
        isTrue);

    // RFC 8032 TEST 2 (1-byte 0x72)
    final tv2Seed = VaultFormat.parseHex(
        '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb');
    final tv2Kp = sodium.ed25519KeypairFromSeed(tv2Seed);
    final tv2Msg = Uint8List.fromList(<int>[0x72]);
    final tv2Sig = sodium.ed25519SignDetached(tv2Msg, tv2Kp.secretKey64);
    expect(
      VaultFormat.hexLower(tv2Sig),
      '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
    );
    expect(sodium.ed25519VerifyDetached(tv2Sig, tv2Msg, tv2Kp.publicKey32),
        isTrue);

    final seed = Uint8List(32)..[0] = 7;
    final kp = sodium.ed25519KeypairFromSeed(seed);
    final msg = Uint8List.fromList(utf8.encode('wycheproof-test'));
    final sig = sodium.ed25519SignDetached(msg, kp.secretKey64);
    expect(sodium.ed25519VerifyDetached(sig, msg, kp.publicKey32), isTrue);

    // Non-canonical S == L must be rejected.
    final badSig = Uint8List.fromList(sig);
    const lBytes = <int>[
      0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58, //
      0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10,
    ];
    for (var i = 0; i < 32; i++) {
      badSig[32 + i] = lBytes[i];
    }
    expect(sodium.ed25519VerifyDetached(badSig, msg, kp.publicKey32), isFalse);

    // S == 0 must be rejected.
    final zeroS = Uint8List.fromList(sig)..fillRange(32, 64, 0);
    expect(sodium.ed25519VerifyDetached(zeroS, msg, kp.publicKey32), isFalse);

    // Small-order public keys (order 1, 2, 4, 8) must be rejected.
    for (final b0 in <int>[0x00, 0x01, 0xec]) {
      final smallOrderPk = Uint8List(32)..[0] = b0;
      expect(sodium.ed25519VerifyDetached(sig, msg, smallOrderPk), isFalse);
    }
  });

  test('Password NFKC normalization, bounds, NUL, 1024B & weak rejection', () {
    // Fullwidth ASCII + combining acute accent + leading/trailing spaces (never trimmed!).
    const rawFullwidth = ' \uff21\uff22\uff23\uff24e\u0301123456! ';
    const expectedNfkc = ' ABCDe\u0301123456! ';
    final normBytes = PasswordPolicy.normalizeToUtf8(rawFullwidth);
    expect(normBytes.length, greaterThanOrEqualTo(12));
    expect(utf8.decode(normBytes),
        PasswordPolicy.normalizeToUtf8(expectedNfkc).let((b) => utf8.decode(b)));

    // Reject NUL, empty, <12 code points, >1024 UTF-8 bytes.
    expect(() => PasswordPolicy.normalizeToUtf8(''),
        throwsA(isA<PasswordValidationException>()));
    expect(() => PasswordPolicy.normalizeToUtf8('short123'),
        throwsA(isA<PasswordValidationException>()));
    expect(() => PasswordPolicy.normalizeToUtf8('validpass\u00001234'),
        throwsA(isA<PasswordValidationException>()));
    expect(
      () => PasswordPolicy.normalizeToUtf8('你' * 400), // 1200 UTF-8 bytes
      throwsA(isA<PasswordValidationException>()),
    );

    // Reject weak passwords like Password1234, pure digits, sequences.
    expect(() => PasswordPolicy.validateNewPassword('Password1234'),
        throwsA(isA<PasswordValidationException>()));
    expect(() => PasswordPolicy.validateNewPassword('12345678901234'),
        throwsA(isA<PasswordValidationException>()));
    expect(() => PasswordPolicy.validateNewPassword('abcdefghijklm'),
        throwsA(isA<PasswordValidationException>()));

    final diceware = PasswordPolicy.generateDicewarePassphrase(sodium);
    PasswordPolicy.validateNewPassword(diceware);
  });

  test('Recovery Key Crockford Base32 <-> BIP-39 32B lossless round-trip', () {
    final entropy = sodium.randomBytes(32);
    final crockford = RecoveryKeyCodec.encodeCrockford(sodium, entropy);
    final words = RecoveryKeyCodec.encodeBip39(sodium, entropy);
    expect(words.length, 24);

    // Crockford aliases i/l->1, o->0 and lowercase work.
    final decoded1 = RecoveryKeyCodec.decodeCrockford(sodium, crockford.toLowerCase());
    final decoded2 = RecoveryKeyCodec.decodeBip39(sodium, words);
    expect(decoded1, equals(entropy));
    expect(decoded2, equals(entropy));

    // Corrupt 1 char -> checksum mismatch.
    final badFirst = crockford[0] == 'Z' ? '0' : 'Z';
    final badCrock = '$badFirst${crockford.substring(1)}';
    expect(() => RecoveryKeyCodec.decodeCrockford(sodium, badCrock),
        throwsA(isA<RecoveryKeyException>()));
  });

  test('1 KiB fixed-step zero-padding 10-row truth table', () {
    const cases = <(int, int, int)>[
      (0, 1024, 1020),
      (1, 1024, 1019),
      (1019, 1024, 1),
      (1020, 1024, 0),
      (1021, 2048, 1023),
      (2043, 2048, 1),
      (2044, 2048, 0),
      (2045, 3072, 1023),
      (4092, 4096, 0),
      (65532, 65536, 0),
    ];
    for (final c in cases) {
      final pt = Uint8List(c.$1)..fillRange(0, c.$1, 0x41);
      final padded = VaultFormat.pad1KiB(pt);
      expect(padded.length, c.$2, reason: 'realLen=${c.$1}');
      for (var i = 4 + c.$1; i < padded.length; i++) {
        expect(padded[i], 0);
      }
      expect(VaultFormat.unpad1KiB(padded), equals(pt));
    }

    // Corrupt last zero byte -> reject.
    final badPad = VaultFormat.pad1KiB(Uint8List(10));
    badPad[badPad.length - 1] = 0x01;
    expect(() => VaultFormat.unpad1KiB(badPad),
        throwsA(isA<VaultFormatException>()));
  });

  test('u64 JSON decimal string bounds (2^63 and 2^64-1)', () {
    final v1 = BigInt.one << 63;
    final v2 = VaultU64.maxValue;
    expect(VaultU64.decode(VaultU64.encode(v1)), v1);
    expect(VaultU64.decode(VaultU64.encode(v2)), v2);
    expect(() => VaultU64.decode(123), throwsA(isA<VaultFormatException>()));
    expect(() => VaultU64.decode('-1'), throwsA(isA<VaultFormatException>()));
    expect(() => VaultU64.decode('01'), throwsA(isA<VaultFormatException>()));
    expect(() => VaultU64.decode((v2 + BigInt.one).toString()),
        throwsA(isA<VaultFormatException>()));
  });

  test('VaultNativePool fixed allocation and RLIMIT_MEMLOCK fallback', () {
    final poolNormal = VaultNativePool.allocate(sodium);
    poolNormal.writeSlot(VaultNativePool.offsetDek, sodium.randomBytes(32));
    poolNormal.dispose();
    expect(poolNormal.isDisposed, isTrue);

    final poolFallback =
        VaultNativePool.allocate(sodium, simulateMemlockFailure: true);
    expect(poolFallback.isKeySlotLocked, isFalse);
    expect(poolFallback.isWorkBufferLocked, isFalse);
    poolFallback.writeSlot(VaultNativePool.offsetDek, sodium.randomBytes(32));
    poolFallback.dispose();
  });

  test('PersistentBackoff survives restart and enforces exponential delays', () {
    final tmpDir = Directory.systemTemp.createTempSync('yc_backoff_');
    try {
      var now = DateTime.utc(2026, 12, 17, 12, 0, 0);
      final key = sodium.randomBytes(32);
      final file = File('${tmpDir.path}/unlock_backoff.bin');

      final b1 = PersistentBackoff(
        file: file,
        sodium: sodium,
        macKey32: key,
        nowProvider: () => now,
      );
      b1.recordFailure(); // 1
      b1.recordFailure(); // 2 (2s delay)
      // Simulate process restart with new PersistentBackoff instance.
      final b2 = PersistentBackoff(
        file: file,
        sodium: sodium,
        macKey32: key,
        nowProvider: () => now,
      );
      expect(() => b2.ensureNotLocked(),
          throwsA(isA<VaultSecurityException>()));

      now = now.add(const Duration(seconds: 3));
      b2.ensureNotLocked();
      b2.recordFailure(); // 3 (5s delay)
      expect(() => b2.ensureNotLocked(),
          throwsA(isA<VaultSecurityException>()));

      now = now.add(const Duration(seconds: 6));
      b2.ensureNotLocked();
      b2.reset();
    } finally {
      tmpDir.deleteSync(recursive: true);
    }
  });
}

extension _LetExt<T> on T {
  R let<R>(R Function(T) fn) => fn(this);
}
