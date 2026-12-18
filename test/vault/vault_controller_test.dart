import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/vault/recovery_key.dart';
import 'package:local_file_drop/vault/sodium_ffi.dart';
import 'package:local_file_drop/vault/vault_controller.dart';
import 'package:local_file_drop/vault/vault_engine.dart';
import 'package:local_file_drop/vault/vault_platform.dart';
import 'package:local_file_drop/vault/windows_dpapi.dart';

void main() {
  late SodiumFfi sodium;
  late Directory tempDir;
  late TestLocalKeyProtector protector;
  late TestVaultPlatform platform;

  setUpAll(() {
    sodium = SodiumFfi.open();
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('yc_vault_ctrl_test_');
    protector = TestLocalKeyProtector(sodium, sodium.randomBytes(32));
    platform = TestVaultPlatform();
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('VaultController lifecycle, lazy CRUD, Path-1/Path-2, clipboard TTL, cold import',
      () async {
    final copiedLog = <String>[];
    final ctrl = VaultController(
      sodium: sodium,
      rootDir: tempDir,
      protector: protector,
      platform: platform,
      onBeforeCopySecret: copiedLog.add,
      clipboardTtl: const Duration(seconds: 2),
    );
    addTearDown(ctrl.dispose);

    await ctrl.initialize();
    expect(ctrl.initialized, isTrue);
    expect(ctrl.hasVault, isFalse);
    expect(ctrl.isUnlocked, isFalse);

    const master1 = 'Correct-Horse-Battery-Staple-99!';
    final rec1 = await ctrl.createVault(master1);
    final crockford1 = RecoveryKeyCodec.encodeCrockford(sodium, rec1);
    final bip39_1 = RecoveryKeyCodec.encodeBip39(sodium, rec1).join(' ');
    expect(ctrl.hasVault, isTrue);
    expect(ctrl.isUnlocked, isTrue);

    final id1 = ctrl.saveEntry(
      title: 'GitHub',
      domain: 'github.com',
      username: 'alice',
      password: 'gh-secret-password',
      totpSecret: 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ',
      tags: const ['dev'],
      notes: 'work token',
    );
    expect(ctrl.entries.length, equals(1));
    expect(ctrl.readSecret(id1).password, equals('gh-secret-password'));

    // Clipboard copy + onBeforeCopySecret + auto-clear after TTL.
    await ctrl.copySecret('gh-secret-password');
    expect(copiedLog, equals(['gh-secret-password']));
    expect(platform.clipboard, equals('gh-secret-password'));
    expect(ctrl.clipboardSecondsLeft, equals(2));
    await Future<void>.delayed(const Duration(milliseconds: 2400));
    expect(platform.clipboard, isNull);
    expect(ctrl.clipboardSecondsLeft, equals(0));

    // Path-1 password change keeps original recovery key valid.
    const master2 = 'Tr0ub4dor&3-Correct-Horse-2026!';
    await ctrl.changePasswordPath1(master2);
    await ctrl.lock();
    expect(ctrl.isUnlocked, isFalse);

    await ctrl.unlockWithRecoveryKey(crockford1);
    expect(ctrl.isUnlocked, isTrue);
    await ctrl.lock();

    await ctrl.unlockWithRecoveryKey(bip39_1);
    expect(ctrl.isUnlocked, isTrue);

    // Export cold archive before Path-2 + test cold import.
    final archive = ctrl.exportColdArchive();

    // Path-2 emergency rotation with forced new recovery key.
    const master3 = 'Emergency-Rotated-Passphrase-77!';
    final rec2 = await ctrl.rotateDekPath2(
      newPassword: master3,
      forceNewRecoveryKey: true,
    );
    expect(rec2.length, equals(32));
    expect(ctrl.readSecret(id1).password, equals('gh-secret-password'));

    // Delete entry (tombstone).
    ctrl.deleteEntry(id1);
    expect(ctrl.entries, isEmpty);

    // Lock, simulate immediate copy + lock clear, then cold-restore archive.
    await ctrl.unlockWithPassword(master3).catchError((_) {});
    await ctrl.copySecret('temp-secret');
    expect(platform.clipboard, equals('temp-secret'));
    await ctrl.lock();
    expect(platform.clipboard, isNull);

    // Cold import must also clear any stale unlock_backoff.bin so re-unlock works.
    final activeRec = await ctrl.importColdArchive(
      ycv1Bytes: archive,
      masterPassword: master2,
    );
    expect(activeRec.length, equals(32));
    expect(ctrl.watermarkStatus, equals(WatermarkStatus.normal));
    expect(ctrl.entries.length, equals(1));
    await ctrl.lock();
    await ctrl.unlockWithPassword(master2);
    expect(ctrl.readSecret(id1).password, equals('gh-secret-password'));
  });
}
