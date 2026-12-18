import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/vault/android_keystore.dart';
import 'package:local_file_drop/vault/sodium_ffi.dart';
import 'package:local_file_drop/vault/vault_engine.dart';

/// In-memory Keystore simulator matching `VaultKeystore.kt` wire layout:
/// `[0x01][12-byte IV][ciphertext + 16-byte tag]`.
class FakeKeystoreBackend implements KeystoreBackend {
  FakeKeystoreBackend(this._sodium) {
    _hwKey32 = _sodium.randomBytes(32);
  }

  final SodiumFfi _sodium;
  late Uint8List _hwKey32;
  bool keyLost = false;
  bool strongBox = true;

  @override
  Future<Uint8List> protect(Uint8List plaintext) async {
    if (keyLost) {
      throw StateError('AndroidKeyStore key missing or invalidated');
    }
    final iv12 = _sodium.randomBytes(12);
    // Pad 12B IV to 24B for XChaCha20-Poly1305 in unit test simulation while
    // preserving the exact `[0x01][12B IV][cipher+16B tag]` wire envelope.
    final nonce24 = Uint8List(24)..setRange(0, 12, iv12);
    final cipher = _sodium.xchacha20Poly1305Encrypt(
      key32: _hwKey32,
      nonce24: nonce24,
      plaintext: plaintext,
      aad: Uint8List.fromList('fake-android-keystore-v1'.codeUnits),
    );
    return Uint8List.fromList(<int>[0x01, ...iv12, ...cipher]);
  }

  @override
  Future<Uint8List> unprotect(Uint8List sealed) async {
    if (keyLost) {
      throw StateError('AndroidKeyStore key missing or invalidated');
    }
    if (sealed.length < 1 + 12 + 16 || sealed[0] != 0x01) {
      throw ArgumentError('Invalid Keystore sealed blob');
    }
    final iv12 = Uint8List.sublistView(sealed, 1, 13);
    final nonce24 = Uint8List(24)..setRange(0, 12, iv12);
    final cipher = Uint8List.sublistView(sealed, 13);
    return _sodium.xchacha20Poly1305Decrypt(
      key32: _hwKey32,
      nonce24: nonce24,
      ciphertextAndTag: cipher,
      aad: Uint8List.fromList('fake-android-keystore-v1'.codeUnits),
    );
  }

  @override
  Future<void> deleteKey() async {
    keyLost = true;
    _hwKey32 = _sodium.randomBytes(32);
  }

  @override
  Future<bool> isStrongBoxBacked() async => strongBox;
}

void main() {
  late SodiumFfi sodium;
  late Directory tempDir;

  setUpAll(() {
    sodium = SodiumFfi.open();
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('yc_android_ks_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('AndroidKeystoreKeyProtector round-trip + VaultEngine integration',
      () async {
    final backend = FakeKeystoreBackend(sodium);
    final wrapFile = File('${tempDir.path}/ks_wrap.bin');
    final protector = await AndroidKeystoreKeyProtector.open(
      sodium: sodium,
      backend: backend,
      sealedWrapKeyFile: wrapFile,
    );
    expect(wrapFile.existsSync(), isTrue);

    final secret = Uint8List.fromList('local-mac-key-32-bytes-012345678'.codeUnits);
    final sealed = protector.protect(secret);
    expect(protector.unprotect(sealed), equals(secret));

    // Re-open from persisted sealed wrap key file.
    protector.dispose();
    expect(() => protector.protect(secret), throwsStateError);
    expect(() => protector.unprotect(sealed), throwsStateError);

    final reopened = await AndroidKeystoreKeyProtector.open(
      sodium: sodium,
      backend: backend,
      sealedWrapKeyFile: wrapFile,
    );
    expect(reopened.unprotect(sealed), equals(secret));

    // Full VaultEngine create + unlock + putEntry using AndroidKeystoreKeyProtector.
    final vaultDir = Directory('${tempDir.path}/vault_store');
    final stateDir = Directory('${tempDir.path}/vault_state');
    final engine = VaultEngine(
      sodium: sodium,
      vaultStoreDir: vaultDir,
      vaultStateDir: stateDir,
      protector: reopened,
    );
    const master = 'Correct-Horse-Battery-Staple-99!';
    engine.createVault(masterPassword: master);
    engine.putEntry(
      title: 'GitHub',
      domain: 'github.com',
      username: 'dev',
      password: 's3cr3t-password!',
    );
    engine.lock();

    final check = engine.checkWatermarkState();
    expect(check.status, equals(WatermarkStatus.normal));

    engine.unlockWithPassword(master);
    final entries = engine.listEntries();
    expect(entries.length, equals(1));
    expect(engine.readSecret(entries.first.entryId).password,
        equals('s3cr3t-password!'));
    engine.lock();
    reopened.dispose();
  });

  test('Keystore key loss fails closed and triggers watermark recovery',
      () async {
    final backend = FakeKeystoreBackend(sodium);
    final wrapFile = File('${tempDir.path}/ks_wrap.bin');
    final protector = await AndroidKeystoreKeyProtector.open(
      sodium: sodium,
      backend: backend,
      sealedWrapKeyFile: wrapFile,
    );

    final vaultDir = Directory('${tempDir.path}/vault_store');
    final stateDir = Directory('${tempDir.path}/vault_state');
    final engine = VaultEngine(
      sodium: sodium,
      vaultStoreDir: vaultDir,
      vaultStateDir: stateDir,
      protector: protector,
    );
    const master = 'Correct-Horse-Battery-Staple-99!';
    engine.createVault(masterPassword: master);
    final entryId = engine.putEntry(
      title: 'RecoveryTest',
      username: 'alice',
      password: 'ks-loss-recovery-password',
    );
    final archive = engine.exportColdArchive();
    engine.lock();

    // Watermark-file-only loss (Keystore intact) -> unverifiable -> reanchorWatermark.
    File('${stateDir.path}/high_watermark.bin').deleteSync();
    expect(engine.checkWatermarkState().status,
        equals(WatermarkStatus.unverifiable));
    engine.reanchorWatermark(masterPassword: master);
    expect(engine.checkWatermarkState().status, equals(WatermarkStatus.normal));
    protector.dispose();

    // Simulate permanent OS Keystore reset / key invalidation.
    await backend.deleteKey();
    await expectLater(
      AndroidKeystoreKeyProtector.open(
        sodium: sodium,
        backend: backend,
        sealedWrapKeyFile: wrapFile,
      ),
      throwsStateError,
    );

    // Caller removes stale wrap key, opens fresh Keystore key, and cold-reanchors.
    wrapFile.deleteSync();
    backend.keyLost = false;
    final freshProtector = await AndroidKeystoreKeyProtector.open(
      sodium: sodium,
      backend: backend,
      sealedWrapKeyFile: wrapFile,
    );
    final engine2 = VaultEngine(
      sodium: sodium,
      vaultStoreDir: vaultDir,
      vaultStateDir: stateDir,
      protector: freshProtector,
    );
    expect(engine2.checkWatermarkState().status,
        equals(WatermarkStatus.unverifiable));
    engine2.importColdArchiveAndReanchor(
      ycv1Bytes: archive,
      masterPassword: master,
      allowOverwriteExisting: true,
    );
    expect(engine2.checkWatermarkState().status, equals(WatermarkStatus.normal));
    expect(engine2.readSecret(entryId).password,
        equals('ks-loss-recovery-password'));
    engine2.lock();
    freshProtector.dispose();
  });
}
