import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:path/path.dart' as p;

import 'atomic_fs.dart';
import 'local_key_protector.dart';
import 'sodium_ffi.dart';
import 'update_state_file.dart';

class UpdateVerificationException implements Exception {
  UpdateVerificationException(this.message);
  final String message;

  @override
  String toString() => 'UpdateVerificationException: $message';
}

/// Primary + offline backup Ed25519 trust anchors for signed release manifests.
class UpdateTrustAnchors {
  const UpdateTrustAnchors({
    required this.primaryPubKeyHex,
    required this.backupPubKeyHex,
  });

  // DEV TEST KEYS ONLY (feat/vault-phase0): replace with offline production
  // Ed25519 public keys before merging to main.
  static const defaultAnchors = UpdateTrustAnchors(
    primaryPubKeyHex:
        'd04ab232742bb4ab3a1368bd4615e4e6d0224ab71a016baf8520a332c9778737',
    backupPubKeyHex:
        'a09aa5f47a6759802ff955f8dc2d2a14a5c99d23be97f864127ff9383455a4f0',
  );

  final String primaryPubKeyHex;
  final String backupPubKeyHex;

  Uint8List get primaryPubKey32 => _decodeHex32(primaryPubKeyHex, 'primary');
  Uint8List get backupPubKey32 => _decodeHex32(backupPubKeyHex, 'backup');

  static Uint8List _decodeHex32(String hex, String label) {
    final clean = hex.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(clean)) {
      throw ArgumentError('Invalid $label Ed25519 public key hex');
    }
    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }
}

class ReleaseManifestAsset {
  const ReleaseManifestAsset({
    required this.name,
    required this.sha256,
    required this.size,
  });

  final String name;
  final String sha256;
  final int size;
}

class ReleaseManifest {
  const ReleaseManifest({
    required this.schemaVersion,
    required this.version,
    required this.buildNumber,
    required this.publishedAtUtcSec,
    required this.expiresAtUtcSec,
    required this.assets,
  });

  final int schemaVersion;
  final String version;
  final int buildNumber;
  final int publishedAtUtcSec;
  final int expiresAtUtcSec;
  final Map<String, ReleaseManifestAsset> assets;
}

class UpdateVerificationResult {
  const UpdateVerificationResult({
    required this.manifest,
    required this.asset,
    required this.isExpiredWarning,
    required this.verifiedKeyRole,
  });

  final ReleaseManifest manifest;
  final ReleaseManifestAsset asset;
  final bool isExpiredWarning;
  final String verifiedKeyRole;
}

/// Phase 1 signed release manifest & anti-downgrade verifier (RFC v2.4.2 §6).
class UpdateVerifier {
  UpdateVerifier({
    required this.sodium,
    required this.trustAnchors,
    required this.updateStateDir,
    required this.protector,
  });

  static const String domainPrefix = 'yc-release-manifest/v1\n';

  final SodiumFfi sodium;
  final UpdateTrustAnchors trustAnchors;
  final Directory updateStateDir;
  final LocalKeyProtector protector;

  File get _stateFile => File(p.join(updateStateDir.path, 'app_update_state.bin'));
  File get _macKeyFile => File(p.join(updateStateDir.path, 'update_mac.key'));

  static Uint8List buildSignedMessage(Uint8List rawManifestBytes) {
    final prefix = utf8.encode(domainPrefix);
    return Uint8List.fromList(<int>[...prefix, ...rawManifestBytes]);
  }

  /// Deterministic signing helper for unit tests and offline release tooling.
  static Uint8List signManifestForTest(
    SodiumFfi sodium,
    Uint8List rawManifestBytes,
    Uint8List seed32,
  ) {
    final kp = sodium.ed25519KeypairFromSeed(seed32);
    try {
      return sodium.ed25519SignDetached(
        buildSignedMessage(rawManifestBytes),
        kp.secretKey64,
      );
    } finally {
      sodium.memzeroBytes(kp.secretKey64);
    }
  }

  UpdateVerificationResult verifyManifestBytes({
    required Uint8List rawManifestBytes,
    required Uint8List signature64,
    required int currentBuildNumber,
    required String platformKey,
    DateTime? nowUtc,
  }) {
    if (signature64.length != SodiumFfi.ed25519SignatureBytes) {
      throw UpdateVerificationException(
          'Invalid manifest signature length: ${signature64.length}');
    }
    final msg = buildSignedMessage(rawManifestBytes);
    final String role;
    if (sodium.ed25519VerifyDetached(
        signature64, msg, trustAnchors.primaryPubKey32)) {
      role = 'primary';
    } else if (sodium.ed25519VerifyDetached(
        signature64, msg, trustAnchors.backupPubKey32)) {
      role = 'backup';
    } else {
      throw UpdateVerificationException(
          'Release manifest Ed25519 signature verification failed');
    }

    final manifest = _parseManifest(rawManifestBytes);
    final asset = manifest.assets[platformKey];
    if (asset == null) {
      throw UpdateVerificationException(
          'Release manifest missing asset for platform "$platformKey"');
    }

    final nowSec =
        (nowUtc ?? DateTime.now().toUtc()).millisecondsSinceEpoch ~/ 1000;

    final persistedMax = _readPersistedMaxBuildNumber();
    if (manifest.buildNumber <= currentBuildNumber) {
      throw UpdateVerificationException(
          'Release buildNumber ${manifest.buildNumber} is not newer than current $currentBuildNumber');
    }
    if (manifest.buildNumber < persistedMax) {
      throw UpdateVerificationException(
          'Anti-downgrade rejection: buildNumber ${manifest.buildNumber} < maxSeenBuildNumber $persistedMax');
    }

    final nextMax =
        manifest.buildNumber > persistedMax ? manifest.buildNumber : persistedMax;
    _writePersistedState(
      AppUpdateStateFile(
        maxSeenBuildNumber: nextMax,
        lastCheckedUtcSec: BigInt.from(nowSec < 0 ? 0 : nowSec),
      ),
    );

    return UpdateVerificationResult(
      manifest: manifest,
      asset: asset,
      isExpiredWarning: nowSec > manifest.expiresAtUtcSec,
      verifiedKeyRole: role,
    );
  }

  /// Verifies exact file size and SHA-256 of a downloaded package, deleting the
  /// file on any mismatch.
  Future<void> verifyDownloadedPackage(
    File file,
    ReleaseManifestAsset asset,
  ) async {
    if (!file.existsSync()) {
      throw UpdateVerificationException('Downloaded package does not exist');
    }
    final actualSize = file.lengthSync();
    if (actualSize != asset.size) {
      _tryDelete(file);
      throw UpdateVerificationException(
          'Package size mismatch: expected ${asset.size}, got $actualSize');
    }
    final digest = await crypto_pkg.sha256.bind(file.openRead()).first;
    final actualHex = digest.toString().toLowerCase();
    if (actualHex != asset.sha256.toLowerCase()) {
      _tryDelete(file);
      throw UpdateVerificationException(
          'Package SHA-256 mismatch: expected ${asset.sha256}, got $actualHex');
    }
  }

  ReleaseManifest _parseManifest(Uint8List rawBytes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(rawBytes));
    } catch (e) {
      throw UpdateVerificationException('Invalid manifest JSON: $e');
    }
    if (decoded is! Map<String, dynamic>) {
      throw UpdateVerificationException('Manifest JSON must be an object');
    }
    final schemaVersion = decoded['schemaVersion'];
    if (schemaVersion != 1) {
      throw UpdateVerificationException(
          'Unsupported manifest schemaVersion: $schemaVersion');
    }
    final version = decoded['version'];
    final buildNumber = decoded['buildNumber'];
    final publishedAt = decoded['publishedAtUtcSec'];
    final expiresAt = decoded['expiresAtUtcSec'];
    final rawAssets = decoded['assets'];
    if (version is! String || version.trim().isEmpty) {
      throw UpdateVerificationException('Manifest missing valid version');
    }
    if (buildNumber is! int || buildNumber <= 0) {
      throw UpdateVerificationException('Manifest missing valid buildNumber');
    }
    if (publishedAt is! int || expiresAt is! int || expiresAt < publishedAt) {
      throw UpdateVerificationException('Manifest has invalid timestamps');
    }
    if (rawAssets is! Map<String, dynamic> || rawAssets.isEmpty) {
      throw UpdateVerificationException('Manifest missing assets map');
    }

    final assets = <String, ReleaseManifestAsset>{};
    for (final entry in rawAssets.entries) {
      final v = entry.value;
      if (v is! Map<String, dynamic>) {
        throw UpdateVerificationException('Invalid asset entry: ${entry.key}');
      }
      final name = v['name'];
      final sha = v['sha256'];
      final size = v['size'];
      if (name is! String ||
          name.isEmpty ||
          sha is! String ||
          !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha) ||
          size is! int ||
          size <= 0) {
        throw UpdateVerificationException(
            'Invalid asset metadata for ${entry.key}');
      }
      assets[entry.key] = ReleaseManifestAsset(
        name: name,
        sha256: sha.toLowerCase(),
        size: size,
      );
    }

    return ReleaseManifest(
      schemaVersion: schemaVersion as int,
      version: version,
      buildNumber: buildNumber,
      publishedAtUtcSec: publishedAt,
      expiresAtUtcSec: expiresAt,
      assets: assets,
    );
  }

  int _readPersistedMaxBuildNumber() {
    if (!_stateFile.existsSync()) {
      return 0;
    }
    if (!_macKeyFile.existsSync()) {
      throw UpdateVerificationException(
          'Missing update MAC key while app_update_state.bin exists');
    }
    final Uint8List macKey;
    try {
      macKey = protector.unprotect(_macKeyFile.readAsBytesSync());
    } catch (e) {
      throw UpdateVerificationException('Failed to unwrap update MAC key: $e');
    }
    try {
      if (macKey.length != 32) {
        throw UpdateVerificationException('Invalid update MAC key length');
      }
      final state = AppUpdateStateFile.decodeAndVerify(
        sodium,
        macKey,
        _stateFile.readAsBytesSync(),
      );
      return state.maxSeenBuildNumber;
    } on VaultFormatException catch (e) {
      throw UpdateVerificationException('Tampered app_update_state.bin: $e');
    } finally {
      sodium.memzeroBytes(macKey);
    }
  }

  void _writePersistedState(AppUpdateStateFile state) {
    updateStateDir.createSync(recursive: true);
    final Uint8List macKey;
    if (_macKeyFile.existsSync()) {
      macKey = protector.unprotect(_macKeyFile.readAsBytesSync());
    } else {
      macKey = sodium.randomBytes(32);
      AtomicFs.writeBytesAtomic(_macKeyFile, protector.protect(macKey));
    }
    try {
      final encoded = state.encode(sodium, macKey);
      AtomicFs.writeBytesAtomic(_stateFile, encoded);
    } finally {
      sodium.memzeroBytes(macKey);
    }
  }

  static void _tryDelete(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
  }
}
