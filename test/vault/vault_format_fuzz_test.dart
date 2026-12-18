import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/vault/sodium_ffi.dart';
import 'package:local_file_drop/vault/vault_format.dart';

void main() {
  late SodiumFfi sodium;

  setUpAll(() {
    sodium = SodiumFfi.open();
  });

  VaultHeaderFile makeValidHeader() => VaultHeaderFile(
        vaultId: Uint8List.fromList(List<int>.generate(16, (i) => i + 1)),
        dekEpoch: 1,
        headerRevision: BigInt.one,
        vaultRootPubKey: Uint8List(32)..fillRange(0, 32, 0x22),
        masterSlotRevision: BigInt.one,
        mKiB: VaultFormat.minMemoryKiB,
        t: VaultFormat.minIterations,
        masterSalt: Uint8List(16)..fillRange(0, 16, 0x33),
        masterNonce: Uint8List(24)..fillRange(0, 24, 0x44),
        masterWrappedDek: Uint8List(48)..fillRange(0, 48, 0x55),
        recoverySlotRevision: BigInt.one,
        recoverySalt: Uint8List(16)..fillRange(0, 16, 0x66),
        recoveryNonce: Uint8List(24)..fillRange(0, 24, 0x77),
        recoveryWrappedDek: Uint8List(48)..fillRange(0, 48, 0x88),
      );

  test('Reject unknown formatVersion, trailing garbage, invalid p/KDF bounds',
      () {
    final hdrBytes = makeValidHeader().encode();
    expect(hdrBytes.length, VaultHeaderFile.fixedByteLength);
    VaultHeaderFile.decode(hdrBytes);

    // Trailing garbage byte -> reject.
    expect(() => VaultHeaderFile.decode(Uint8List.fromList(<int>[...hdrBytes, 0])),
        throwsA(isA<VaultFormatException>()));

    // formatVersion != 2 -> reject.
    final badVer = Uint8List.fromList(hdrBytes);
    badVer[7] = 3;
    expect(() => VaultHeaderFile.decode(badVer),
        throwsA(isA<VaultFormatException>()));

    // p != 1 -> reject (RFC v2.4 H1).
    final badP = Uint8List.fromList(hdrBytes);
    badP[89] = 2;
    expect(() => VaultHeaderFile.decode(badP),
        throwsA(isA<VaultFormatException>()));

    // mKiB < 64 MiB -> reject.
    final badM = Uint8List.fromList(hdrBytes);
    ByteData.sublistView(badM, 78, 82).setUint32(0, 16384, Endian.big);
    expect(() => VaultHeaderFile.decode(badM),
        throwsA(isA<VaultFormatException>()));

    // mKiB > 512 MiB -> reject.
    final dosM = Uint8List.fromList(hdrBytes);
    ByteData.sublistView(dosM, 78, 82).setUint32(0, 1048576, Endian.big);
    expect(() => VaultHeaderFile.decode(dosM),
        throwsA(isA<VaultFormatException>()));
  });

  test('HEAD.bin activeHeaderFile path-traversal & trailing bytes rejection', () {
    final macKey = sodium.randomBytes(32);
    final vaultId = sodium.randomBytes(16);
    final hash = sodium.randomBytes(32);

    expect(
      () => VaultHeadFile(
        vaultId: vaultId,
        dekEpoch: 1,
        activeHeaderFile: '../evil.bin',
        headManifestHashes: <Uint8List>[hash],
      ).encode(sodium, macKey),
      throwsA(isA<VaultFormatException>()),
    );

    final valid = VaultHeadFile(
      vaultId: vaultId,
      dekEpoch: 1,
      activeHeaderFile: 'header.1.${'a' * 32}.bin',
      headManifestHashes: <Uint8List>[hash],
    ).encode(sodium, macKey);
    VaultHeadFile.decodeAndVerify(sodium, macKey, valid);

    expect(
      () => VaultHeadFile.decodeAndVerify(
          sodium, macKey, Uint8List.fromList(<int>[...valid, 0x00])),
      throwsA(isA<VaultFormatException>()),
    );
  });

  test('YCHW minimum byte length is strictly 96B (reject 95B)', () {
    final macKey = sodium.randomBytes(32);
    final vaultId = sodium.randomBytes(16);
    final valid96 = VaultWatermarkFile(
      vaultId: vaultId,
      maxDekEpoch: 1,
      minHeaderRevision: BigInt.one,
      selfIncarnation: BigInt.one,
      selfLastCommittedCounter: BigInt.one,
      flags: 0,
      lastHeadHashes: const <Uint8List>[],
    ).encode(sodium, macKey);
    expect(valid96.length, 96);
    VaultWatermarkFile.decodeAndVerify(sodium, macKey, valid96);

    expect(
      () => VaultWatermarkFile.decodeAndVerify(
          sodium, macKey, Uint8List.sublistView(valid96, 0, 95)),
      throwsA(isA<VaultFormatException>()),
    );

    final badFlags = VaultWatermarkFile(
      vaultId: vaultId,
      maxDekEpoch: 1,
      minHeaderRevision: BigInt.one,
      selfIncarnation: BigInt.one,
      selfLastCommittedCounter: BigInt.one,
      flags: 0x02,
      lastHeadHashes: const <Uint8List>[],
    ).encode(sodium, macKey);
    expect(
      () => VaultWatermarkFile.decodeAndVerify(sodium, macKey, badFlags),
      throwsA(isA<VaultFormatException>()),
    );
  });

  test('YCV1 archive path traversal, duplicate path, and corruption rejection',
      () {
    expect(
      () => VaultColdArchive.encode(sodium, <String, Uint8List>{
        '../../etc/passwd': Uint8List.fromList(<int>[1, 2, 3]),
      }),
      throwsA(isA<VaultFormatException>()),
    );

    final validPath = 'headers/header.1.${'b' * 32}.bin';
    final archive = VaultColdArchive.encode(sodium, <String, Uint8List>{
      validPath: makeValidHeader().encode(),
    });
    final decoded = VaultColdArchive.decode(sodium, archive);
    expect(decoded.keys, contains(validPath));

    final tampered = Uint8List.fromList(archive)..[10] ^= 0xFF;
    expect(() => VaultColdArchive.decode(sodium, tampered),
        throwsA(isA<VaultFormatException>()));
  });

  test('Fuzz parsers (YCH2/YCE2/YCM2/YCV1) with 600 random & mutated inputs', () {
    final rng = Random(42);
    final validHdr = makeValidHeader().encode();
    final validYce = VaultEntryFile(
      dekEpoch: 1,
      objectId: Uint8List(16),
      indexNonce: Uint8List(24),
      indexCipherAndTag: Uint8List(32),
      secretNonce: Uint8List(24),
      secretCipherAndTag: Uint8List(32),
    ).encode();
    final validYcm = VaultManifestFile(
      vaultId: Uint8List(16),
      dekEpoch: 1,
      headerRevision: BigInt.one,
      manifestId: Uint8List(16),
      writerDeviceId: Uint8List(16),
      writerIncarnation: BigInt.one,
      writerCounter: BigInt.one,
      sigKind: VaultManifestFile.sigKindNormal,
      nonce: Uint8List(24),
      cipherAndTag: Uint8List(32),
      ed25519Sig: Uint8List(64),
    ).encode();

    for (var i = 0; i < 600; i++) {
      final len = rng.nextInt(320);
      final randomBytes = Uint8List.fromList(
          List<int>.generate(len, (_) => rng.nextInt(256)));
      for (final fn in <void Function()>[
        () => VaultHeaderFile.decode(randomBytes),
        () => VaultEntryFile.decode(randomBytes),
        () => VaultManifestFile.decode(randomBytes),
        () => VaultColdArchive.decode(sodium, randomBytes),
      ]) {
        try {
          fn();
        } on VaultFormatException {
          // Expected controlled rejection.
        }
      }

      // Mutate valid buffers.
      for (final base in <Uint8List>[validHdr, validYce, validYcm]) {
        final m = Uint8List.fromList(base);
        m[rng.nextInt(m.length)] ^= (1 + rng.nextInt(255));
        try {
          if (identical(base, validHdr)) VaultHeaderFile.decode(m);
          if (identical(base, validYce)) VaultEntryFile.decode(m);
          if (identical(base, validYcm)) VaultManifestFile.decode(m);
        } on VaultFormatException {
          // Expected.
        }
      }
    }
  });
}
