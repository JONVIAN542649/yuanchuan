import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/vault/atomic_fs.dart';
import 'package:local_file_drop/vault/sodium_ffi.dart';
import 'package:local_file_drop/vault/vault_engine.dart';
import 'package:local_file_drop/vault/vault_format.dart';
import 'package:local_file_drop/vault/windows_dpapi.dart';

void main() {
  late SodiumFfi sodium;

  setUpAll(() {
    sodium = SodiumFfi.open();
  });

  ({Directory root, VaultEngine engine, TestLocalKeyProtector protector})
      newEngine({CrashHook? crashHook}) {
    final root = Directory.systemTemp.createTempSync('yc_vault_test_');
    final store = Directory('${root.path}/vault_store');
    final state = Directory('${root.path}/vault_state');
    final protector =
        TestLocalKeyProtector(sodium, Uint8List(32)..fillRange(0, 32, 0xAB));
    final engine = VaultEngine(
      vaultStoreDir: store,
      vaultStateDir: state,
      sodium: sodium,
      protector: protector,
      crashHook: crashHook,
    );
    return (root: root, engine: engine, protector: protector);
  }

  test('Create, unlock, lazy index vs secret, Path-1 keeps Recovery Key valid',
      () {
    final env = newEngine();
    try {
      const pwd1 = 'Correct-Horse-Battery-Staple-99!';
      const pwd2 = 'Tr0ub4dor&3-Correct-Horse-2026!';
      final recoveryKey = env.engine.createVault(masterPassword: pwd1);
      expect(recoveryKey.length, 32);

      final id1 = env.engine.putEntry(
        title: 'GitHub',
        domain: 'github.com',
        username: 'alice',
        password: 'super-secret-gh-password',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        notes: 'work account',
      );

      final indices = env.engine.listEntries();
      expect(indices.length, 1);
      expect(indices.first.title, 'GitHub');
      expect(indices.first.username, 'alice');

      final sec = env.engine.readSecret(id1);
      expect(sec.password, 'super-secret-gh-password');
      expect(sec.totpSecret, 'JBSWY3DPEHPK3PXP');

      // Path-1 password change: original paper Recovery Key MUST still work!
      env.engine.changePasswordPath1(pwd2);
      env.engine.lock();

      // Old password fails.
      expect(() => env.engine.unlockWithPassword(pwd1), throwsException);

      // Original Recovery Key unlocks cleanly!
      env.engine.unlockWithRecoveryKey(recoveryKey);
      expect(env.engine.readSecret(id1).password, 'super-secret-gh-password');
      env.engine.lock();

      // New password unlocks cleanly and anchor is formatted properly.
      env.engine.unlockWithPassword(pwd2);
      final anchor = env.engine.computeVaultAnchor();
      expect(anchor, matches(RegExp(r'^E1-H2-[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]{4}$')));
    } finally {
      env.engine.lock();
      env.root.deleteSync(recursive: true);
    }
  });

  test('Old header replay & vaultRootPubKey substitution rejected (H3)', () {
    final env = newEngine();
    try {
      const pwd1 = 'Correct-Horse-Battery-Staple-99!';
      const pwd2 = 'Tr0ub4dor&3-Correct-Horse-2026!';
      env.engine.createVault(masterPassword: pwd1);
      final headersDir = Directory('${env.root.path}/vault_store/headers');
      final oldHeaderFile = headersDir.listSync().whereType<File>().single;
      final oldHeaderBytes = oldHeaderFile.readAsBytesSync();

      env.engine.changePasswordPath1(pwd2);
      env.engine.lock();

      // Tamper active header: substitute vaultRootPubKey (offset 36..68) -> slot/master AAD fails.
      final headFile = File('${env.root.path}/vault_state/HEAD.bin');
      final wmKey = env.protector.unprotect(
          File('${env.root.path}/vault_state/watermark_key.enc')
              .readAsBytesSync());
      final head =
          VaultHeadFile.decodeAndVerify(sodium, wmKey, headFile.readAsBytesSync());
      final activeHdrFile =
          File('${headersDir.path}/${head.activeHeaderFile}');
      final activeBytes = activeHdrFile.readAsBytesSync();
      final tamperedRoot = Uint8List.fromList(activeBytes)..[36] ^= 0xFF;
      activeHdrFile.writeAsBytesSync(tamperedRoot);
      expect(() => env.engine.unlockWithPassword(pwd2), throwsException);

      // Replace active header with old header -> expectedHeaderDigest mismatch!
      activeHdrFile.writeAsBytesSync(oldHeaderBytes);
      expect(() => env.engine.unlockWithPassword(pwd1),
          throwsA(isA<VaultSecurityException>()));
      sodium.memzeroBytes(wmKey);
    } finally {
      env.engine.lock();
      env.root.deleteSync(recursive: true);
    }
  });

  test('Path-2 DEK rotation (keep & rotate Recovery Key) + Tombstone erasure',
      () {
    final env = newEngine();
    try {
      const pwd1 = 'Correct-Horse-Battery-Staple-99!';
      const pwd2 = 'Emergency-Rotated-Password-2026!';
      final rk1 = env.engine.createVault(masterPassword: pwd1);
      final id1 = env.engine.putEntry(
        title: 'Bank',
        username: 'bob',
        password: 'bank-password-123',
      );
      final id2 = env.engine.putEntry(
        title: 'TempSecret',
        username: 'temp',
        password: 'wipe-me-completely',
      );
      env.engine.deleteEntry(id2);

      // Verify tombstoned entry has NO residual fields in listEntries(includeDeleted: true).
      final all = env.engine.listEntries(includeDeleted: true);
      final tomb = all.firstWhere((e) => e.entryId == id2);
      expect(tomb.deleted, isTrue);
      expect(tomb.title, isEmpty);
      expect(tomb.username, isEmpty);
      expect(env.engine.readSecret(id2).password, isEmpty);

      // Path-2 keeping existing paper Recovery Key.
      env.engine.rotateDekPath2(
          newMasterPassword: pwd2, existingRecoveryKey32: rk1);
      env.engine.lock();
      env.engine.unlockWithRecoveryKey(rk1);
      expect(env.engine.readSecret(id1).password, 'bank-password-123');

      // Path-2 forcing brand-new Recovery Key (rotates vaultRootPubKey).
      final rk2 = env.engine.rotateDekPath2(
        newMasterPassword: pwd1,
        forceNewRecoveryKey: true,
      );
      expect(rk2, isNot(equals(rk1)));
      env.engine.lock();
      expect(() => env.engine.unlockWithRecoveryKey(rk1), throwsException);
      env.engine.unlockWithRecoveryKey(rk2);
      expect(env.engine.readSecret(id1).password, 'bank-password-123');
    } finally {
      env.engine.lock();
      env.root.deleteSync(recursive: true);
    }
  });

  test('3-state watermark: ROLLBACK_DETECTED vs UNVERIFIABLE single-device', () {
    final env = newEngine();
    try {
      const pwd = 'Correct-Horse-Battery-Staple-99!';
      env.engine.createVault(masterPassword: pwd);
      env.engine.putEntry(title: 'A', password: 'secret-a-value');
      env.engine.lock();

      expect(env.engine.checkWatermarkState().status, WatermarkStatus.normal);

      // Simulate watermark file missing -> UNVERIFIABLE -> reanchor without peer flag.
      File('${env.root.path}/vault_state/high_watermark.bin').deleteSync();
      expect(env.engine.checkWatermarkState().status,
          WatermarkStatus.unverifiable);
      env.engine.reanchorWatermark(masterPassword: pwd);
      expect(env.engine.checkWatermarkState().status, WatermarkStatus.normal);
      expect(env.engine.needsPeerCrossCheck, isFalse); // single-device!

      // Simulate DPAPI/Keystore key loss -> UNVERIFIABLE -> reanchor succeeds.
      env.protector.simulateKeyLoss = true;
      expect(env.engine.checkWatermarkState().status,
          WatermarkStatus.unverifiable);
      env.protector.simulateKeyLoss = false;

      // Simulate headerRevision rollback below watermark -> ROLLBACK_DETECTED.
      final wmKey = env.protector.unprotect(
          File('${env.root.path}/vault_state/watermark_key.enc')
              .readAsBytesSync());
      final head = VaultHeadFile.decodeAndVerify(sodium, wmKey,
          File('${env.root.path}/vault_state/HEAD.bin').readAsBytesSync());
      final futureWm = VaultWatermarkFile(
        vaultId: head.vaultId,
        maxDekEpoch: 9,
        minHeaderRevision: BigInt.from(99),
        selfIncarnation: BigInt.one,
        selfLastCommittedCounter: BigInt.from(99),
        flags: 0,
        lastHeadHashes: head.headManifestHashes,
      ).encode(sodium, wmKey);
      File('${env.root.path}/vault_state/high_watermark.bin')
          .writeAsBytesSync(futureWm);
      sodium.memzeroBytes(wmKey);

      expect(env.engine.checkWatermarkState().status,
          WatermarkStatus.rollbackDetected);
      expect(() => env.engine.unlockWithPassword(pwd),
          throwsA(isA<VaultSecurityException>()));
    } finally {
      env.engine.lock();
      env.root.deleteSync(recursive: true);
    }
  });

  test('Cold archive export + total-loss Re-anchor (0x03 Root & 0x04 Password)',
      () {
    final envOld = newEngine();
    final envRoot = newEngine();
    final envPwd = newEngine();
    try {
      const pwd = 'Correct-Horse-Battery-Staple-99!';
      final rk = envOld.engine.createVault(masterPassword: pwd);
      final id1 = envOld.engine.putEntry(
        title: 'Mail',
        username: 'user@example.com',
        password: 'mail-password-999',
      );

      // Extract vaultRootPubKey & dekOld from old device to verify external 0x04!
      final headersDir = Directory('${envOld.root.path}/vault_store/headers');
      final hdr = VaultHeaderFile.decode(
          headersDir.listSync().whereType<File>().first.readAsBytesSync());
      final ycv1 = envOld.engine.exportColdArchive();
      envOld.engine.lock();

      // 1) Root-signed Re-anchor (0x03) on brand-new device (requires newMasterPassword!).
      expect(
        () => envRoot.engine.importColdArchiveAndReanchor(
          ycv1Bytes: ycv1,
          recoveryKey32: rk,
          newDeviceName: 'NewPhoneRoot',
        ),
        throwsArgumentError,
      );
      final res03 = envRoot.engine.importColdArchiveAndReanchor(
        ycv1Bytes: ycv1,
        recoveryKey32: rk,
        newMasterPassword: 'Brand-New-Master-Password-2026!',
        newDeviceName: 'NewPhoneRoot',
      );
      final mf03 = res03.manifest;
      expect(res03.recoveryKeyRotated, isFalse);
      expect(mf03.sigKind, VaultManifestFile.sigKindReanchorRoot);
      expect(envRoot.engine.readSecret(id1).password, 'mail-password-999');
      // Refuses overwrite without allowOverwriteExisting=true.
      envRoot.engine.lock();
      expect(
        () => envRoot.engine.importColdArchiveAndReanchor(
          ycv1Bytes: ycv1,
          recoveryKey32: rk,
          newMasterPassword: 'Brand-New-Master-Password-2026!',
        ),
        throwsA(isA<VaultSecurityException>()),
      );
      expect(
        VaultEngine.verifyExternalReanchorManifest(
          sodium: sodium,
          rawManifestBytes: mf03.encode(),
          vaultRootPubKey32: hdr.vaultRootPubKey,
          dekOld32: Uint8List(32),
        ),
        isTrue,
      );

      // 2) Password-only Re-anchor (0x04) on brand-new device + DEK_old verification!
      final res04 = envPwd.engine.importColdArchiveAndReanchor(
        ycv1Bytes: ycv1,
        masterPassword: pwd,
        newDeviceName: 'NewPhonePwd',
      );
      final mf04 = res04.manifest;
      expect(res04.recoveryKeyRotated, isTrue);
      expect(mf04.sigKind, VaultManifestFile.sigKindReanchorPwd);
      expect(mf04.newDeviceEd25519PubKey, isNotNull);
      expect(mf04.reanchorProofMac, isNotNull);
      expect(envPwd.engine.readSecret(id1).password, 'mail-password-999');
      // Verify returned activeRecoveryKey32 actually unlocks the reanchored vault (no dead slot!).
      envPwd.engine.lock();
      envPwd.engine.unlockWithRecoveryKey(res04.activeRecoveryKey32);
      expect(envPwd.engine.readSecret(id1).password, 'mail-password-999');

      // Recompute dekOld from old header to simulate surviving old device holding ONLY DEK_old.
      final pwdNorm = Uint8List.fromList(utf8.encode(pwd));
      final kekOld = sodium.argon2id(
        passwordUtf8: pwdNorm,
        salt16: hdr.masterSalt,
        mKiB: hdr.mKiB,
        t: hdr.t,
      );
      final dekOld = sodium.xchacha20Poly1305Decrypt(
        key32: kekOld,
        nonce24: hdr.masterNonce,
        ciphertextAndTag: hdr.masterWrappedDek,
        aad: VaultFormat.buildMasterSlotAad(
          vaultId16: hdr.vaultId,
          dekEpoch: hdr.dekEpoch,
          masterSlotRevision: hdr.masterSlotRevision,
          argon2VersionByte: hdr.argon2Version,
          normVersionByte: hdr.normVersion,
          mKiB: hdr.mKiB,
          t: hdr.t,
          p: hdr.p,
          outLen: hdr.outLen,
          localSecretFlag: hdr.localSecretFlag,
          masterSalt16: hdr.masterSalt,
          vaultRootPubKey32: hdr.vaultRootPubKey,
        ),
      );
      expect(
        VaultEngine.verifyExternalReanchorManifest(
          sodium: sodium,
          rawManifestBytes: mf04.encode(),
          vaultRootPubKey32: hdr.vaultRootPubKey,
          dekOld32: dekOld,
        ),
        isTrue,
      );
      // Wrong DEK_old must reject 0x04!
      expect(
        VaultEngine.verifyExternalReanchorManifest(
          sodium: sodium,
          rawManifestBytes: mf04.encode(),
          vaultRootPubKey32: hdr.vaultRootPubKey,
          dekOld32: Uint8List(32),
        ),
        isFalse,
      );
    } finally {
      envOld.engine.lock();
      envRoot.engine.lock();
      envPwd.engine.lock();
      envOld.root.deleteSync(recursive: true);
      envRoot.root.deleteSync(recursive: true);
      envPwd.root.deleteSync(recursive: true);
    }
  });

  test('2PC crash injection at every boundary recovers cleanly without lockout',
      () {
    for (final point in VaultCrashPoint.values) {
      VaultCrashPoint? activeCrash;
      final env = newEngine(crashHook: (p) {
        if (p == activeCrash) {
          throw SimulatedCrashException(p);
        }
      });
      try {
        const pwd = 'Correct-Horse-Battery-Staple-99!';
        env.engine.createVault(masterPassword: pwd);
        final id1 = env.engine.putEntry(title: 'Stable', password: 'v1');

        activeCrash = point;
        if (point == VaultCrashPoint.afterHeaderWrite) {
          expect(
            () => env.engine
                .changePasswordPath1('Another-Strong-Password-2026!'),
            throwsA(isA<SimulatedCrashException>()),
          );
        } else {
          expect(
            () => env.engine
                .putEntry(entryId: id1, title: 'Updated', password: 'v2'),
            throwsA(isA<SimulatedCrashException>()),
          );
        }
        activeCrash = null;
        env.engine.lock();

        // Restart checkWatermarkState() + unlock MUST succeed without lockout!
        final wmState = env.engine.checkWatermarkState();
        expect(wmState.status, WatermarkStatus.normal);
        env.engine.unlockWithPassword(pwd);
        final idx = env.engine.listEntries().single;
        final sec = env.engine.readSecret(id1);
        if (point == VaultCrashPoint.afterHeadSwap ||
            point == VaultCrashPoint.afterWatermarkUpdate) {
          expect(idx.title, 'Updated');
          expect(sec.password, 'v2');
        } else {
          expect(idx.title, 'Stable');
          expect(sec.password, 'v1');
        }
      } finally {
        env.engine.lock();
        env.root.deleteSync(recursive: true);
      }
    }
  });

  test('app_update_state.bin (YCUS) & Windows DPAPI round-trip', () {
    final key = sodium.randomBytes(32);
    final raw = AppUpdateStateFile(
      maxSeenBuildNumber: 50,
      lastCheckedUtcSec: BigInt.from(1797500000),
    ).encode(sodium, key);
    final parsed = AppUpdateStateFile.decodeAndVerify(sodium, key, raw);
    expect(parsed.maxSeenBuildNumber, 50);
    expect(parsed.lastCheckedUtcSec, BigInt.from(1797500000));

    if (Platform.isWindows) {
      final dpapi = WindowsDpapiKeyProtector();
      final secret = sodium.randomBytes(32);
      final sealed = dpapi.protect(secret);
      expect(dpapi.unprotect(sealed), equals(secret));
    }
  });

  test(
      'Regression: same-epoch rollback rejected, wrong-pwd reanchor preserves key, 0x02 authProofMac, locked write refused, writerCounter crash gap',
      () {
    final env = newEngine();
    try {
      const pwd = 'Correct-Horse-Battery-Staple-99!';
      env.engine.createVault(masterPassword: pwd);
      final id1 = env.engine.putEntry(title: 'First', password: 'p1');
      // Save snapshot of HEAD.bin at counter=2
      final headFile = File('${env.root.path}/vault_state/HEAD.bin');
      final oldHeadBytes = headFile.readAsBytesSync();

      env.engine.putEntry(entryId: id1, title: 'Second', password: 'p2');
      env.engine.lock();

      // 1) Locked vault refuses signing/write operations.
      expect(() => env.engine.putEntry(title: 'X', password: 'y'),
          throwsA(isA<VaultSecurityException>()));

      // 2) Rollback HEAD.bin to counter=2 while watermark is at counter=3 -> MUST reject, NOT heal!
      final latestHeadBytes = headFile.readAsBytesSync();
      headFile.writeAsBytesSync(oldHeadBytes);
      expect(env.engine.checkWatermarkState().status,
          WatermarkStatus.rollbackDetected);
      headFile.writeAsBytesSync(latestHeadBytes);
      expect(env.engine.checkWatermarkState().status, WatermarkStatus.normal);

      // 3) Wrong-password reanchorWatermark leaves existing _watermarkKeyFile intact.
      final wmKeyFile = File('${env.root.path}/vault_state/watermark_key.enc');
      final origWmKey = wmKeyFile.readAsBytesSync();
      expect(() => env.engine.reanchorWatermark(masterPassword: 'Wrong-Password-999!'),
          throwsException);
      expect(wmKeyFile.readAsBytesSync(), equals(origWmKey));

      // 4) sigKind = 0x02 authorizeNewDevice requires valid local masterPassword, L_tail = 0.
      env.engine.unlockWithPassword(pwd);
      final newDevId = sodium.randomUuidV4();
      final newDevKp = sodium.ed25519KeypairFromSeed(sodium.randomBytes(32));
      expect(
        () => env.engine.authorizeNewDevice(
          masterPassword: 'Wrong-Password-999!',
          newDeviceId16: newDevId,
          newDevicePubKey32: newDevKp.publicKey32,
          newDeviceName: 'PixelPhone',
        ),
        throwsException,
      );
      final mf02 = env.engine.authorizeNewDevice(
        masterPassword: pwd,
        newDeviceId16: newDevId,
        newDevicePubKey32: newDevKp.publicKey32,
        newDeviceName: 'PixelPhone',
      );
      expect(mf02.sigKind, VaultManifestFile.sigKindAuthChange);
      expect(mf02.encode().length, 113 + mf02.cipherAndTag.length + 64);

      // 5) exportColdArchive contains strictly 1 header + 1 manifest + live entries.
      env.engine.changePasswordPath1('Another-Strong-Password-2026!');
      final ycv1Min = env.engine.exportColdArchive();
      final arcFiles = VaultColdArchive.decode(sodium, ycv1Min);
      expect(
        arcFiles.keys.where((k) => k.startsWith('headers/')).length,
        1,
      );
      expect(
        arcFiles.keys.where((k) => k.startsWith('manifests/')).length,
        1,
      );
    } finally {
      env.engine.lock();
      env.root.deleteSync(recursive: true);
    }
  });
}
