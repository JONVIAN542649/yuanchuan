import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/update_service.dart';
import 'package:local_file_drop/security/sodium_ffi.dart';
import 'package:local_file_drop/security/update_verifier.dart';
import 'package:local_file_drop/security/local_key_protector.dart';

void main() {
  late SodiumFfi sodium;
  late Directory tempDir;
  late TestLocalKeyProtector protector;

  final primarySeed = Uint8List.fromList(List.filled(32, 0x11));
  final backupSeed = Uint8List.fromList(List.filled(32, 0x22));
  final attackerSeed = Uint8List.fromList(List.filled(32, 0x99));

  Uint8List makeManifestBytes({
    int buildNumber = 51,
    String version = '0.14.7',
    int publishedAt = 1797400000,
    int expiresAt = 1828936000,
    String winSha =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    int winSize = 1024,
    String androidSha =
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    int androidSize = 2048,
  }) {
    final map = <String, dynamic>{
      'schemaVersion': 1,
      'version': version,
      'buildNumber': buildNumber,
      'publishedAtUtcSec': publishedAt,
      'expiresAtUtcSec': expiresAt,
      'assets': <String, dynamic>{
        'windows-x64': <String, dynamic>{
          'name': 'YuanChuan-win64.zip',
          'sha256': winSha,
          'size': winSize,
        },
        'android-arm64': <String, dynamic>{
          'name': 'YuanChuan-arm64.apk',
          'sha256': androidSha,
          'size': androidSize,
        },
      },
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(map)));
  }

  setUpAll(() {
    sodium = SodiumFfi.open();
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('yc_update_verifier_test_');
    protector = TestLocalKeyProtector(sodium, sodium.randomBytes(32));
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  UpdateVerifier makeVerifier() => UpdateVerifier(
        sodium: sodium,
        trustAnchors: UpdateTrustAnchors.defaultAnchors,
        updateStateDir: tempDir,
        protector: protector,
      );

  test('1. Valid primary signature accepted and persists YCUS (52B)', () {
    final verifier = makeVerifier();
    final raw = makeManifestBytes(buildNumber: 55);
    final sig = UpdateVerifier.signManifestForTest(sodium, raw, primarySeed);

    final res = verifier.verifyManifestBytes(
      rawManifestBytes: raw,
      signature64: sig,
      currentBuildNumber: 50,
      platformKey: 'windows-x64',
      nowUtc: DateTime.fromMillisecondsSinceEpoch(1797500000 * 1000, isUtc: true),
    );
    expect(res.verifiedKeyRole, equals('primary'));
    expect(res.isExpiredWarning, isFalse);
    expect(res.manifest.buildNumber, equals(55));
    expect(res.asset.name, equals('YuanChuan-win64.zip'));

    final stateFile = File('${tempDir.path}/app_update_state.bin');
    expect(stateFile.existsSync(), isTrue);
    expect(stateFile.lengthSync(), equals(52));
  });

  test('2. Valid backup signature accepted', () {
    final verifier = makeVerifier();
    final raw = makeManifestBytes(buildNumber: 56);
    final sig = UpdateVerifier.signManifestForTest(sodium, raw, backupSeed);

    final res = verifier.verifyManifestBytes(
      rawManifestBytes: raw,
      signature64: sig,
      currentBuildNumber: 50,
      platformKey: 'android-arm64',
      nowUtc: DateTime.fromMillisecondsSinceEpoch(1797500000 * 1000, isUtc: true),
    );
    expect(res.verifiedKeyRole, equals('backup'));
    expect(res.asset.name, equals('YuanChuan-arm64.apk'));
  });

  test('3. Tampered manifest byte rejected', () {
    final verifier = makeVerifier();
    final raw = makeManifestBytes(buildNumber: 55);
    final sig = UpdateVerifier.signManifestForTest(sodium, raw, primarySeed);
    final tampered = Uint8List.fromList(raw);
    tampered[5] ^= 0x01;

    expect(
      () => verifier.verifyManifestBytes(
        rawManifestBytes: tampered,
        signature64: sig,
        currentBuildNumber: 50,
        platformKey: 'windows-x64',
      ),
      throwsA(isA<UpdateVerificationException>()),
    );
  });

  test('4. Unknown/forged signing key rejected', () {
    final verifier = makeVerifier();
    final raw = makeManifestBytes(buildNumber: 55);
    final forgedSig =
        UpdateVerifier.signManifestForTest(sodium, raw, attackerSeed);

    expect(
      () => verifier.verifyManifestBytes(
        rawManifestBytes: raw,
        signature64: forgedSig,
        currentBuildNumber: 50,
        platformKey: 'windows-x64',
      ),
      throwsA(isA<UpdateVerificationException>()),
    );
  });

  test('5. Validly signed downgrade rejected (both <= current & < maxSeen)',
      () {
    final verifier = makeVerifier();
    final raw50 = makeManifestBytes(buildNumber: 50);
    final sig50 = UpdateVerifier.signManifestForTest(sodium, raw50, primarySeed);
    expect(
      () => verifier.verifyManifestBytes(
        rawManifestBytes: raw50,
        signature64: sig50,
        currentBuildNumber: 50,
        platformKey: 'windows-x64',
      ),
      throwsA(isA<UpdateVerificationException>()),
    );

    final raw60 = makeManifestBytes(buildNumber: 60);
    final sig60 = UpdateVerifier.signManifestForTest(sodium, raw60, primarySeed);
    verifier.verifyManifestBytes(
      rawManifestBytes: raw60,
      signature64: sig60,
      currentBuildNumber: 50,
      platformKey: 'windows-x64',
      nowUtc: DateTime.fromMillisecondsSinceEpoch(1797500000 * 1000, isUtc: true),
    );

    // Even if currentBuildNumber is still 50, seeing 55 after 60 must be rejected.
    final raw55 = makeManifestBytes(buildNumber: 55);
    final sig55 = UpdateVerifier.signManifestForTest(sodium, raw55, primarySeed);
    expect(
      () => verifier.verifyManifestBytes(
        rawManifestBytes: raw55,
        signature64: sig55,
        currentBuildNumber: 50,
        platformKey: 'windows-x64',
      ),
      throwsA(isA<UpdateVerificationException>()),
    );
  });

  test('6. Tampered app_update_state.bin MAC rejected', () {
    final verifier = makeVerifier();
    final raw = makeManifestBytes(buildNumber: 55);
    final sig = UpdateVerifier.signManifestForTest(sodium, raw, primarySeed);
    verifier.verifyManifestBytes(
      rawManifestBytes: raw,
      signature64: sig,
      currentBuildNumber: 50,
      platformKey: 'windows-x64',
      nowUtc: DateTime.fromMillisecondsSinceEpoch(1797500000 * 1000, isUtc: true),
    );

    final stateFile = File('${tempDir.path}/app_update_state.bin');
    final bytes = Uint8List.fromList(stateFile.readAsBytesSync());
    bytes[51] ^= 0xff;
    stateFile.writeAsBytesSync(bytes);

    final raw56 = makeManifestBytes(buildNumber: 56);
    final sig56 = UpdateVerifier.signManifestForTest(sodium, raw56, primarySeed);
    expect(
      () => verifier.verifyManifestBytes(
        rawManifestBytes: raw56,
        signature64: sig56,
        currentBuildNumber: 50,
        platformKey: 'windows-x64',
      ),
      throwsA(isA<UpdateVerificationException>()),
    );
  });

  test('7. Expired manifest triggers warning without bricking', () {
    final verifier = makeVerifier();
    final raw = makeManifestBytes(
      buildNumber: 55,
      publishedAt: 1700000000,
      expiresAt: 1710000000,
    );
    final sig = UpdateVerifier.signManifestForTest(sodium, raw, primarySeed);

    final res = verifier.verifyManifestBytes(
      rawManifestBytes: raw,
      signature64: sig,
      currentBuildNumber: 50,
      platformKey: 'windows-x64',
      nowUtc: DateTime.fromMillisecondsSinceEpoch(1720000000 * 1000, isUtc: true),
    );
    expect(res.isExpiredWarning, isTrue);
    expect(res.manifest.buildNumber, equals(55));
  });

  test('8. Downloaded package size or SHA-256 mismatch rejected and deleted',
      () async {
    final verifier = makeVerifier();
    final payload = Uint8List.fromList(utf8.encode('valid-release-bytes'));
    final sha = crypto_pkg.sha256.convert(payload).toString();
    final asset = ReleaseManifestAsset(
      name: 'pkg.zip',
      sha256: sha,
      size: payload.length,
    );

    final okFile = File('${tempDir.path}/ok.zip')..writeAsBytesSync(payload);
    await verifier.verifyDownloadedPackage(okFile, asset);
    expect(okFile.existsSync(), isTrue);

    final badSizeFile = File('${tempDir.path}/bad_size.zip')
      ..writeAsBytesSync(Uint8List.fromList([...payload, 0]));
    await expectLater(
      verifier.verifyDownloadedPackage(badSizeFile, asset),
      throwsA(isA<UpdateVerificationException>()),
    );
    expect(badSizeFile.existsSync(), isFalse);

    final badHashPayload = Uint8List.fromList(payload)..[0] ^= 0xff;
    final badHashFile = File('${tempDir.path}/bad_hash.zip')
      ..writeAsBytesSync(badHashPayload);
    await expectLater(
      verifier.verifyDownloadedPackage(badHashFile, asset),
      throwsA(isA<UpdateVerificationException>()),
    );
    expect(badHashFile.existsSync(), isFalse);
  });

  test('9. UpdateService.verifySignedReleaseBytes end-to-end', () async {
    final raw = makeManifestBytes(buildNumber: 51);
    final sig = UpdateVerifier.signManifestForTest(sodium, raw, primarySeed);

    final res = await UpdateService.verifySignedReleaseBytes(
      rawManifestBytes: raw,
      signature64: sig,
      currentBuildNumber: 50,
      platformKey: 'windows-x64',
      updateStateDir: tempDir,
      protector: protector,
      nowUtc:
          DateTime.fromMillisecondsSinceEpoch(1797500000 * 1000, isUtc: true),
    );
    expect(res.manifest.buildNumber, equals(51));
    expect(res.verifiedKeyRole, equals('primary'));
  });
}
