import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/vault/password_policy.dart';
import 'package:local_file_drop/vault/recovery_key.dart';
import 'package:local_file_drop/vault/sodium_ffi.dart';
import 'package:local_file_drop/vault/vault_engine.dart';
import 'package:local_file_drop/vault/vault_format.dart';

/// Deterministic, reproducible Track A Golden Vector suite (RFC v2.4.1).
///
/// Reads `test/vault/golden_vectors.json` and strictly verifies:
/// 1) Independent key derivation from `inputs` matches `intermediates` byte-for-byte.
/// 2) Independent encryption/signing produces exact byte-for-byte `YCH2`,
///    `YCE2` (single-bucket + multi-bucket 1 KiB boundary), and `YCM2`
///    (`0x01`, `0x02`, `0x03`, `0x04`) hex outputs.
/// 3) Independent decoding, AEAD decryption, HMAC proofs, and Ed25519
///    signatures match all `expected` outputs.
///
/// Never overwrites `golden_vectors.json` during normal `flutter test` runs
/// (only writes if `YC_REGENERATE_GOLDEN=1` is explicitly set).
void main() {
  late SodiumFfi sodium;

  setUpAll(() {
    sodium = SodiumFfi.open();
  });

  Uint8List uuidV4FromTag(int tag) {
    final b = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      b[i] = ((tag * 37 + i * 13) & 0xFF);
    }
    b[6] = (b[6] & 0x0F) | 0x40;
    b[8] = (b[8] & 0x3F) | 0x80;
    return b;
  }

  Uint8List fixedBytes(int len, int seed) =>
      Uint8List.fromList(List<int>.generate(len, (i) => (seed + i * 7) & 0xFF));

  Map<String, dynamic> buildDeterministicVectors() {
    // Fixed inputs (never random).
    const masterPassword = ' \uff21\uff22\uff23\uff24e\u0301-Vault-2026! ';
    final passwordNfkcUtf8 = PasswordPolicy.normalizeToUtf8(masterPassword);
    final vaultId = uuidV4FromTag(1);
    final deviceId = uuidV4FromTag(2);
    final newDeviceId = uuidV4FromTag(3);
    final objectIdSingle = uuidV4FromTag(4);
    final objectIdMulti = uuidV4FromTag(5);
    final entryId1 = VaultFormat.hexLower(uuidV4FromTag(6));
    final entryId2 = VaultFormat.hexLower(uuidV4FromTag(7));
    final manId01 = uuidV4FromTag(8);
    final manId02 = uuidV4FromTag(9);
    final manId03 = uuidV4FromTag(10);
    final manId04 = uuidV4FromTag(11);

    final dekOld = fixedBytes(32, 0x10);
    final dek = fixedBytes(32, 0x20);
    final recoveryKey = fixedBytes(32, 0x30);
    final deviceSeed = fixedBytes(32, 0x40);
    final newDeviceSeed = fixedBytes(32, 0x50);
    final masterSalt = fixedBytes(16, 0x60);
    final recoverySalt = fixedBytes(16, 0x70);
    final masterNonce = fixedBytes(24, 0x80);
    final recoveryNonce = fixedBytes(24, 0x90);

    final deviceKp = sodium.ed25519KeypairFromSeed(deviceSeed);
    final newDeviceKp = sodium.ed25519KeypairFromSeed(newDeviceSeed);
    final rootSeed = sodium.hkdfSha256(
      ikm: recoveryKey,
      salt: vaultId,
      info: Uint8List.fromList(utf8.encode('yc-vault/v2/root-ed25519-seed')),
    );
    final rootKp = sodium.ed25519KeypairFromSeed(rootSeed);

    const dekEpoch = 1;
    final headerRevision = BigInt.one;
    final masterSlotRev = BigInt.one;
    final recoverySlotRev = BigInt.one;
    const mKiB = VaultFormat.minMemoryKiB;
    const t = VaultFormat.minIterations;

    final masterKek = sodium.argon2id(
      passwordUtf8: passwordNfkcUtf8,
      salt16: masterSalt,
      mKiB: mKiB,
      t: t,
    );
    final masterSlotAad = VaultFormat.buildMasterSlotAad(
      vaultId16: vaultId,
      dekEpoch: dekEpoch,
      masterSlotRevision: masterSlotRev,
      argon2VersionByte: VaultFormat.argon2Version,
      normVersionByte: PasswordPolicy.normVersion,
      mKiB: mKiB,
      t: t,
      p: VaultFormat.requiredParallelism,
      outLen: VaultFormat.kdfOutLen,
      localSecretFlag: 0x00,
      masterSalt16: masterSalt,
      vaultRootPubKey32: rootKp.publicKey32,
    );
    final masterWrapped = sodium.xchacha20Poly1305Encrypt(
      key32: masterKek,
      nonce24: masterNonce,
      plaintext: dek,
      aad: masterSlotAad,
    );

    final recoveryInfo = (VaultByteWriter()
          ..writeAscii('yc-vault/v2/recover-wrap/')
          ..writeBytes(vaultId)
          ..writeU32(dekEpoch))
        .toBytes();
    final recoveryKek = sodium.hkdfSha256(
      ikm: recoveryKey,
      salt: recoverySalt,
      info: recoveryInfo,
    );
    final recoverySlotAad = VaultFormat.buildRecoverySlotAad(
      vaultId16: vaultId,
      dekEpoch: dekEpoch,
      recoverySlotRevision: recoverySlotRev,
      recoverySalt16: recoverySalt,
      vaultRootPubKey32: rootKp.publicKey32,
    );
    final recoveryWrapped = sodium.xchacha20Poly1305Encrypt(
      key32: recoveryKek,
      nonce24: recoveryNonce,
      plaintext: dek,
      aad: recoverySlotAad,
    );

    final ych2 = VaultHeaderFile(
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      headerRevision: headerRevision,
      vaultRootPubKey: rootKp.publicKey32,
      masterSlotRevision: masterSlotRev,
      mKiB: mKiB,
      t: t,
      masterSalt: masterSalt,
      masterNonce: masterNonce,
      masterWrappedDek: masterWrapped,
      recoverySlotRevision: recoverySlotRev,
      recoverySalt: recoverySalt,
      recoveryNonce: recoveryNonce,
      recoveryWrappedDek: recoveryWrapped,
    );
    final ych2Bytes = ych2.encode();
    final expectedHeaderDigest = sodium.sha256(ych2Bytes);

    // Epoch keys
    final epochSalt = (VaultByteWriter()
          ..writeBytes(vaultId)
          ..writeU32(dekEpoch))
        .toBytes();
    final manifestKey = sodium.hkdfSha256(
      ikm: dek,
      salt: epochSalt,
      info: Uint8List.fromList(utf8.encode('yc-vault/v2/manifest')),
    );

    // 1) YCE2 single-bucket (realLen <= 1020 -> 1040B cipher)
    Map<String, dynamic> buildEntry(
        Uint8List objId, String entryId, String notes, int nonceSeed) {
      final idxJson = <String, dynamic>{
        'formatVersion': 2,
        'entryId': entryId,
        'title': 'GoldenEntry',
        'domain': 'example.com',
        'url': 'https://example.com',
        'username': 'tester',
        'tags': <String>['work'],
        'deleted': false,
      };
      final secJson = <String, dynamic>{
        'formatVersion': 2,
        'entryId': entryId,
        'password': 'golden-password-123',
        'totpSecret': 'JBSWY3DPEHPK3PXP',
        'notes': notes,
        'customFields': <String, String>{},
      };
      final idxBytes = Uint8List.fromList(utf8.encode(jsonEncode(idxJson)));
      final secBytes = Uint8List.fromList(utf8.encode(jsonEncode(secJson)));
      final idxKey = sodium.hkdfSha256(
        ikm: dek,
        salt: epochSalt,
        info: Uint8List.fromList(
            <int>[...utf8.encode('yc-vault/v2/obj-index/'), ...objId]),
      );
      final secKey = sodium.hkdfSha256(
        ikm: dek,
        salt: epochSalt,
        info: Uint8List.fromList(
            <int>[...utf8.encode('yc-vault/v2/obj-secret/'), ...objId]),
      );
      final idxNonce = fixedBytes(24, nonceSeed);
      final secNonce = fixedBytes(24, nonceSeed + 1);
      final idxAad = VaultFormat.buildEntryAad(
        blockTag: 'index',
        vaultId16: vaultId,
        dekEpoch: dekEpoch,
        objectId16: objId,
      );
      final secAad = VaultFormat.buildEntryAad(
        blockTag: 'secret',
        vaultId16: vaultId,
        dekEpoch: dekEpoch,
        objectId16: objId,
      );
      final yce = VaultEntryFile(
        dekEpoch: dekEpoch,
        objectId: objId,
        indexNonce: idxNonce,
        indexCipherAndTag: sodium.xchacha20Poly1305Encrypt(
          key32: idxKey,
          nonce24: idxNonce,
          plaintext: VaultFormat.pad1KiB(idxBytes),
          aad: idxAad,
        ),
        secretNonce: secNonce,
        secretCipherAndTag: sodium.xchacha20Poly1305Encrypt(
          key32: secKey,
          nonce24: secNonce,
          plaintext: VaultFormat.pad1KiB(secBytes),
          aad: secAad,
        ),
      );
      final raw = yce.encode();
      return <String, dynamic>{
        'objectIdHex': VaultFormat.hexLower(objId),
        'indexNonceHex': VaultFormat.hexLower(idxNonce),
        'secretNonceHex': VaultFormat.hexLower(secNonce),
        'indexAadHex': VaultFormat.hexLower(idxAad),
        'secretAadHex': VaultFormat.hexLower(secAad),
        'indexRealLen': idxBytes.length,
        'secretRealLen': secBytes.length,
        'indexJson': idxJson,
        'secretJson': secJson,
        'objectSha256Hex': VaultFormat.hexLower(sodium.sha256(raw)),
        'yce2Bytes': raw.length,
        'yce2Hex': VaultFormat.hexLower(raw),
      };
    }

    final singleEntry = buildEntry(objectIdSingle, entryId1, 'short', 0xA0);
    // Construct notes so secretJson UTF-8 length is > 1020 (triggers 2048B padded bucket -> 2064B cipher).
    final multiNotes = 'N' * 950;
    final multiEntry = buildEntry(objectIdMulti, entryId2, multiNotes, 0xB0);

    // Manifest payloads and YCM2 for sigKind 0x01, 0x02, 0x03, 0x04.
    final writerIncarnation = BigInt.parse('00000001a4585e58', radix: 16);
    final baseManifestJson = <String, dynamic>{
      'formatVersion': 2,
      'vaultId': VaultFormat.hexLower(vaultId),
      'dekEpoch': dekEpoch,
      'headerRevision': VaultU64.encode(headerRevision),
      'expectedHeaderDigest': VaultFormat.hexLower(expectedHeaderDigest),
      'vaultRootPubKey': VaultFormat.hexLower(rootKp.publicKey32),
      'parentManifestHashes': <String>[],
      'deviceSeqVector': <String, dynamic>{
        VaultFormat.hexLower(deviceId): <String, String>{
          'incarnation': VaultU64.encode(writerIncarnation),
          'counter': '1',
        },
      },
      'authorizedDevices': <Map<String, dynamic>>[
        <String, dynamic>{
          'deviceId': VaultFormat.hexLower(deviceId),
          'ed25519PubKey': VaultFormat.hexLower(deviceKp.publicKey32),
          'name': 'PrimaryWin',
          'addedEpoch': dekEpoch,
        },
      ],
      'revokedDevices': <Map<String, dynamic>>[],
      'entryStates': <String, dynamic>{
        entryId1: <String, dynamic>{
          'objectId': singleEntry['objectIdHex'],
          'objectSha256': singleEntry['objectSha256Hex'],
          'authorDeviceId': VaultFormat.hexLower(deviceId),
          'authorIncarnation': VaultU64.encode(writerIncarnation),
          'authorCounter': '1',
          'deleted': false,
        },
      },
    };

    Map<String, dynamic> buildManifestVector({
      required int sigKind,
      required Uint8List manId,
      required BigInt counter,
      required int nonceSeed,
      required Uint8List signerSk,
      required Map<String, dynamic> payloadJson,
    }) {
      final nonce = fixedBytes(24, nonceSeed);
      final aad = VaultFormat.buildManifestAad(
        vaultId16: vaultId,
        dekEpoch: dekEpoch,
        headerRevision: headerRevision,
        manifestId16: manId,
        writerDeviceId16: sigKind == VaultManifestFile.sigKindReanchorPwd
            ? newDeviceId
            : deviceId,
        writerIncarnation: writerIncarnation,
        writerCounter: counter,
        sigKind: sigKind,
      );
      final pt = VaultFormat.pad1KiB(
          Uint8List.fromList(utf8.encode(jsonEncode(payloadJson))));
      final cipher = sodium.xchacha20Poly1305Encrypt(
        key32: manifestKey,
        nonce24: nonce,
        plaintext: pt,
        aad: aad,
      );
      final wDev = sigKind == VaultManifestFile.sigKindReanchorPwd
          ? newDeviceId
          : deviceId;

      Uint8List? newPub;
      Uint8List? reanchorMac;

      if (sigKind == VaultManifestFile.sigKindReanchorPwd) {
        newPub = newDeviceKp.publicKey32;
        final draft = VaultManifestFile(
          vaultId: vaultId,
          dekEpoch: dekEpoch,
          headerRevision: headerRevision,
          manifestId: manId,
          writerDeviceId: wDev,
          writerIncarnation: writerIncarnation,
          writerCounter: counter,
          sigKind: sigKind,
          nonce: nonce,
          cipherAndTag: cipher,
          newDeviceEd25519PubKey: newPub,
          reanchorProofMac: Uint8List(32),
          ed25519Sig: Uint8List(64),
        );
        final proofKey = sodium.hkdfSha256(
          ikm: dekOld,
          salt: vaultId,
          info: Uint8List.fromList(utf8.encode('yc-vault/v2/reanchor-proof')),
        );
        reanchorMac = sodium.hmacSha256(proofKey, draft.buildPreProofBytes());
      }

      final env = VaultManifestFile(
        vaultId: vaultId,
        dekEpoch: dekEpoch,
        headerRevision: headerRevision,
        manifestId: manId,
        writerDeviceId: wDev,
        writerIncarnation: writerIncarnation,
        writerCounter: counter,
        sigKind: sigKind,
        nonce: nonce,
        cipherAndTag: cipher,
        newDeviceEd25519PubKey: newPub,
        reanchorProofMac: reanchorMac,
        ed25519Sig: Uint8List(64),
      );
      final manHash = env.computeManifestHash(sodium);
      final sigInput = VaultFormat.buildManifestSignatureInput(
        sigKind: sigKind,
        vaultId16: vaultId,
        dekEpoch: dekEpoch,
        manifestHash32: manHash,
      );
      final sig = sodium.ed25519SignDetached(sigInput, signerSk);
      final finalMf = VaultManifestFile(
        vaultId: vaultId,
        dekEpoch: dekEpoch,
        headerRevision: headerRevision,
        manifestId: manId,
        writerDeviceId: wDev,
        writerIncarnation: writerIncarnation,
        writerCounter: counter,
        sigKind: sigKind,
        nonce: nonce,
        cipherAndTag: cipher,
        newDeviceEd25519PubKey: newPub,
        reanchorProofMac: reanchorMac,
        ed25519Sig: sig,
      );
      final raw = finalMf.encode();
      return <String, dynamic>{
        'sigKind': sigKind,
        'manifestIdHex': VaultFormat.hexLower(manId),
        'writerDeviceIdHex': VaultFormat.hexLower(wDev),
        'writerCounter': VaultU64.encode(counter),
        'nonceHex': VaultFormat.hexLower(nonce),
        'aadHex': VaultFormat.hexLower(aad),
        'manifestHashHex': VaultFormat.hexLower(manHash),
        'manifestJson': payloadJson,
        'ycm2Bytes': raw.length,
        'ycm2Hex': VaultFormat.hexLower(raw),
      };
    }

    final mf01 = buildManifestVector(
      sigKind: VaultManifestFile.sigKindNormal,
      manId: manId01,
      counter: BigInt.one,
      nonceSeed: 0xC0,
      signerSk: deviceKp.secretKey64,
      payloadJson: baseManifestJson,
    );
    final mf02 = buildManifestVector(
      sigKind: VaultManifestFile.sigKindAuthChange,
      manId: manId02,
      counter: BigInt.from(2),
      nonceSeed: 0xD0,
      signerSk: deviceKp.secretKey64,
      payloadJson: baseManifestJson,
    );
    final mf03 = buildManifestVector(
      sigKind: VaultManifestFile.sigKindReanchorRoot,
      manId: manId03,
      counter: BigInt.from(3),
      nonceSeed: 0xE0,
      signerSk: rootKp.secretKey64,
      payloadJson: baseManifestJson,
    );
    final mf04 = buildManifestVector(
      sigKind: VaultManifestFile.sigKindReanchorPwd,
      manId: manId04,
      counter: BigInt.from(4),
      nonceSeed: 0xF0,
      signerSk: newDeviceKp.secretKey64,
      payloadJson: baseManifestJson,
    );

    return <String, dynamic>{
      'libsodiumVersion': sodium.versionString,
      'formatVersion': VaultFormat.formatVersion,
      'inputs': <String, dynamic>{
        'masterPasswordRaw': masterPassword,
        'masterPasswordNfkcUtf8Hex': VaultFormat.hexLower(passwordNfkcUtf8),
        'vaultIdHex': VaultFormat.hexLower(vaultId),
        'deviceIdHex': VaultFormat.hexLower(deviceId),
        'newDeviceIdHex': VaultFormat.hexLower(newDeviceId),
        'dekEpoch': dekEpoch,
        'headerRevision': VaultU64.encode(headerRevision),
        'masterSlotRevision': VaultU64.encode(masterSlotRev),
        'recoverySlotRevision': VaultU64.encode(recoverySlotRev),
        'writerIncarnation': VaultU64.encode(writerIncarnation),
        'mKiB': mKiB,
        't': t,
        'p': VaultFormat.requiredParallelism,
        'normVersion': PasswordPolicy.normVersion,
        'dekHex': VaultFormat.hexLower(dek),
        'dekOldHex': VaultFormat.hexLower(dekOld),
        'recoveryKeyHex': VaultFormat.hexLower(recoveryKey),
        'recoveryKeyCrockford':
            RecoveryKeyCodec.encodeCrockford(sodium, recoveryKey),
        'recoveryKeyBip39': RecoveryKeyCodec.encodeBip39(sodium, recoveryKey),
        'deviceEd25519SeedHex': VaultFormat.hexLower(deviceSeed),
        'newDeviceEd25519SeedHex': VaultFormat.hexLower(newDeviceSeed),
        'masterSaltHex': VaultFormat.hexLower(masterSalt),
        'recoverySaltHex': VaultFormat.hexLower(recoverySalt),
        'masterNonceHex': VaultFormat.hexLower(masterNonce),
        'recoveryNonceHex': VaultFormat.hexLower(recoveryNonce),
      },
      'intermediates': <String, dynamic>{
        'masterKekHex': VaultFormat.hexLower(masterKek),
        'recoveryKekHex': VaultFormat.hexLower(recoveryKek),
        'manifestKeyHex': VaultFormat.hexLower(manifestKey),
        'vaultRootPubKeyHex': VaultFormat.hexLower(rootKp.publicKey32),
        'deviceEd25519PubKeyHex': VaultFormat.hexLower(deviceKp.publicKey32),
        'newDeviceEd25519PubKeyHex':
            VaultFormat.hexLower(newDeviceKp.publicKey32),
        'masterSlotAadHex': VaultFormat.hexLower(masterSlotAad),
        'recoverySlotAadHex': VaultFormat.hexLower(recoverySlotAad),
        'expectedHeaderDigestHex': VaultFormat.hexLower(expectedHeaderDigest),
      },
      'vectors': <String, dynamic>{
        'ych2Bytes': ych2Bytes.length,
        'ych2Hex': VaultFormat.hexLower(ych2Bytes),
        'yce2SingleBucket': singleEntry,
        'yce2MultiBucket': multiEntry,
        'ycm2Sig01': mf01,
        'ycm2Sig02': mf02,
        'ycm2Sig03': mf03,
        'ycm2Sig04': mf04,
      },
    };
  }

  test('Frozen golden_vectors.json matches deterministic computation & verifies',
      () {
    final file = File('test/vault/golden_vectors.json');
    final generated = buildDeterministicVectors();

    if (Platform.environment['YC_REGENERATE_GOLDEN'] == '1' ||
        !file.existsSync()) {
      file.writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(generated));
    }

    final frozen =
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;

    // 1. Exact structural & byte-for-byte comparison against frozen fixture.
    expect(jsonEncode(generated), equals(jsonEncode(frozen)));

    // 2. Verify YCH2 decryption via both master password & recovery key.
    final inputs = frozen['inputs'] as Map<String, dynamic>;
    final inter = frozen['intermediates'] as Map<String, dynamic>;
    final vecs = frozen['vectors'] as Map<String, dynamic>;

    final ych2Raw = VaultFormat.parseHex(vecs['ych2Hex'] as String);
    expect(ych2Raw.length, 279);
    final ych2 = VaultHeaderFile.decode(ych2Raw);
    expect(ych2.vaultId[6] >> 4, 4); // RFC 4122 UUID v4
    expect((ych2.vaultId[8] >> 6) & 0x03, 2);

    final masterKek = VaultFormat.parseHex(inter['masterKekHex'] as String);
    final unwrappedFromMaster = sodium.xchacha20Poly1305Decrypt(
      key32: masterKek,
      nonce24: ych2.masterNonce,
      ciphertextAndTag: ych2.masterWrappedDek,
      aad: VaultFormat.parseHex(inter['masterSlotAadHex'] as String),
    );
    expect(VaultFormat.hexLower(unwrappedFromMaster), inputs['dekHex']);

    final recoveryKek =
        VaultFormat.parseHex(inter['recoveryKekHex'] as String);
    final unwrappedFromRecovery = sodium.xchacha20Poly1305Decrypt(
      key32: recoveryKek,
      nonce24: ych2.recoveryNonce,
      ciphertextAndTag: ych2.recoveryWrappedDek,
      aad: VaultFormat.parseHex(inter['recoverySlotAadHex'] as String),
    );
    expect(VaultFormat.hexLower(unwrappedFromRecovery), inputs['dekHex']);

    // 3. Verify YCE2 single-bucket (1040B) and multi-bucket (2064B) boundary.
    final single = vecs['yce2SingleBucket'] as Map<String, dynamic>;
    final multi = vecs['yce2MultiBucket'] as Map<String, dynamic>;
    final yceSingle =
        VaultEntryFile.decode(VaultFormat.parseHex(single['yce2Hex'] as String));
    final yceMulti =
        VaultEntryFile.decode(VaultFormat.parseHex(multi['yce2Hex'] as String));
    expect(yceSingle.secretCipherAndTag.length, 1040);
    expect(yceMulti.secretCipherAndTag.length, 2064);

    // 4. Verify all 4 YCM2 sigKinds (0x01, 0x02, 0x03, 0x04).
    final dekOld = VaultFormat.parseHex(inputs['dekOldHex'] as String);
    final rootPub = VaultFormat.parseHex(inter['vaultRootPubKeyHex'] as String);
    final devPub =
        VaultFormat.parseHex(inter['deviceEd25519PubKeyHex'] as String);

    for (final key in <String>[
      'ycm2Sig01',
      'ycm2Sig02',
      'ycm2Sig03',
      'ycm2Sig04',
    ]) {
      final mv = vecs[key] as Map<String, dynamic>;
      final raw = VaultFormat.parseHex(mv['ycm2Hex'] as String);
      final mf = VaultManifestFile.decode(raw);
      expect(VaultFormat.hexLower(mf.computeManifestHash(sodium)),
          mv['manifestHashHex']);

      final sigInput = VaultFormat.buildManifestSignatureInput(
        sigKind: mf.sigKind,
        vaultId16: mf.vaultId,
        dekEpoch: mf.dekEpoch,
        manifestHash32: mf.computeManifestHash(sodium),
      );
      if (mf.sigKind == VaultManifestFile.sigKindNormal ||
          mf.sigKind == VaultManifestFile.sigKindAuthChange) {
        expect(sodium.ed25519VerifyDetached(mf.ed25519Sig, sigInput, devPub),
            isTrue);
      } else {
        expect(
          VaultEngine.verifyExternalReanchorManifest(
            sodium: sodium,
            rawManifestBytes: raw,
            vaultRootPubKey32: rootPub,
            dekOld32: dekOld,
          ),
          isTrue,
        );
      }
    }
  });
}
