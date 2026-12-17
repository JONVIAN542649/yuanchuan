import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'atomic_fs.dart';
import 'password_policy.dart';
import 'recovery_key.dart';
import 'sodium_ffi.dart';
import 'vault_format.dart';
import 'windows_dpapi.dart';

enum WatermarkStatus { normal, rollbackDetected, unverifiable }

class VaultSecurityException implements Exception {
  VaultSecurityException(this.message, {this.status});
  final String message;
  final WatermarkStatus? status;

  @override
  String toString() => 'VaultSecurityException: $message';
}

class VaultEntryIndex {
  VaultEntryIndex({
    required this.entryId,
    required this.objectId,
    required this.objectSha256,
    required this.title,
    required this.domain,
    required this.url,
    required this.username,
    required this.tags,
    required this.deleted,
  });

  final String entryId;
  final Uint8List objectId;
  final Uint8List objectSha256;
  final String title;
  final String domain;
  final String url;
  final String username;
  final List<String> tags;
  final bool deleted;
}

class VaultEntrySecret {
  VaultEntrySecret({
    required this.entryId,
    required this.password,
    required this.totpSecret,
    required this.notes,
    required this.customFields,
  });

  final String entryId;
  final String password;
  final String totpSecret;
  final String notes;
  final Map<String, String> customFields;
}

/// Persistent MAC-protected exponential backoff (2s->5s->15s->30s->60s from 3rd failure).
class PersistentBackoff {
  PersistentBackoff({
    required this.file,
    required this.sodium,
    required this.macKey32,
    DateTime Function()? nowProvider,
  }) : _now = nowProvider ?? (() => DateTime.now().toUtc());

  static const List<int> _delaysSec = <int>[0, 0, 2, 5, 15, 30, 60];

  final File file;
  final SodiumFfi sodium;
  final Uint8List macKey32;
  final DateTime Function() _now;

  ({int failures, int lockedUntilMs}) _load() {
    if (!file.existsSync()) return (failures: 0, lockedUntilMs: 0);
    final raw = file.readAsBytesSync();
    if (raw.length != 56) {
      return (failures: 3, lockedUntilMs: _now().millisecondsSinceEpoch + 2000);
    }
    final body = Uint8List.sublistView(raw, 0, 24);
    final mac = Uint8List.sublistView(raw, 24, 56);
    if (!sodium.hmacSha256Verify(macKey32, body, mac)) {
      // Tampered backoff -> fail-closed penalty.
      return (failures: 5, lockedUntilMs: _now().millisecondsSinceEpoch + 30000);
    }
    final r = VaultByteReader(Uint8List.fromList(body));
    if (r.readAscii(4) != 'YCBK') {
      return (failures: 5, lockedUntilMs: _now().millisecondsSinceEpoch + 30000);
    }
    final ver = r.readU32();
    if (ver != VaultFormat.formatVersion) {
      return (failures: 5, lockedUntilMs: _now().millisecondsSinceEpoch + 30000);
    }
    final failures = r.readU64().toInt();
    final lockedUntilMs = r.readU64().toInt();
    return (failures: failures, lockedUntilMs: lockedUntilMs);
  }

  void _save(int failures, int lockedUntilMs) {
    final body = (VaultByteWriter()
          ..writeAscii('YCBK')
          ..writeU32(VaultFormat.formatVersion)
          ..writeU64(BigInt.from(failures))
          ..writeU64(BigInt.from(lockedUntilMs)))
        .toBytes();
    final mac = sodium.hmacSha256(macKey32, body);
    AtomicFs.writeBytesAtomic(file, Uint8List.fromList(<int>[...body, ...mac]));
  }

  void ensureNotLocked() {
    final st = _load();
    final nowMs = _now().millisecondsSinceEpoch;
    if (st.lockedUntilMs > nowMs) {
      final waitSec = ((st.lockedUntilMs - nowMs) / 1000).ceil();
      throw VaultSecurityException(
          'Unlock throttled; retry after ${waitSec}s (failures=${st.failures})');
    }
  }

  void recordFailure() {
    final st = _load();
    final nextFailures = st.failures + 1;
    final idx = nextFailures >= _delaysSec.length
        ? _delaysSec.length - 1
        : nextFailures;
    final delayMs = _delaysSec[idx] * 1000;
    final untilMs =
        delayMs == 0 ? 0 : _now().millisecondsSinceEpoch + delayMs;
    _save(nextFailures, untilMs);
  }

  void reset() {
    _save(0, 0);
  }
}

class _UnlockedSession {
  _UnlockedSession({
    required this.pool,
    required this.vaultId,
    required this.dekEpoch,
    required this.headerRevision,
    required this.masterSlotRevision,
    required this.recoverySlotRevision,
    required this.mKiB,
    required this.t,
    required this.vaultRootPubKey,
    required this.deviceId,
    required this.devicePubKey,
    required this.deviceSecretKey,
    required this.manifest,
    required this.activeHeaderFile,
    required this.headManifestHashes,
  });

  final VaultNativePool pool;
  final Uint8List vaultId;
  int dekEpoch;
  BigInt headerRevision;
  BigInt masterSlotRevision;
  BigInt recoverySlotRevision;
  int mKiB;
  int t;
  Uint8List vaultRootPubKey;
  final Uint8List deviceId;
  final Uint8List devicePubKey;
  final Uint8List deviceSecretKey;
  Map<String, dynamic> manifest;
  String activeHeaderFile;
  List<Uint8List> headManifestHashes;
}

/// Single-device Track A vault engine (RFC v2.4 Phase 0).
class VaultEngine {
  VaultEngine({
    required this.vaultStoreDir,
    required this.vaultStateDir,
    required this.sodium,
    required this.protector,
    DateTime Function()? nowProvider,
    this.crashHook,
  }) : _now = nowProvider ?? (() => DateTime.now().toUtc());

  final Directory vaultStoreDir;
  final Directory vaultStateDir;
  final SodiumFfi sodium;
  final LocalKeyProtector protector;
  final DateTime Function() _now;
  final CrashHook? crashHook;

  _UnlockedSession? _session;
  bool get isUnlocked => _session != null;
  bool get hasVault =>
      _headFile.existsSync() ||
      (_headersDir.existsSync() && _headersDir.listSync().isNotEmpty);

  Directory get _headersDir => Directory('${vaultStoreDir.path}/headers');
  Directory get _manifestsDir => Directory('${vaultStoreDir.path}/manifests');
  Directory get _entriesDir => Directory('${vaultStoreDir.path}/entries');
  Directory get _backupsDir => Directory('${vaultStoreDir.path}/backups');

  File get _headFile => File('${vaultStateDir.path}/HEAD.bin');
  File get _counterReserveFile =>
      File('${vaultStateDir.path}/counter_reserve.bin');
  File get _watermarkFile => File('${vaultStateDir.path}/high_watermark.bin');
  File get _watermarkKeyFile => File('${vaultStateDir.path}/watermark_key.enc');
  File get _deviceIdentityFile =>
      File('${vaultStateDir.path}/device_identity.enc');
  File get _backoffFile => File('${vaultStateDir.path}/unlock_backoff.bin');

  void lock() {
    final s = _session;
    if (s == null) return;
    sodium.memzeroBytes(s.deviceSecretKey);
    s.pool.dispose();
    _session = null;
  }

  /// Creates a new vault and returns its 32B Recovery Key (display once).
  Uint8List createVault({
    required String masterPassword,
    String deviceName = 'PrimaryDevice',
    int mKiB = VaultFormat.minMemoryKiB,
    int t = VaultFormat.minIterations,
    bool simulateMemlockFailure = false,
  }) {
    if (_session != null) {
      throw StateError('Vault already unlocked');
    }
    PasswordPolicy.validateNewPassword(masterPassword);
    _validateCalibrationParams(mKiB, t);

    final vaultId = sodium.randomUuidV4();
    final deviceId = sodium.randomUuidV4();
    final dek = sodium.randomBytes(32);
    final recoveryKey = sodium.randomBytes(32);

    // Protect local watermark MAC key & device Ed25519 key in OS-private storage.
    final macKey = sodium.randomBytes(32);
    final deviceSeed = sodium.randomBytes(32);
    final deviceKp = sodium.ed25519KeypairFromSeed(deviceSeed);
    AtomicFs.writeBytesAtomic(_watermarkKeyFile, protector.protect(macKey));
    AtomicFs.writeBytesAtomic(
        _deviceIdentityFile,
        protector.protect(
            Uint8List.fromList(<int>[...deviceId, ...deviceSeed])));
    sodium.memzeroBytes(deviceSeed);

    final rootKp = _deriveVaultRootKeypair(recoveryKey, vaultId);
    final masterSalt = sodium.randomBytes(16);
    final recoverySalt = sodium.randomBytes(16);
    const dekEpoch = 1;
    final headerRevision = BigInt.one;
    final masterSlotRev = BigInt.one;
    final recoverySlotRev = BigInt.one;

    final header = _sealHeader(
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      headerRevision: headerRevision,
      vaultRootPubKey: rootKp.publicKey32,
      masterSlotRevision: masterSlotRev,
      mKiB: mKiB,
      t: t,
      masterSalt: masterSalt,
      masterPassword: masterPassword,
      recoverySlotRevision: recoverySlotRev,
      recoverySalt: recoverySalt,
      recoveryKey: recoveryKey,
      dek: dek,
    );
    sodium.memzeroBytes(rootKp.secretKey64);

    final headerBytes = header.encode();
    final headerFileName = header.canonicalFilename(sodium);
    final headerDigest = sodium.sha256(headerBytes);

    final incarnation = _nextIncarnation(BigInt.zero);
    final counter = BigInt.one;
    _writeCounterReserve(macKey, vaultId, incarnation, counter);

    final pool = VaultNativePool.allocate(sodium,
        simulateMemlockFailure: simulateMemlockFailure);
    pool.writeSlot(VaultNativePool.offsetDek, dek);
    _deriveEpochKeysIntoPool(pool, vaultId, dekEpoch);
    sodium.memzeroBytes(dek);

    final manifestMap = <String, dynamic>{
      'formatVersion': VaultFormat.formatVersion,
      'vaultId': VaultFormat.hexLower(vaultId),
      'dekEpoch': dekEpoch,
      'headerRevision': VaultU64.encode(headerRevision),
      'expectedHeaderDigest': VaultFormat.hexLower(headerDigest),
      'vaultRootPubKey': VaultFormat.hexLower(rootKp.publicKey32),
      'parentManifestHashes': <String>[],
      'deviceSeqVector': <String, dynamic>{
        VaultFormat.hexLower(deviceId): <String, String>{
          'incarnation': VaultU64.encode(incarnation),
          'counter': VaultU64.encode(counter),
        },
      },
      'authorizedDevices': <Map<String, dynamic>>[
        <String, dynamic>{
          'deviceId': VaultFormat.hexLower(deviceId),
          'ed25519PubKey': VaultFormat.hexLower(deviceKp.publicKey32),
          'name': deviceName,
          'addedEpoch': dekEpoch,
        },
      ],
      'revokedDevices': <Map<String, dynamic>>[],
      'entryStates': <String, dynamic>{},
    };

    final manifestFile = _sealManifest(
      pool: pool,
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      headerRevision: headerRevision,
      writerDeviceId: deviceId,
      writerIncarnation: incarnation,
      writerCounter: counter,
      sigKind: VaultManifestFile.sigKindNormal,
      signerSecretKey64: deviceKp.secretKey64,
      manifestJson: manifestMap,
    );
    final manifestBytes = manifestFile.encode();
    final manifestHash = manifestFile.computeManifestHash(sodium);
    final manifestFileName =
        'manifest.${VaultFormat.hexLower(Uint8List.sublistView(manifestHash, 0, 16))}.enc';

    AtomicFs.writeBytesAtomic(
        File('${_headersDir.path}/$headerFileName'), headerBytes);
    AtomicFs.writeBytesAtomic(
        File('${_manifestsDir.path}/$manifestFileName'), manifestBytes);

    final headBytes = VaultHeadFile(
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      activeHeaderFile: headerFileName,
      headManifestHashes: <Uint8List>[manifestHash],
    ).encode(sodium, macKey);
    AtomicFs.writeBytesAtomic(_headFile, headBytes);

    final wmBytes = VaultWatermarkFile(
      vaultId: vaultId,
      maxDekEpoch: dekEpoch,
      minHeaderRevision: headerRevision,
      selfIncarnation: incarnation,
      selfLastCommittedCounter: counter,
      flags: 0,
      lastHeadHashes: <Uint8List>[manifestHash],
    ).encode(sodium, macKey);
    AtomicFs.writeBytesAtomic(_watermarkFile, wmBytes);

    PersistentBackoff(
      file: _backoffFile,
      sodium: sodium,
      macKey32: macKey,
      nowProvider: _now,
    ).reset();
    sodium.memzeroBytes(macKey);

    _session = _UnlockedSession(
      pool: pool,
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      headerRevision: headerRevision,
      masterSlotRevision: masterSlotRev,
      recoverySlotRevision: recoverySlotRev,
      mKiB: mKiB,
      t: t,
      vaultRootPubKey: rootKp.publicKey32,
      deviceId: deviceId,
      devicePubKey: deviceKp.publicKey32,
      deviceSecretKey: deviceKp.secretKey64,
      manifest: manifestMap,
      activeHeaderFile: headerFileName,
      headManifestHashes: <Uint8List>[manifestHash],
    );
    return recoveryKey;
  }

  /// Evaluates the 3-state external watermark (RFC v2.4 §4.3) and auto-heals 2PC tail crashes.
  ({WatermarkStatus status, String reason, VaultHeadFile? head})
      checkWatermarkState() {
    if (!_headFile.existsSync()) {
      return (
        status: WatermarkStatus.unverifiable,
        reason: 'Missing local HEAD.bin',
        head: null
      );
    }

    Uint8List macKey;
    try {
      macKey = protector.unprotect(_watermarkKeyFile.readAsBytesSync());
    } catch (_) {
      return (
        status: WatermarkStatus.unverifiable,
        reason:
            'Local Keystore/DPAPI key unavailable (e.g. Windows password reset or OEM keystore wipe)',
        head: null
      );
    }

    try {
      final head = VaultHeadFile.decodeAndVerify(
          sodium, macKey, _headFile.readAsBytesSync());
      final headerFile = File('${_headersDir.path}/${head.activeHeaderFile}');
      if (!headerFile.existsSync()) {
        return (
          status: WatermarkStatus.rollbackDetected,
          reason: 'Active header missing: ${head.activeHeaderFile}',
          head: head
        );
      }
      final headerRaw = headerFile.readAsBytesSync();
      final header = VaultHeaderFile.decode(headerRaw);
      if (header.canonicalFilename(sodium) != head.activeHeaderFile) {
        return (
          status: WatermarkStatus.rollbackDetected,
          reason: 'Header filename hash mismatch: ${head.activeHeaderFile}',
          head: head
        );
      }
      if (!sodium.constantTimeEquals(header.vaultId, head.vaultId) ||
          header.dekEpoch != head.dekEpoch) {
        return (
          status: WatermarkStatus.rollbackDetected,
          reason: 'Header vaultId/dekEpoch mismatch with HEAD',
          head: head
        );
      }

      if (!_watermarkFile.existsSync()) {
        return (
          status: WatermarkStatus.unverifiable,
          reason: 'External high_watermark.bin missing on non-empty vault',
          head: head
        );
      }

      late VaultWatermarkFile wm;
      try {
        wm = VaultWatermarkFile.decodeAndVerify(
            sodium, macKey, _watermarkFile.readAsBytesSync());
      } catch (_) {
        return (
          status: WatermarkStatus.unverifiable,
          reason: 'high_watermark.bin MAC invalid or corrupted',
          head: head
        );
      }

      if (!sodium.constantTimeEquals(wm.vaultId, head.vaultId)) {
        return (
          status: WatermarkStatus.rollbackDetected,
          reason: 'vaultId mismatch between HEAD and watermark',
          head: head
        );
      }

      if (header.dekEpoch < wm.maxDekEpoch ||
          header.headerRevision < wm.minHeaderRevision) {
        return (
          status: WatermarkStatus.rollbackDetected,
          reason:
              'Header epoch/revision (${header.dekEpoch}/${header.headerRevision}) behind watermark (${wm.maxDekEpoch}/${wm.minHeaderRevision})',
          head: head
        );
      }

      // Verify manifest envelope hash & writer coordinates before any auto-heal.
      final headHash = head.headManifestHashes.first;
      final mfName =
          'manifest.${VaultFormat.hexLower(Uint8List.sublistView(headHash, 0, 16))}.enc';
      final mfFile = File('${_manifestsDir.path}/$mfName');
      if (!mfFile.existsSync()) {
        return (
          status: WatermarkStatus.rollbackDetected,
          reason: 'Missing head manifest file: $mfName',
          head: head
        );
      }
      final mf = VaultManifestFile.decode(mfFile.readAsBytesSync());
      if (!sodium.constantTimeEquals(mf.computeManifestHash(sodium), headHash)) {
        return (
          status: WatermarkStatus.rollbackDetected,
          reason: 'Head manifest hash mismatch',
          head: head
        );
      }

      late Uint8List selfDeviceId;
      try {
        final idBlob = protector.unprotect(_deviceIdentityFile.readAsBytesSync());
        selfDeviceId = Uint8List.fromList(idBlob.sublist(0, 16));
        sodium.memzeroBytes(idBlob);
      } catch (_) {
        return (
          status: WatermarkStatus.unverifiable,
          reason: 'Local device identity unavailable',
          head: head
        );
      }

      final isSelfWriter =
          sodium.constantTimeEquals(mf.writerDeviceId, selfDeviceId);
      final sameEpochHeader = header.dekEpoch == wm.maxDekEpoch &&
          header.headerRevision == wm.minHeaderRevision;
      if (sameEpochHeader && isSelfWriter) {
        final behindVec = mf.writerIncarnation < wm.selfIncarnation ||
            (mf.writerIncarnation == wm.selfIncarnation &&
                mf.writerCounter < wm.selfLastCommittedCounter);
        if (behindVec) {
          return (
            status: WatermarkStatus.rollbackDetected,
            reason:
                'Manifest writer (${mf.writerIncarnation}/${mf.writerCounter}) behind watermark (${wm.selfIncarnation}/${wm.selfLastCommittedCounter})',
            head: head
          );
        }
        final sameVec = mf.writerIncarnation == wm.selfIncarnation &&
            mf.writerCounter == wm.selfLastCommittedCounter;
        if (sameVec &&
            !_hashListsEqual(head.headManifestHashes, wm.lastHeadHashes)) {
          return (
            status: WatermarkStatus.rollbackDetected,
            reason: 'Equivocation or rollback at identical watermark coordinate',
            head: head
          );
        }
      }

      // 2PC startup self-heal: ONLY advance watermark when strictly ahead.
      final selfAhead = isSelfWriter &&
          (mf.writerIncarnation > wm.selfIncarnation ||
              (mf.writerIncarnation == wm.selfIncarnation &&
                  mf.writerCounter > wm.selfLastCommittedCounter));
      final strictlyAhead = header.dekEpoch > wm.maxDekEpoch ||
          header.headerRevision > wm.minHeaderRevision ||
          selfAhead;
      if (strictlyAhead) {
        final healedWm = VaultWatermarkFile(
          vaultId: head.vaultId,
          maxDekEpoch: header.dekEpoch,
          minHeaderRevision: header.headerRevision,
          selfIncarnation:
              isSelfWriter ? mf.writerIncarnation : wm.selfIncarnation,
          selfLastCommittedCounter:
              isSelfWriter ? mf.writerCounter : wm.selfLastCommittedCounter,
          flags: wm.flags,
          lastHeadHashes: head.headManifestHashes,
        ).encode(sodium, macKey);
        AtomicFs.writeBytesAtomic(_watermarkFile, healedWm);
      }

      return (status: WatermarkStatus.normal, reason: 'OK', head: head);
    } finally {
      sodium.memzeroBytes(macKey);
    }
  }

  /// Re-anchors an UNVERIFIABLE watermark after explicit user confirmation.
  /// Validates password + manifest + expectedHeaderDigest BEFORE touching `_watermarkKeyFile`.
  /// Sets `flagNeedsPeerCrossCheck` ONLY if `authorizedDevices.length > 1`.
  void reanchorWatermark({
    required String masterPassword,
    bool simulateMemlockFailure = false,
  }) {
    final headBytes = _headFile.readAsBytesSync();
    final rawHead = _parseHeadUnchecked(headBytes);
    final headerFile = File('${_headersDir.path}/${rawHead.activeHeaderFile}');
    final headerRaw = headerFile.readAsBytesSync();
    final header = VaultHeaderFile.decode(headerRaw);
    if (header.canonicalFilename(sodium) != rawHead.activeHeaderFile) {
      throw VaultSecurityException(
          'Header filename hash mismatch during reanchor');
    }

    final pool = VaultNativePool.allocate(sodium,
        simulateMemlockFailure: simulateMemlockFailure);
    try {
      _unwrapMasterSlotIntoPool(pool, header, masterPassword);
      _deriveEpochKeysIntoPool(pool, header.vaultId, header.dekEpoch);
      final manifest = _loadAndVerifyManifest(
        pool: pool,
        manifestHash: rawHead.headManifestHashes.first,
        expectedVaultId: header.vaultId,
      );
      final expectedDigest = VaultFormat.hexLower(sodium.sha256(headerRaw));
      if (manifest['expectedHeaderDigest'] != expectedDigest) {
        throw VaultSecurityException(
            'expectedHeaderDigest mismatch during reanchor');
      }

      final mfHash = rawHead.headManifestHashes.first;
      final mfName =
          'manifest.${VaultFormat.hexLower(Uint8List.sublistView(mfHash, 0, 16))}.enc';
      final mf = VaultManifestFile.decode(
          File('${_manifestsDir.path}/$mfName').readAsBytesSync());

      final authDevices = (manifest['authorizedDevices'] as List<dynamic>);
      final flags = authDevices.length > 1
          ? VaultWatermarkFile.flagNeedsPeerCrossCheck
          : 0;

      // Only write new local keys & state AFTER password and manifest verify.
      final macKey = sodium.randomBytes(32);
      try {
        AtomicFs.writeBytesAtomic(_watermarkKeyFile, protector.protect(macKey));
        if (_backoffFile.existsSync()) _backoffFile.deleteSync();
        _writeCounterReserve(
            macKey, header.vaultId, mf.writerIncarnation, mf.writerCounter);
        AtomicFs.writeBytesAtomic(
          _headFile,
          VaultHeadFile(
            vaultId: header.vaultId,
            dekEpoch: header.dekEpoch,
            activeHeaderFile: rawHead.activeHeaderFile,
            headManifestHashes: rawHead.headManifestHashes,
          ).encode(sodium, macKey),
        );
        AtomicFs.writeBytesAtomic(
          _watermarkFile,
          VaultWatermarkFile(
            vaultId: header.vaultId,
            maxDekEpoch: header.dekEpoch,
            minHeaderRevision: header.headerRevision,
            selfIncarnation: mf.writerIncarnation,
            selfLastCommittedCounter: mf.writerCounter,
            flags: flags,
            lastHeadHashes: rawHead.headManifestHashes,
          ).encode(sodium, macKey),
        );
      } finally {
        sodium.memzeroBytes(macKey);
      }
    } finally {
      pool.dispose();
    }
  }

  bool get needsPeerCrossCheck {
    final macKey = protector.unprotect(_watermarkKeyFile.readAsBytesSync());
    try {
      final wm = VaultWatermarkFile.decodeAndVerify(
          sodium, macKey, _watermarkFile.readAsBytesSync());
      return (wm.flags & VaultWatermarkFile.flagNeedsPeerCrossCheck) != 0;
    } finally {
      sodium.memzeroBytes(macKey);
    }
  }

  void unlockWithPassword(String masterPassword,
      {bool simulateMemlockFailure = false}) {
    _unlockInternal(
      masterPassword: masterPassword,
      simulateMemlockFailure: simulateMemlockFailure,
    );
  }

  void unlockWithRecoveryKey(Uint8List recoveryKey32,
      {bool simulateMemlockFailure = false}) {
    _unlockInternal(
      recoveryKey32: recoveryKey32,
      simulateMemlockFailure: simulateMemlockFailure,
    );
  }

  void _unlockInternal({
    String? masterPassword,
    Uint8List? recoveryKey32,
    bool simulateMemlockFailure = false,
  }) {
    if (_session != null) {
      throw StateError('Vault already unlocked');
    }
    // Step 1: Check external watermark & HEAD before KDF.
    final wmState = checkWatermarkState();
    if (wmState.status != WatermarkStatus.normal || wmState.head == null) {
      throw VaultSecurityException(wmState.reason, status: wmState.status);
    }
    final head = wmState.head!;

    final macKey = protector.unprotect(_watermarkKeyFile.readAsBytesSync());
    final backoff = PersistentBackoff(
      file: _backoffFile,
      sodium: sodium,
      macKey32: Uint8List.fromList(macKey),
      nowProvider: _now,
    );
    sodium.memzeroBytes(macKey);
    backoff.ensureNotLocked();

    final headerFile = File('${_headersDir.path}/${head.activeHeaderFile}');
    final headerRaw = headerFile.readAsBytesSync();
    final header = VaultHeaderFile.decode(headerRaw);

    final pool = VaultNativePool.allocate(sodium,
        simulateMemlockFailure: simulateMemlockFailure);
    try {
      // Step 2: Unwrap DEK via master or recovery slot.
      try {
        if (masterPassword != null) {
          _unwrapMasterSlotIntoPool(pool, header, masterPassword);
        } else if (recoveryKey32 != null) {
          _unwrapRecoverySlotIntoPool(pool, header, recoveryKey32);
        } else {
          throw ArgumentError('Must provide masterPassword or recoveryKey32');
        }
      } catch (e) {
        backoff.recordFailure();
        rethrow;
      }

      // Step 3: Derive epoch keys and verify + decrypt manifest.
      _deriveEpochKeysIntoPool(pool, header.vaultId, header.dekEpoch);
      final manifest = _loadAndVerifyManifest(
        pool: pool,
        manifestHash: head.headManifestHashes.first,
        expectedVaultId: header.vaultId,
      );

      // Step 4: Immediately verify expectedHeaderDigest == SHA-256(raw YCH2 bytes)
      // and strict writerCounter monotonicity against counter_reserve.bin.
      final actualDigest = VaultFormat.hexLower(sodium.sha256(headerRaw));
      if (manifest['expectedHeaderDigest'] != actualDigest) {
        throw VaultSecurityException(
            'expectedHeaderDigest mismatch: header tampered or rolled back');
      }
      if (manifest['vaultRootPubKey'] !=
          VaultFormat.hexLower(header.vaultRootPubKey)) {
        throw VaultSecurityException('vaultRootPubKey mismatch');
      }
      // Load local device Ed25519 private key only after successful unlock (H7).
      final idBlob = protector.unprotect(_deviceIdentityFile.readAsBytesSync());
      final deviceId = Uint8List.fromList(idBlob.sublist(0, 16));
      final deviceSeed = Uint8List.fromList(idBlob.sublist(16, 48));
      sodium.memzeroBytes(idBlob);
      final deviceKp = sodium.ed25519KeypairFromSeed(deviceSeed);
      sodium.memzeroBytes(deviceSeed);

      // Step 6: strict writerCounter monotonicity scoped to selfDeviceId & matching incarnation.
      final mfName =
          'manifest.${VaultFormat.hexLower(Uint8List.sublistView(head.headManifestHashes.first, 0, 16))}.enc';
      final headMf = VaultManifestFile.decode(
          File('${_manifestsDir.path}/$mfName').readAsBytesSync());
      if (headMf.writerCounter <= BigInt.zero) {
        throw VaultSecurityException('writerCounter must be > 0');
      }
      final wmKeyForCheck =
          protector.unprotect(_watermarkKeyFile.readAsBytesSync());
      try {
        if (_counterReserveFile.existsSync()) {
          final reserve = VaultCounterReserveFile.decodeAndVerify(
              sodium, wmKeyForCheck, _counterReserveFile.readAsBytesSync());
          final isSelf = sodium.constantTimeEquals(headMf.writerDeviceId, deviceId);
          if (isSelf &&
              headMf.writerIncarnation == reserve.selfIncarnation &&
              headMf.writerCounter > reserve.reservedCounter) {
            throw VaultSecurityException('writerCounter out of monotonic range');
          }
        }
      } finally {
        sodium.memzeroBytes(wmKeyForCheck);
      }

      backoff.reset();

      _session = _UnlockedSession(
        pool: pool,
        vaultId: header.vaultId,
        dekEpoch: header.dekEpoch,
        headerRevision: header.headerRevision,
        masterSlotRevision: header.masterSlotRevision,
        recoverySlotRevision: header.recoverySlotRevision,
        mKiB: header.mKiB,
        t: header.t,
        vaultRootPubKey: header.vaultRootPubKey,
        deviceId: deviceId,
        devicePubKey: deviceKp.publicKey32,
        deviceSecretKey: deviceKp.secretKey64,
        manifest: manifest,
        activeHeaderFile: head.activeHeaderFile,
        headManifestHashes: head.headManifestHashes,
      );
    } catch (_) {
      pool.dispose();
      rethrow;
    }
  }

  /// Writes or updates an entry using immutable `YCE2` + 2PC commit.
  String putEntry({
    String? entryId,
    required String title,
    String domain = '',
    String url = '',
    String username = '',
    List<String> tags = const <String>[],
    required String password,
    String totpSecret = '',
    String notes = '',
    Map<String, String> customFields = const <String, String>{},
  }) {
    final s = _requireUnlocked();
    final actualEntryId =
        entryId ?? VaultFormat.hexLower(sodium.randomUuidV4());
    final objectId = sodium.randomUuidV4();

    final entryBytes = _sealEntryBytes(
      pool: s.pool,
      vaultId: s.vaultId,
      dekEpoch: s.dekEpoch,
      objectId: objectId,
      entryId: actualEntryId,
      title: title,
      domain: domain,
      url: url,
      username: username,
      tags: tags,
      deleted: false,
      password: password,
      totpSecret: totpSecret,
      notes: notes,
      customFields: customFields,
    );
    final objectSha = sodium.sha256(entryBytes);
    final objFileName =
        '${VaultFormat.hexLower(objectId)}.${VaultFormat.hexLower(Uint8List.sublistView(objectSha, 0, 16))}.enc';

    _commitLocalMutation(
      s: s,
      newEntryFiles: <String, Uint8List>{objFileName: entryBytes},
      updateStates: (Map<String, dynamic> entryStates, BigInt counter,
          BigInt inc) {
        entryStates[actualEntryId] = <String, dynamic>{
          'objectId': VaultFormat.hexLower(objectId),
          'objectSha256': VaultFormat.hexLower(objectSha),
          'authorDeviceId': VaultFormat.hexLower(s.deviceId),
          'authorIncarnation': VaultU64.encode(inc),
          'authorCounter': VaultU64.encode(counter),
          'deleted': false,
        };
      },
    );
    return actualEntryId;
  }

  /// Lists entries by decrypting ONLY `indexBlock` (lazy decryption).
  List<VaultEntryIndex> listEntries({bool includeDeleted = false}) {
    final s = _requireUnlocked();
    final states = s.manifest['entryStates'] as Map<String, dynamic>;
    final out = <VaultEntryIndex>[];
    for (final entry in states.entries) {
      final entryId = entry.key;
      final meta = entry.value as Map<String, dynamic>;
      final deleted = meta['deleted'] as bool;
      if (deleted && !includeDeleted) continue;
      final objectId = VaultFormat.parseHex(meta['objectId'] as String);
      final objectShaHex = meta['objectSha256'] as String;
      final file = File(
          '${_entriesDir.path}/${VaultFormat.hexLower(objectId)}.${objectShaHex.substring(0, 32)}.enc');
      final raw = file.readAsBytesSync();
      if (VaultFormat.hexLower(sodium.sha256(raw)) != objectShaHex) {
        throw VaultSecurityException('Entry $entryId objectSha256 mismatch');
      }
      final yce = VaultEntryFile.decode(raw);
      final indexMap = _decryptEntryBlock(
        pool: s.pool,
        vaultId: s.vaultId,
        dekEpoch: yce.dekEpoch,
        objectId: yce.objectId,
        blockTag: 'index',
        nonce24: yce.indexNonce,
        cipherAndTag: yce.indexCipherAndTag,
      );
      if (indexMap['entryId'] != entryId) {
        throw VaultSecurityException('indexBlock.entryId mismatch');
      }
      if ((indexMap['deleted'] as bool) != deleted) {
        throw VaultSecurityException(
            'deleted flag mismatch between manifest and indexBlock');
      }
      out.add(VaultEntryIndex(
        entryId: entryId,
        objectId: objectId,
        objectSha256: VaultFormat.parseHex(objectShaHex),
        title: indexMap['title'] as String,
        domain: indexMap['domain'] as String,
        url: indexMap['url'] as String,
        username: indexMap['username'] as String,
        tags: (indexMap['tags'] as List<dynamic>).cast<String>(),
        deleted: indexMap['deleted'] as bool,
      ));
    }
    return out;
  }

  /// Lazily decrypts `secretBlock` for a single entry using the reusable `scratchObjKey`.
  VaultEntrySecret readSecret(String entryId) {
    final s = _requireUnlocked();
    final states = s.manifest['entryStates'] as Map<String, dynamic>;
    final meta = states[entryId] as Map<String, dynamic>?;
    if (meta == null) {
      throw VaultSecurityException('Entry not found: $entryId');
    }
    final objectId = VaultFormat.parseHex(meta['objectId'] as String);
    final objectShaHex = meta['objectSha256'] as String;
    final file = File(
        '${_entriesDir.path}/${VaultFormat.hexLower(objectId)}.${objectShaHex.substring(0, 32)}.enc');
    final raw = file.readAsBytesSync();
    if (VaultFormat.hexLower(sodium.sha256(raw)) != objectShaHex) {
      throw VaultSecurityException('Entry $entryId objectSha256 mismatch');
    }
    final yce = VaultEntryFile.decode(raw);
    final secMap = _decryptEntryBlock(
      pool: s.pool,
      vaultId: s.vaultId,
      dekEpoch: yce.dekEpoch,
      objectId: yce.objectId,
      blockTag: 'secret',
      nonce24: yce.secretNonce,
      cipherAndTag: yce.secretCipherAndTag,
    );
    if (secMap['entryId'] != entryId) {
      throw VaultSecurityException('secretBlock.entryId mismatch');
    }
    final customRaw = secMap['customFields'] as Map<String, dynamic>;
    return VaultEntrySecret(
      entryId: entryId,
      password: secMap['password'] as String,
      totpSecret: secMap['totpSecret'] as String,
      notes: secMap['notes'] as String,
      customFields: customRaw.map((k, v) => MapEntry(k, v as String)),
    );
  }

  /// Cryptographic tombstone erasure: empties ALL sensitive fields.
  void deleteEntry(String entryId) {
    final s = _requireUnlocked();
    final states = s.manifest['entryStates'] as Map<String, dynamic>;
    if (!states.containsKey(entryId)) {
      throw VaultSecurityException('Entry not found: $entryId');
    }
    final objectId = sodium.randomUuidV4();
    final tombBytes = _sealEntryBytes(
      pool: s.pool,
      vaultId: s.vaultId,
      dekEpoch: s.dekEpoch,
      objectId: objectId,
      entryId: entryId,
      title: '',
      domain: '',
      url: '',
      username: '',
      tags: const <String>[],
      deleted: true,
      password: '',
      totpSecret: '',
      notes: '',
      customFields: const <String, String>{},
    );
    final objectSha = sodium.sha256(tombBytes);
    final objFileName =
        '${VaultFormat.hexLower(objectId)}.${VaultFormat.hexLower(Uint8List.sublistView(objectSha, 0, 16))}.enc';

    _commitLocalMutation(
      s: s,
      newEntryFiles: <String, Uint8List>{objFileName: tombBytes},
      updateStates: (Map<String, dynamic> entryStates, BigInt counter,
          BigInt inc) {
        entryStates[entryId] = <String, dynamic>{
          'objectId': VaultFormat.hexLower(objectId),
          'objectSha256': VaultFormat.hexLower(objectSha),
          'authorDeviceId': VaultFormat.hexLower(s.deviceId),
          'authorIncarnation': VaultU64.encode(inc),
          'authorCounter': VaultU64.encode(counter),
          'deleted': true,
        };
      },
    );
  }

  /// Path-1 routine master password change: keeps DEK and paper Recovery Key 100% valid.
  void changePasswordPath1(String newMasterPassword, {int? newMKiB, int? newT}) {
    final s = _requireUnlocked();
    PasswordPolicy.validateNewPassword(newMasterPassword);
    final mKiB = newMKiB ?? s.mKiB;
    final t = newT ?? s.t;
    _validateCalibrationParams(mKiB, t);

    final oldHeader = VaultHeaderFile.decode(
        File('${_headersDir.path}/${s.activeHeaderFile}').readAsBytesSync());
    final newHeaderRev = s.headerRevision + BigInt.one;
    final newMasterSlotRev = s.masterSlotRevision + BigInt.one;
    final newMasterSalt = sodium.randomBytes(16);
    final newMasterNonce = sodium.randomBytes(24);

    final dek = s.pool.copySlot(VaultNativePool.offsetDek);
    try {
      final pwdUtf8 = PasswordPolicy.normalizeToUtf8(newMasterPassword);
      final kek = sodium.argon2id(
        passwordUtf8: pwdUtf8,
        salt16: newMasterSalt,
        mKiB: mKiB,
        t: t,
      );
      pwdUtf8.fillRange(0, pwdUtf8.length, 0);
      final masterAad = VaultFormat.buildMasterSlotAad(
        vaultId16: s.vaultId,
        dekEpoch: s.dekEpoch,
        masterSlotRevision: newMasterSlotRev,
        argon2VersionByte: VaultFormat.argon2Version,
        normVersionByte: PasswordPolicy.normVersion,
        mKiB: mKiB,
        t: t,
        p: VaultFormat.requiredParallelism,
        outLen: VaultFormat.kdfOutLen,
        localSecretFlag: 0x00,
        masterSalt16: newMasterSalt,
        vaultRootPubKey32: s.vaultRootPubKey,
      );
      final wrappedDek = sodium.xchacha20Poly1305Encrypt(
        key32: kek,
        nonce24: newMasterNonce,
        plaintext: dek,
        aad: masterAad,
      );
      sodium.memzeroBytes(kek);

      // Copy recoverySlot untouched!
      final newHeader = VaultHeaderFile(
        vaultId: s.vaultId,
        dekEpoch: s.dekEpoch,
        headerRevision: newHeaderRev,
        vaultRootPubKey: s.vaultRootPubKey,
        masterSlotRevision: newMasterSlotRev,
        mKiB: mKiB,
        t: t,
        masterSalt: newMasterSalt,
        masterNonce: newMasterNonce,
        masterWrappedDek: wrappedDek,
        recoverySlotRevision: oldHeader.recoverySlotRevision,
        recoverySalt: oldHeader.recoverySalt,
        recoveryNonce: oldHeader.recoveryNonce,
        recoveryWrappedDek: oldHeader.recoveryWrappedDek,
      );
      final headerBytes = newHeader.encode();
      final headerFileName = newHeader.canonicalFilename(sodium);
      final headerDigest = sodium.sha256(headerBytes);

      _commitLocalMutation(
        s: s,
        newHeaderFile: (name: headerFileName, bytes: headerBytes),
        newHeaderRevision: newHeaderRev,
        newHeaderDigest: headerDigest,
        newEntryFiles: const <String, Uint8List>{},
        updateStates: (_, __, ___) {},
      );
      s.headerRevision = newHeaderRev;
      s.masterSlotRevision = newMasterSlotRev;
      s.mKiB = mKiB;
      s.t = t;
    } finally {
      sodium.memzeroBytes(dek);
    }
  }

  /// Path-2 emergency DEK rotation (`dekEpoch += 1`), re-encrypting all live entries.
  /// Either re-wraps using existing paper Recovery Key, or generates a new one.
  Uint8List rotateDekPath2({
    required String newMasterPassword,
    Uint8List? existingRecoveryKey32,
    bool forceNewRecoveryKey = false,
  }) {
    final s = _requireUnlocked();
    PasswordPolicy.validateNewPassword(newMasterPassword);
    if (!forceNewRecoveryKey && existingRecoveryKey32 == null) {
      throw ArgumentError(
          'Provide existingRecoveryKey32 or set forceNewRecoveryKey=true');
    }

    // Read all existing entries in plaintext before switching DEK.
    final oldIndices = listEntries(includeDeleted: true);
    final oldSecrets = <String, VaultEntrySecret>{};
    for (final idx in oldIndices) {
      if (!idx.deleted) {
        oldSecrets[idx.entryId] = readSecret(idx.entryId);
      }
    }

    final newDek = sodium.randomBytes(32);
    final newEpoch = s.dekEpoch + 1;
    final newHeaderRev = s.headerRevision + BigInt.one;
    final newMasterSlotRev = s.masterSlotRevision + BigInt.one;
    final newRecoverySlotRev = s.recoverySlotRevision + BigInt.one;

    final recoveryKey =
        forceNewRecoveryKey ? sodium.randomBytes(32) : existingRecoveryKey32!;
    final rootKp = _deriveVaultRootKeypair(recoveryKey, s.vaultId);
    sodium.memzeroBytes(rootKp.secretKey64);

    final newHeader = _sealHeader(
      vaultId: s.vaultId,
      dekEpoch: newEpoch,
      headerRevision: newHeaderRev,
      vaultRootPubKey: rootKp.publicKey32,
      masterSlotRevision: newMasterSlotRev,
      mKiB: s.mKiB,
      t: s.t,
      masterSalt: sodium.randomBytes(16),
      masterPassword: newMasterPassword,
      recoverySlotRevision: newRecoverySlotRev,
      recoverySalt: sodium.randomBytes(16),
      recoveryKey: recoveryKey,
      dek: newDek,
    );
    final headerBytes = newHeader.encode();
    final headerFileName = newHeader.canonicalFilename(sodium);
    final headerDigest = sodium.sha256(headerBytes);

    final newPool = VaultNativePool.allocate(sodium);
    newPool.writeSlot(VaultNativePool.offsetDek, newDek);
    _deriveEpochKeysIntoPool(newPool, s.vaultId, newEpoch);
    sodium.memzeroBytes(newDek);

    final newEntryFiles = <String, Uint8List>{};
    final newEntryStates = <String, dynamic>{};

    final macKey = protector.unprotect(_watermarkKeyFile.readAsBytesSync());
    final reserve = VaultCounterReserveFile.decodeAndVerify(
        sodium, macKey, _counterReserveFile.readAsBytesSync());
    final nextCounter = reserve.reservedCounter + BigInt.one;
    _writeCounterReserve(macKey, s.vaultId, reserve.selfIncarnation, nextCounter);

    for (final idx in oldIndices) {
      final objId = sodium.randomUuidV4();
      final sec = oldSecrets[idx.entryId];
      final entryBytes = _sealEntryBytes(
        pool: newPool,
        vaultId: s.vaultId,
        dekEpoch: newEpoch,
        objectId: objId,
        entryId: idx.entryId,
        title: idx.deleted ? '' : idx.title,
        domain: idx.deleted ? '' : idx.domain,
        url: idx.deleted ? '' : idx.url,
        username: idx.deleted ? '' : idx.username,
        tags: idx.deleted ? const <String>[] : idx.tags,
        deleted: idx.deleted,
        password: sec?.password ?? '',
        totpSecret: sec?.totpSecret ?? '',
        notes: sec?.notes ?? '',
        customFields: sec?.customFields ?? const <String, String>{},
      );
      final objSha = sodium.sha256(entryBytes);
      final fileName =
          '${VaultFormat.hexLower(objId)}.${VaultFormat.hexLower(Uint8List.sublistView(objSha, 0, 16))}.enc';
      newEntryFiles[fileName] = entryBytes;
      newEntryStates[idx.entryId] = <String, dynamic>{
        'objectId': VaultFormat.hexLower(objId),
        'objectSha256': VaultFormat.hexLower(objSha),
        'authorDeviceId': VaultFormat.hexLower(s.deviceId),
        'authorIncarnation': VaultU64.encode(reserve.selfIncarnation),
        'authorCounter': VaultU64.encode(nextCounter),
        'deleted': idx.deleted,
      };
    }

    final newManifestMap = Map<String, dynamic>.from(s.manifest);
    newManifestMap['dekEpoch'] = newEpoch;
    newManifestMap['headerRevision'] = VaultU64.encode(newHeaderRev);
    newManifestMap['expectedHeaderDigest'] = VaultFormat.hexLower(headerDigest);
    newManifestMap['vaultRootPubKey'] =
        VaultFormat.hexLower(rootKp.publicKey32);
    newManifestMap['parentManifestHashes'] = s.headManifestHashes
        .map((h) => VaultFormat.hexLower(h))
        .toList();
    newManifestMap['entryStates'] = newEntryStates;
    final vec = Map<String, dynamic>.from(
        s.manifest['deviceSeqVector'] as Map<String, dynamic>);
    vec[VaultFormat.hexLower(s.deviceId)] = <String, String>{
      'incarnation': VaultU64.encode(reserve.selfIncarnation),
      'counter': VaultU64.encode(nextCounter),
    };
    newManifestMap['deviceSeqVector'] = vec;

    final newManifestFile = _sealManifest(
      pool: newPool,
      vaultId: s.vaultId,
      dekEpoch: newEpoch,
      headerRevision: newHeaderRev,
      writerDeviceId: s.deviceId,
      writerIncarnation: reserve.selfIncarnation,
      writerCounter: nextCounter,
      sigKind: VaultManifestFile.sigKindNormal,
      signerSecretKey64: s.deviceSecretKey,
      manifestJson: newManifestMap,
    );
    final newManifestBytes = newManifestFile.encode();
    final newManifestHash = newManifestFile.computeManifestHash(sodium);
    final newManifestFileName =
        'manifest.${VaultFormat.hexLower(Uint8List.sublistView(newManifestHash, 0, 16))}.enc';

    for (final e in newEntryFiles.entries) {
      AtomicFs.writeBytesAtomic(File('${_entriesDir.path}/${e.key}'), e.value);
    }
    AtomicFs.writeBytesAtomic(
        File('${_headersDir.path}/$headerFileName'), headerBytes);
    AtomicFs.writeBytesAtomic(
        File('${_manifestsDir.path}/$newManifestFileName'), newManifestBytes);

    AtomicFs.writeBytesAtomic(
      _headFile,
      VaultHeadFile(
        vaultId: s.vaultId,
        dekEpoch: newEpoch,
        activeHeaderFile: headerFileName,
        headManifestHashes: <Uint8List>[newManifestHash],
      ).encode(sodium, macKey),
    );
    AtomicFs.writeBytesAtomic(
      _watermarkFile,
      VaultWatermarkFile(
        vaultId: s.vaultId,
        maxDekEpoch: newEpoch,
        minHeaderRevision: newHeaderRev,
        selfIncarnation: reserve.selfIncarnation,
        selfLastCommittedCounter: nextCounter,
        flags: 0,
        lastHeadHashes: <Uint8List>[newManifestHash],
      ).encode(sodium, macKey),
    );
    sodium.memzeroBytes(macKey);

    // Purge old-epoch local backups on Path-2.
    if (_backupsDir.existsSync()) {
      for (final f in _backupsDir.listSync()) {
        if (f is File) f.deleteSync();
      }
    }

    s.pool.dispose();
    _session = _UnlockedSession(
      pool: newPool,
      vaultId: s.vaultId,
      dekEpoch: newEpoch,
      headerRevision: newHeaderRev,
      masterSlotRevision: newMasterSlotRev,
      recoverySlotRevision: newRecoverySlotRev,
      mKiB: s.mKiB,
      t: s.t,
      vaultRootPubKey: rootKp.publicKey32,
      deviceId: s.deviceId,
      devicePubKey: s.devicePubKey,
      deviceSecretKey: s.deviceSecretKey,
      manifest: newManifestMap,
      activeHeaderFile: headerFileName,
      headManifestHashes: <Uint8List>[newManifestHash],
    );
    return Uint8List.fromList(recoveryKey);
  }

  /// Exports a minimal self-contained `YCV1` cold archive:
  /// strictly 1 active `YCH2` + 1 active `YCM2` + currently referenced `YCE2` objects.
  Uint8List exportColdArchive() {
    final s = _requireUnlocked();
    final files = <String, Uint8List>{};

    final activeHeaderFile = File('${_headersDir.path}/${s.activeHeaderFile}');
    files['headers/${s.activeHeaderFile}'] = activeHeaderFile.readAsBytesSync();

    final headHashHex =
        VaultFormat.hexLower(Uint8List.sublistView(s.headManifestHashes.first, 0, 16));
    final manName = 'manifest.$headHashHex.enc';
    files['manifests/$manName'] =
        File('${_manifestsDir.path}/$manName').readAsBytesSync();

    final states = s.manifest['entryStates'] as Map<String, dynamic>;
    for (final val in states.values) {
      final meta = val as Map<String, dynamic>;
      final objId = meta['objectId'] as String;
      final objSha = meta['objectSha256'] as String;
      final objName = '$objId.${objSha.substring(0, 32)}.enc';
      files['entries/$objName'] =
          File('${_entriesDir.path}/$objName').readAsBytesSync();
    }
    return VaultColdArchive.encode(sodium, files);
  }

  /// Authorizes a new device (`sigKind = 0x02`) after local `masterPassword` re-authentication.
  VaultManifestFile authorizeNewDevice({
    required String masterPassword,
    required Uint8List newDeviceId16,
    required Uint8List newDevicePubKey32,
    required String newDeviceName,
  }) {
    final s = _requireUnlocked();
    if (newDeviceId16.length != 16 || newDevicePubKey32.length != 32) {
      throw ArgumentError('Invalid deviceId or publicKey length');
    }
    // Pure local re-auth: verify masterPassword unwraps active masterSlot to matching DEK.
    final activeHdr = VaultHeaderFile.decode(
        File('${_headersDir.path}/${s.activeHeaderFile}').readAsBytesSync());
    final reauthPool = VaultNativePool.allocate(sodium);
    try {
      _unwrapMasterSlotIntoPool(reauthPool, activeHdr, masterPassword);
      final reauthDek = reauthPool.copySlot(VaultNativePool.offsetDek);
      final sessionDek = s.pool.copySlot(VaultNativePool.offsetDek);
      final ok = sodium.constantTimeEquals(reauthDek, sessionDek);
      sodium.memzeroBytes(reauthDek);
      sodium.memzeroBytes(sessionDek);
      if (!ok) {
        throw VaultSecurityException('Master password re-auth DEK mismatch');
      }
    } finally {
      reauthPool.dispose();
    }

    final macKey = protector.unprotect(_watermarkKeyFile.readAsBytesSync());
    try {
      final reserve = VaultCounterReserveFile.decodeAndVerify(
          sodium, macKey, _counterReserveFile.readAsBytesSync());
      final nextCounter = reserve.reservedCounter + BigInt.one;
      _writeCounterReserve(
          macKey, s.vaultId, reserve.selfIncarnation, nextCounter);

      final nextMap =
          jsonDecode(jsonEncode(s.manifest)) as Map<String, dynamic>;
      nextMap['parentManifestHashes'] = s.headManifestHashes
          .map((h) => VaultFormat.hexLower(h))
          .toList();
      final authList = (nextMap['authorizedDevices'] as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map<String, dynamic>))
          .toList();
      final newDevHex = VaultFormat.hexLower(newDeviceId16);
      final newPubHex = VaultFormat.hexLower(newDevicePubKey32);
      for (final existing in authList) {
        if (existing['deviceId'] == newDevHex &&
            existing['ed25519PubKey'] != newPubHex) {
          throw VaultSecurityException(
              'Conflicting public key for existing deviceId $newDevHex');
        }
      }
      if (!authList.any((d) => d['deviceId'] == newDevHex)) {
        authList.add(<String, dynamic>{
          'deviceId': newDevHex,
          'ed25519PubKey': newPubHex,
          'name': newDeviceName,
          'addedEpoch': s.dekEpoch,
        });
      }
      nextMap['authorizedDevices'] = authList;
      final vec = nextMap['deviceSeqVector'] as Map<String, dynamic>;
      vec[VaultFormat.hexLower(s.deviceId)] = <String, String>{
        'incarnation': VaultU64.encode(reserve.selfIncarnation),
        'counter': VaultU64.encode(nextCounter),
      };

      final mf = _sealManifest(
        pool: s.pool,
        vaultId: s.vaultId,
        dekEpoch: s.dekEpoch,
        headerRevision: s.headerRevision,
        writerDeviceId: s.deviceId,
        writerIncarnation: reserve.selfIncarnation,
        writerCounter: nextCounter,
        sigKind: VaultManifestFile.sigKindAuthChange,
        signerSecretKey64: s.deviceSecretKey,
        manifestJson: nextMap,
      );
      final mfBytes = mf.encode();
      final mfHash = mf.computeManifestHash(sodium);
      final mfName =
          'manifest.${VaultFormat.hexLower(Uint8List.sublistView(mfHash, 0, 16))}.enc';
      AtomicFs.writeBytesAtomic(
          File('${_manifestsDir.path}/$mfName'), mfBytes);
      AtomicFs.writeBytesAtomic(
        _headFile,
        VaultHeadFile(
          vaultId: s.vaultId,
          dekEpoch: s.dekEpoch,
          activeHeaderFile: s.activeHeaderFile,
          headManifestHashes: <Uint8List>[mfHash],
        ).encode(sodium, macKey),
      );
      AtomicFs.writeBytesAtomic(
        _watermarkFile,
        VaultWatermarkFile(
          vaultId: s.vaultId,
          maxDekEpoch: s.dekEpoch,
          minHeaderRevision: s.headerRevision,
          selfIncarnation: reserve.selfIncarnation,
          selfLastCommittedCounter: nextCounter,
          flags: 0,
          lastHeadHashes: <Uint8List>[mfHash],
        ).encode(sodium, macKey),
      );
      s.manifest = nextMap;
      s.headManifestHashes = <Uint8List>[mfHash];
      return mf;
    } finally {
      sodium.memzeroBytes(macKey);
    }
  }

  /// Imports a `YCV1` archive onto a brand-new device and runs Cold-Recovery Re-anchor
  /// (`0x03` Root-signed if `recoveryKey32` is provided, or `0x04` password-only).
  ({VaultManifestFile manifest, Uint8List activeRecoveryKey32, bool recoveryKeyRotated})
      importColdArchiveAndReanchor({
    required Uint8List ycv1Bytes,
    String? masterPassword,
    Uint8List? recoveryKey32,
    String? newMasterPassword,
    bool allowOverwriteExisting = false,
    String newDeviceName = 'RecoveredDevice',
  }) {
    if (_session != null) {
      throw StateError('Lock current session before cold import');
    }
    if (!allowOverwriteExisting &&
        (_headFile.existsSync() ||
            (_headersDir.existsSync() &&
                _headersDir.listSync().isNotEmpty))) {
      throw VaultSecurityException(
          'Existing vault present; set allowOverwriteExisting=true to replace');
    }
    if (masterPassword == null && recoveryKey32 == null) {
      throw ArgumentError('Provide masterPassword or recoveryKey32');
    }
    if (recoveryKey32 != null &&
        masterPassword == null &&
        newMasterPassword == null) {
      throw ArgumentError(
          'newMasterPassword is required when cold-restoring via recoveryKey32 alone');
    }
    if (newMasterPassword != null) {
      PasswordPolicy.validateNewPassword(newMasterPassword);
    }

    // Decode & validate minimal YCV1 snapshot (strictly 1 header + 1 manifest).
    final files = VaultColdArchive.decode(sodium, ycv1Bytes);
    final headerEntries = files.entries
        .where((e) => e.key.startsWith('headers/'))
        .toList();
    final manifestEntries = files.entries
        .where((e) => e.key.startsWith('manifests/'))
        .toList();
    if (headerEntries.length != 1 || manifestEntries.length != 1) {
      throw VaultFormatException(
          'YCV1 must contain exactly 1 active header and 1 active manifest');
    }
    final oldHeaderEntry = headerEntries.single;
    final oldHeader = VaultHeaderFile.decode(oldHeaderEntry.value);
    if ('headers/${oldHeader.canonicalFilename(sodium)}' != oldHeaderEntry.key) {
      throw VaultSecurityException('YCV1 header filename hash mismatch');
    }
    final oldHeaderDigest =
        VaultFormat.hexLower(sodium.sha256(oldHeaderEntry.value));

    final oldPool = VaultNativePool.allocate(sodium);
    try {
      if (recoveryKey32 != null) {
        _unwrapRecoverySlotIntoPool(oldPool, oldHeader, recoveryKey32);
      } else {
        _unwrapMasterSlotIntoPool(oldPool, oldHeader, masterPassword!);
      }
      final dekOld = oldPool.copySlot(VaultNativePool.offsetDek);
      _deriveEpochKeysIntoPool(oldPool, oldHeader.vaultId, oldHeader.dekEpoch);

      final manEntry = manifestEntries.single;
      final latestMan = VaultManifestFile.decode(manEntry.value);
      final latestManHash = latestMan.computeManifestHash(sodium);
      final expectedManName =
          'manifests/manifest.${VaultFormat.hexLower(Uint8List.sublistView(latestManHash, 0, 16))}.enc';
      if (manEntry.key != expectedManName) {
        throw VaultSecurityException('YCV1 manifest filename hash mismatch');
      }
      if (!sodium.constantTimeEquals(latestMan.vaultId, oldHeader.vaultId) ||
          latestMan.dekEpoch != oldHeader.dekEpoch ||
          latestMan.headerRevision != oldHeader.headerRevision) {
        throw VaultSecurityException('YCV1 manifest/header metadata mismatch');
      }
      final latestManJson = _decryptManifest(oldPool, latestMan);
      if (latestManJson['expectedHeaderDigest'] != oldHeaderDigest) {
        throw VaultSecurityException(
            'YCV1 expectedHeaderDigest mismatch');
      }
      // Verify manifest Ed25519 signature inside YCV1.
      final writerHex = VaultFormat.hexLower(latestMan.writerDeviceId);
      final authList = latestManJson['authorizedDevices'] as List<dynamic>;
      String? writerPubHex;
      for (final item in authList) {
        final d = item as Map<String, dynamic>;
        if (d['deviceId'] == writerHex) {
          writerPubHex = d['ed25519PubKey'] as String;
          break;
        }
      }
      final sigInput = VaultFormat.buildManifestSignatureInput(
        sigKind: latestMan.sigKind,
        vaultId16: latestMan.vaultId,
        dekEpoch: latestMan.dekEpoch,
        manifestHash32: latestManHash,
      );
      final signerPub = latestMan.sigKind == VaultManifestFile.sigKindReanchorRoot
          ? oldHeader.vaultRootPubKey
          : VaultFormat.parseHex(writerPubHex ?? '');
      if (!sodium.ed25519VerifyDetached(
          latestMan.ed25519Sig, sigInput, signerPub)) {
        throw VaultSecurityException('YCV1 manifest Ed25519 signature invalid');
      }

      // Generate new device identity & rotate to dekEpoch + 1 (Re-anchor) in memory first.
      final newDeviceId = sodium.randomUuidV4();
      final newDeviceSeed = sodium.randomBytes(32);
      final newDeviceKp = sodium.ed25519KeypairFromSeed(newDeviceSeed);
      final macKey = sodium.randomBytes(32);

      final newEpoch = oldHeader.dekEpoch + 1;
      final newHeaderRev = oldHeader.headerRevision + BigInt.one;
      final newInc = _nextIncarnation(BigInt.zero);
      final newCounter = BigInt.one;

      final newDek = sodium.randomBytes(32);
      final effectivePassword = newMasterPassword ?? masterPassword!;
      final recoveryRotated = recoveryKey32 == null;
      final effectiveRecoveryKey =
          recoveryKey32 ?? sodium.randomBytes(32);
      final newRootKp =
          _deriveVaultRootKeypair(effectiveRecoveryKey, oldHeader.vaultId);
      sodium.memzeroBytes(newRootKp.secretKey64);

      final newHeader = _sealHeader(
        vaultId: oldHeader.vaultId,
        dekEpoch: newEpoch,
        headerRevision: newHeaderRev,
        vaultRootPubKey: newRootKp.publicKey32,
        masterSlotRevision: oldHeader.masterSlotRevision + BigInt.one,
        mKiB: oldHeader.mKiB,
        t: oldHeader.t,
        masterSalt: sodium.randomBytes(16),
        masterPassword: effectivePassword,
        recoverySlotRevision: oldHeader.recoverySlotRevision + BigInt.one,
        recoverySalt: sodium.randomBytes(16),
        recoveryKey: effectiveRecoveryKey,
        dek: newDek,
      );
      final newHeaderBytes = newHeader.encode();
      final newHeaderName = newHeader.canonicalFilename(sodium);
      final newHeaderDigest = sodium.sha256(newHeaderBytes);

      final newPool = VaultNativePool.allocate(sodium);
      newPool.writeSlot(VaultNativePool.offsetDek, newDek);
      _deriveEpochKeysIntoPool(newPool, oldHeader.vaultId, newEpoch);
      sodium.memzeroBytes(newDek);

      // Re-encrypt entries into new epoch.
      final newEntryFiles = <String, Uint8List>{};
      final newEntryStates = <String, dynamic>{};
      final oldStates = latestManJson['entryStates'] as Map<String, dynamic>;
      for (final e in oldStates.entries) {
        final meta = e.value as Map<String, dynamic>;
        final oldObjId = meta['objectId'] as String;
        final oldObjSha = meta['objectSha256'] as String;
        final oldObjBytes =
            files['entries/$oldObjId.${oldObjSha.substring(0, 32)}.enc'];
        if (oldObjBytes == null ||
            VaultFormat.hexLower(sodium.sha256(oldObjBytes)) != oldObjSha) {
          throw VaultSecurityException('YCV1 entry ${e.key} missing or hash mismatch');
        }
        final oldYce = VaultEntryFile.decode(oldObjBytes);
        final idxMap = _decryptEntryBlock(
          pool: oldPool,
          vaultId: oldHeader.vaultId,
          dekEpoch: oldHeader.dekEpoch,
          objectId: oldYce.objectId,
          blockTag: 'index',
          nonce24: oldYce.indexNonce,
          cipherAndTag: oldYce.indexCipherAndTag,
        );
        final secMap = _decryptEntryBlock(
          pool: oldPool,
          vaultId: oldHeader.vaultId,
          dekEpoch: oldHeader.dekEpoch,
          objectId: oldYce.objectId,
          blockTag: 'secret',
          nonce24: oldYce.secretNonce,
          cipherAndTag: oldYce.secretCipherAndTag,
        );
        if (idxMap['entryId'] != e.key || secMap['entryId'] != e.key) {
          throw VaultSecurityException('YCV1 entryId mismatch for ${e.key}');
        }
        if ((idxMap['deleted'] as bool) != (meta['deleted'] as bool)) {
          throw VaultSecurityException('YCV1 deleted flag mismatch for ${e.key}');
        }
        final newObjId = sodium.randomUuidV4();
        final customRaw = secMap['customFields'] as Map<String, dynamic>;
        final newObjBytes = _sealEntryBytes(
          pool: newPool,
          vaultId: oldHeader.vaultId,
          dekEpoch: newEpoch,
          objectId: newObjId,
          entryId: e.key,
          title: idxMap['title'] as String,
          domain: idxMap['domain'] as String,
          url: idxMap['url'] as String,
          username: idxMap['username'] as String,
          tags: (idxMap['tags'] as List<dynamic>).cast<String>(),
          deleted: idxMap['deleted'] as bool,
          password: secMap['password'] as String,
          totpSecret: secMap['totpSecret'] as String,
          notes: secMap['notes'] as String,
          customFields: customRaw.map((k, v) => MapEntry(k, v as String)),
        );
        final newObjSha = sodium.sha256(newObjBytes);
        final fname =
            '${VaultFormat.hexLower(newObjId)}.${VaultFormat.hexLower(Uint8List.sublistView(newObjSha, 0, 16))}.enc';
        newEntryFiles[fname] = newObjBytes;
        newEntryStates[e.key] = <String, dynamic>{
          'objectId': VaultFormat.hexLower(newObjId),
          'objectSha256': VaultFormat.hexLower(newObjSha),
          'authorDeviceId': VaultFormat.hexLower(newDeviceId),
          'authorIncarnation': VaultU64.encode(newInc),
          'authorCounter': VaultU64.encode(newCounter),
          'deleted': idxMap['deleted'] as bool,
        };
      }

      final reanchorManifestMap = <String, dynamic>{
        'formatVersion': VaultFormat.formatVersion,
        'vaultId': VaultFormat.hexLower(oldHeader.vaultId),
        'dekEpoch': newEpoch,
        'headerRevision': VaultU64.encode(newHeaderRev),
        'expectedHeaderDigest': VaultFormat.hexLower(newHeaderDigest),
        'vaultRootPubKey': VaultFormat.hexLower(newRootKp.publicKey32),
        'parentManifestHashes': <String>[VaultFormat.hexLower(latestManHash)],
        'isReanchor': true,
        'reanchorParentHash': VaultFormat.hexLower(latestManHash),
        'deviceSeqVector': <String, dynamic>{
          VaultFormat.hexLower(newDeviceId): <String, String>{
            'incarnation': VaultU64.encode(newInc),
            'counter': VaultU64.encode(newCounter),
          },
        },
        'authorizedDevices': <Map<String, dynamic>>[
          <String, dynamic>{
            'deviceId': VaultFormat.hexLower(newDeviceId),
            'ed25519PubKey': VaultFormat.hexLower(newDeviceKp.publicKey32),
            'name': newDeviceName,
            'addedEpoch': newEpoch,
          },
        ],
        'revokedDevices': <Map<String, dynamic>>[],
        'entryStates': newEntryStates,
      };

      final isRoot = recoveryKey32 != null;
      late VaultManifestFile reanchorManifest;
      if (isRoot) {
        final rootKp =
            _deriveVaultRootKeypair(recoveryKey32, oldHeader.vaultId);
        reanchorManifest = _sealManifest(
          pool: newPool,
          vaultId: oldHeader.vaultId,
          dekEpoch: newEpoch,
          headerRevision: newHeaderRev,
          writerDeviceId: newDeviceId,
          writerIncarnation: newInc,
          writerCounter: newCounter,
          sigKind: VaultManifestFile.sigKindReanchorRoot,
          signerSecretKey64: rootKp.secretKey64,
          manifestJson: reanchorManifestMap,
        );
        sodium.memzeroBytes(rootKp.secretKey64);
      } else {
        reanchorManifest = _sealManifest(
          pool: newPool,
          vaultId: oldHeader.vaultId,
          dekEpoch: newEpoch,
          headerRevision: newHeaderRev,
          writerDeviceId: newDeviceId,
          writerIncarnation: newInc,
          writerCounter: newCounter,
          sigKind: VaultManifestFile.sigKindReanchorPwd,
          signerSecretKey64: newDeviceKp.secretKey64,
          manifestJson: reanchorManifestMap,
          newDevicePubKey32: newDeviceKp.publicKey32,
          dekOld32: dekOld,
        );
      }
      sodium.memzeroBytes(dekOld);

      final manBytes = reanchorManifest.encode();
      final manHash = reanchorManifest.computeManifestHash(sodium);
      final manName =
          'manifest.${VaultFormat.hexLower(Uint8List.sublistView(manHash, 0, 16))}.enc';

      // Commit local keys & vault_store only after full verification + re-encryption succeed.
      AtomicFs.writeBytesAtomic(_watermarkKeyFile, protector.protect(macKey));
      if (_backoffFile.existsSync()) _backoffFile.deleteSync();
      AtomicFs.writeBytesAtomic(
          _deviceIdentityFile,
          protector.protect(
              Uint8List.fromList(<int>[...newDeviceId, ...newDeviceSeed])));
      sodium.memzeroBytes(newDeviceSeed);
      _writeCounterReserve(macKey, oldHeader.vaultId, newInc, newCounter);

      for (final e in newEntryFiles.entries) {
        AtomicFs.writeBytesAtomic(
            File('${_entriesDir.path}/${e.key}'), e.value);
      }
      AtomicFs.writeBytesAtomic(
          File('${_headersDir.path}/$newHeaderName'), newHeaderBytes);
      AtomicFs.writeBytesAtomic(
          File('${_manifestsDir.path}/$manName'), manBytes);

      AtomicFs.writeBytesAtomic(
        _headFile,
        VaultHeadFile(
          vaultId: oldHeader.vaultId,
          dekEpoch: newEpoch,
          activeHeaderFile: newHeaderName,
          headManifestHashes: <Uint8List>[manHash],
        ).encode(sodium, macKey),
      );
      AtomicFs.writeBytesAtomic(
        _watermarkFile,
        VaultWatermarkFile(
          vaultId: oldHeader.vaultId,
          maxDekEpoch: newEpoch,
          minHeaderRevision: newHeaderRev,
          selfIncarnation: newInc,
          selfLastCommittedCounter: newCounter,
          flags: 0,
          lastHeadHashes: <Uint8List>[manHash],
        ).encode(sodium, macKey),
      );
      sodium.memzeroBytes(macKey);

      _session = _UnlockedSession(
        pool: newPool,
        vaultId: oldHeader.vaultId,
        dekEpoch: newEpoch,
        headerRevision: newHeaderRev,
        masterSlotRevision: newHeader.masterSlotRevision,
        recoverySlotRevision: newHeader.recoverySlotRevision,
        mKiB: newHeader.mKiB,
        t: newHeader.t,
        vaultRootPubKey: newHeader.vaultRootPubKey,
        deviceId: newDeviceId,
        devicePubKey: newDeviceKp.publicKey32,
        deviceSecretKey: newDeviceKp.secretKey64,
        manifest: reanchorManifestMap,
        activeHeaderFile: newHeaderName,
        headManifestHashes: <Uint8List>[manHash],
      );
      return (
        manifest: reanchorManifest,
        activeRecoveryKey32: Uint8List.fromList(effectiveRecoveryKey),
        recoveryKeyRotated: recoveryRotated,
      );
    } finally {
      oldPool.dispose();
    }
  }

  /// Verifies an incoming `0x03` or `0x04` re-anchor manifest on a surviving device
  /// that ONLY holds `dekOld` (proving RFC v2.4 Bug 1 closure!).
  static bool verifyExternalReanchorManifest({
    required SodiumFfi sodium,
    required Uint8List rawManifestBytes,
    required Uint8List vaultRootPubKey32,
    required Uint8List dekOld32,
  }) {
    final mf = VaultManifestFile.decode(rawManifestBytes);
    final manHash = mf.computeManifestHash(sodium);
    final sigInput = VaultFormat.buildManifestSignatureInput(
      sigKind: mf.sigKind,
      vaultId16: mf.vaultId,
      dekEpoch: mf.dekEpoch,
      manifestHash32: manHash,
    );
    if (mf.sigKind == VaultManifestFile.sigKindReanchorRoot) {
      return sodium.ed25519VerifyDetached(
          mf.ed25519Sig, sigInput, vaultRootPubKey32);
    }
    if (mf.sigKind == VaultManifestFile.sigKindReanchorPwd) {
      final newPub = mf.newDeviceEd25519PubKey!;
      final mac = mf.reanchorProofMac!;
      final proofKey = sodium.hkdfSha256(
        ikm: dekOld32,
        salt: mf.vaultId,
        info: Uint8List.fromList(utf8.encode('yc-vault/v2/reanchor-proof')),
      );
      final macOk =
          sodium.hmacSha256Verify(proofKey, mf.buildPreProofBytes(), mac);
      sodium.memzeroBytes(proofKey);
      if (!macOk) return false;
      return sodium.ed25519VerifyDetached(mf.ed25519Sig, sigInput, newPub);
    }
    return false;
  }

  String computeVaultAnchor() {
    final s = _requireUnlocked();
    return RecoveryKeyCodec.formatVaultAnchor(
      dekEpoch: s.dekEpoch,
      headerRevision: s.headerRevision.toInt(),
      manifestHash32: s.headManifestHashes.first,
    );
  }

  // --- Internal helpers ---

  _UnlockedSession _requireUnlocked() {
    final s = _session;
    if (s == null) {
      throw VaultSecurityException('Vault is locked');
    }
    return s;
  }

  void _validateCalibrationParams(int mKiB, int t) {
    if (mKiB < VaultFormat.minMemoryKiB || mKiB > VaultFormat.maxMemoryKiB) {
      throw VaultFormatException('mKiB=$mKiB out of allowed range');
    }
    if (t < VaultFormat.minIterations || t > VaultFormat.maxIterations) {
      throw VaultFormatException('t=$t out of allowed range');
    }
  }

  ({Uint8List publicKey32, Uint8List secretKey64}) _deriveVaultRootKeypair(
      Uint8List recoveryKey32, Uint8List vaultId16) {
    final seed = sodium.hkdfSha256(
      ikm: recoveryKey32,
      salt: vaultId16,
      info: Uint8List.fromList(utf8.encode('yc-vault/v2/root-ed25519-seed')),
    );
    try {
      return sodium.ed25519KeypairFromSeed(seed);
    } finally {
      sodium.memzeroBytes(seed);
    }
  }

  VaultHeaderFile _sealHeader({
    required Uint8List vaultId,
    required int dekEpoch,
    required BigInt headerRevision,
    required Uint8List vaultRootPubKey,
    required BigInt masterSlotRevision,
    required int mKiB,
    required int t,
    required Uint8List masterSalt,
    required String masterPassword,
    required BigInt recoverySlotRevision,
    required Uint8List recoverySalt,
    required Uint8List recoveryKey,
    required Uint8List dek,
  }) {
    final masterNonce = sodium.randomBytes(24);
    final recoveryNonce = sodium.randomBytes(24);

    final pwdUtf8 = PasswordPolicy.normalizeToUtf8(masterPassword);
    final masterKek = sodium.argon2id(
      passwordUtf8: pwdUtf8,
      salt16: masterSalt,
      mKiB: mKiB,
      t: t,
    );
    pwdUtf8.fillRange(0, pwdUtf8.length, 0);

    final masterAad = VaultFormat.buildMasterSlotAad(
      vaultId16: vaultId,
      dekEpoch: dekEpoch,
      masterSlotRevision: masterSlotRevision,
      argon2VersionByte: VaultFormat.argon2Version,
      normVersionByte: PasswordPolicy.normVersion,
      mKiB: mKiB,
      t: t,
      p: VaultFormat.requiredParallelism,
      outLen: VaultFormat.kdfOutLen,
      localSecretFlag: 0x00,
      masterSalt16: masterSalt,
      vaultRootPubKey32: vaultRootPubKey,
    );
    final masterWrapped = sodium.xchacha20Poly1305Encrypt(
      key32: masterKek,
      nonce24: masterNonce,
      plaintext: dek,
      aad: masterAad,
    );
    sodium.memzeroBytes(masterKek);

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
    final recoveryAad = VaultFormat.buildRecoverySlotAad(
      vaultId16: vaultId,
      dekEpoch: dekEpoch,
      recoverySlotRevision: recoverySlotRevision,
      recoverySalt16: recoverySalt,
      vaultRootPubKey32: vaultRootPubKey,
    );
    final recoveryWrapped = sodium.xchacha20Poly1305Encrypt(
      key32: recoveryKek,
      nonce24: recoveryNonce,
      plaintext: dek,
      aad: recoveryAad,
    );
    sodium.memzeroBytes(recoveryKek);

    return VaultHeaderFile(
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      headerRevision: headerRevision,
      vaultRootPubKey: vaultRootPubKey,
      masterSlotRevision: masterSlotRevision,
      mKiB: mKiB,
      t: t,
      masterSalt: masterSalt,
      masterNonce: masterNonce,
      masterWrappedDek: masterWrapped,
      recoverySlotRevision: recoverySlotRevision,
      recoverySalt: recoverySalt,
      recoveryNonce: recoveryNonce,
      recoveryWrappedDek: recoveryWrapped,
    );
  }

  void _unwrapMasterSlotIntoPool(
      VaultNativePool pool, VaultHeaderFile header, String masterPassword) {
    final pwdUtf8 = PasswordPolicy.normalizeToUtf8(masterPassword);
    try {
      sodium.argon2idInto(
        passwordUtf8: pwdUtf8,
        salt16: header.masterSalt,
        mKiB: header.mKiB,
        t: header.t,
        outPtr: pool.scratchKekPtr,
      );
    } finally {
      pwdUtf8.fillRange(0, pwdUtf8.length, 0);
    }
    final aad = VaultFormat.buildMasterSlotAad(
      vaultId16: header.vaultId,
      dekEpoch: header.dekEpoch,
      masterSlotRevision: header.masterSlotRevision,
      argon2VersionByte: header.argon2Version,
      normVersionByte: header.normVersion,
      mKiB: header.mKiB,
      t: header.t,
      p: header.p,
      outLen: header.outLen,
      localSecretFlag: header.localSecretFlag,
      masterSalt16: header.masterSalt,
      vaultRootPubKey32: header.vaultRootPubKey,
    );
    final dek = sodium.xchacha20Poly1305DecryptWithKeyPtr(
      keyPtr: pool.scratchKekPtr,
      nonce24: header.masterNonce,
      ciphertextAndTag: header.masterWrappedDek,
      aad: aad,
    );
    pool.wipeSlot(VaultNativePool.offsetScratchKek);
    pool.writeSlot(VaultNativePool.offsetDek, dek);
    sodium.memzeroBytes(dek);
  }

  void _unwrapRecoverySlotIntoPool(
      VaultNativePool pool, VaultHeaderFile header, Uint8List recoveryKey32) {
    final info = (VaultByteWriter()
          ..writeAscii('yc-vault/v2/recover-wrap/')
          ..writeBytes(header.vaultId)
          ..writeU32(header.dekEpoch))
        .toBytes();
    final recoveryKek = sodium.hkdfSha256(
      ikm: recoveryKey32,
      salt: header.recoverySalt,
      info: info,
    );
    pool.writeSlot(VaultNativePool.offsetScratchKek, recoveryKek);
    sodium.memzeroBytes(recoveryKek);
    final aad = VaultFormat.buildRecoverySlotAad(
      vaultId16: header.vaultId,
      dekEpoch: header.dekEpoch,
      recoverySlotRevision: header.recoverySlotRevision,
      recoverySalt16: header.recoverySalt,
      vaultRootPubKey32: header.vaultRootPubKey,
    );
    final dek = sodium.xchacha20Poly1305DecryptWithKeyPtr(
      keyPtr: pool.scratchKekPtr,
      nonce24: header.recoveryNonce,
      ciphertextAndTag: header.recoveryWrappedDek,
      aad: aad,
    );
    pool.wipeSlot(VaultNativePool.offsetScratchKek);
    pool.writeSlot(VaultNativePool.offsetDek, dek);
    sodium.memzeroBytes(dek);
  }

  void _deriveEpochKeysIntoPool(
      VaultNativePool pool, Uint8List vaultId16, int dekEpoch) {
    final salt = (VaultByteWriter()
          ..writeBytes(vaultId16)
          ..writeU32(dekEpoch))
        .toBytes();
    sodium.hkdfSha256Into(
      ikmPtr: pool.dekPtr,
      ikmLen: 32,
      salt: salt,
      info: Uint8List.fromList(utf8.encode('yc-vault/v2/manifest')),
      outPtr: pool.manifestKeyPtr,
    );
    sodium.hkdfSha256Into(
      ikmPtr: pool.dekPtr,
      ikmLen: 32,
      salt: salt,
      info: Uint8List.fromList(utf8.encode('yc-vault/v2/conflict-alias')),
      outPtr: pool.conflictAliasKeyPtr,
    );
  }

  Uint8List _sealEntryBytes({
    required VaultNativePool pool,
    required Uint8List vaultId,
    required int dekEpoch,
    required Uint8List objectId,
    required String entryId,
    required String title,
    required String domain,
    required String url,
    required String username,
    required List<String> tags,
    required bool deleted,
    required String password,
    required String totpSecret,
    required String notes,
    required Map<String, String> customFields,
  }) {
    final salt = (VaultByteWriter()
          ..writeBytes(vaultId)
          ..writeU32(dekEpoch))
        .toBytes();

    final indexPayload = VaultFormat.pad1KiB(Uint8List.fromList(utf8.encode(
        jsonEncode(<String, dynamic>{
      'formatVersion': VaultFormat.formatVersion,
      'entryId': entryId,
      'title': title,
      'domain': domain,
      'url': url,
      'username': username,
      'tags': tags,
      'deleted': deleted,
    }))));
    final indexNonce = sodium.randomBytes(24);
    final indexAad = VaultFormat.buildEntryAad(
      blockTag: 'index',
      vaultId16: vaultId,
      dekEpoch: dekEpoch,
      objectId16: objectId,
    );
    sodium.hkdfSha256Into(
      ikmPtr: pool.dekPtr,
      ikmLen: 32,
      salt: salt,
      info: Uint8List.fromList(
          <int>[...utf8.encode('yc-vault/v2/obj-index/'), ...objectId]),
      outPtr: pool.scratchObjKeyPtr,
    );
    late Uint8List indexCipher;
    try {
      indexCipher = sodium.xchacha20Poly1305EncryptWithKeyPtr(
        keyPtr: pool.scratchObjKeyPtr,
        nonce24: indexNonce,
        plaintext: indexPayload,
        aad: indexAad,
      );
    } finally {
      pool.wipeSlot(VaultNativePool.offsetScratchObjKey);
    }

    final secretPayload = VaultFormat.pad1KiB(Uint8List.fromList(utf8.encode(
        jsonEncode(<String, dynamic>{
      'formatVersion': VaultFormat.formatVersion,
      'entryId': entryId,
      'password': password,
      'totpSecret': totpSecret,
      'notes': notes,
      'customFields': customFields,
    }))));
    final secretNonce = sodium.randomBytes(24);
    final secretAad = VaultFormat.buildEntryAad(
      blockTag: 'secret',
      vaultId16: vaultId,
      dekEpoch: dekEpoch,
      objectId16: objectId,
    );
    sodium.hkdfSha256Into(
      ikmPtr: pool.dekPtr,
      ikmLen: 32,
      salt: salt,
      info: Uint8List.fromList(
          <int>[...utf8.encode('yc-vault/v2/obj-secret/'), ...objectId]),
      outPtr: pool.scratchObjKeyPtr,
    );
    late Uint8List secretCipher;
    try {
      secretCipher = sodium.xchacha20Poly1305EncryptWithKeyPtr(
        keyPtr: pool.scratchObjKeyPtr,
        nonce24: secretNonce,
        plaintext: secretPayload,
        aad: secretAad,
      );
    } finally {
      pool.wipeSlot(VaultNativePool.offsetScratchObjKey);
    }

    return VaultEntryFile(
      dekEpoch: dekEpoch,
      objectId: objectId,
      indexNonce: indexNonce,
      indexCipherAndTag: indexCipher,
      secretNonce: secretNonce,
      secretCipherAndTag: secretCipher,
    ).encode();
  }

  Map<String, dynamic> _decryptEntryBlock({
    required VaultNativePool pool,
    required Uint8List vaultId,
    required int dekEpoch,
    required Uint8List objectId,
    required String blockTag,
    required Uint8List nonce24,
    required Uint8List cipherAndTag,
  }) {
    final salt = (VaultByteWriter()
          ..writeBytes(vaultId)
          ..writeU32(dekEpoch))
        .toBytes();
    final prefix = blockTag == 'index'
        ? 'yc-vault/v2/obj-index/'
        : 'yc-vault/v2/obj-secret/';
    sodium.hkdfSha256Into(
      ikmPtr: pool.dekPtr,
      ikmLen: 32,
      salt: salt,
      info: Uint8List.fromList(<int>[...utf8.encode(prefix), ...objectId]),
      outPtr: pool.scratchObjKeyPtr,
    );
    late Uint8List padded;
    try {
      padded = sodium.xchacha20Poly1305DecryptWithKeyPtr(
        keyPtr: pool.scratchObjKeyPtr,
        nonce24: nonce24,
        ciphertextAndTag: cipherAndTag,
        aad: VaultFormat.buildEntryAad(
          blockTag: blockTag,
          vaultId16: vaultId,
          dekEpoch: dekEpoch,
          objectId16: objectId,
        ),
      );
    } finally {
      pool.wipeSlot(VaultNativePool.offsetScratchObjKey);
    }
    final plainBytes = VaultFormat.unpad1KiB(padded);
    final decoded = jsonDecode(utf8.decode(plainBytes)) as Map<String, dynamic>;
    if (decoded['formatVersion'] != VaultFormat.formatVersion) {
      throw VaultFormatException('Invalid $blockTag formatVersion');
    }
    return decoded;
  }

  VaultManifestFile _sealManifest({
    required VaultNativePool pool,
    required Uint8List vaultId,
    required int dekEpoch,
    required BigInt headerRevision,
    required Uint8List writerDeviceId,
    required BigInt writerIncarnation,
    required BigInt writerCounter,
    required int sigKind,
    required Uint8List signerSecretKey64,
    required Map<String, dynamic> manifestJson,
    Uint8List? newDevicePubKey32,
    Uint8List? dekOld32,
  }) {
    final manifestId = sodium.randomUuidV4();
    final nonce = sodium.randomBytes(24);
    final padded =
        VaultFormat.pad1KiB(Uint8List.fromList(utf8.encode(jsonEncode(manifestJson))));
    final aad = VaultFormat.buildManifestAad(
      vaultId16: vaultId,
      dekEpoch: dekEpoch,
      headerRevision: headerRevision,
      manifestId16: manifestId,
      writerDeviceId16: writerDeviceId,
      writerIncarnation: writerIncarnation,
      writerCounter: writerCounter,
      sigKind: sigKind,
    );
    final cipher = sodium.xchacha20Poly1305EncryptWithKeyPtr(
      keyPtr: pool.manifestKeyPtr,
      nonce24: nonce,
      plaintext: padded,
      aad: aad,
    );

    Uint8List? reanchorMac;
    if (sigKind == VaultManifestFile.sigKindReanchorPwd) {
      final draft = VaultManifestFile(
        vaultId: vaultId,
        dekEpoch: dekEpoch,
        headerRevision: headerRevision,
        manifestId: manifestId,
        writerDeviceId: writerDeviceId,
        writerIncarnation: writerIncarnation,
        writerCounter: writerCounter,
        sigKind: sigKind,
        nonce: nonce,
        cipherAndTag: cipher,
        newDeviceEd25519PubKey: newDevicePubKey32,
        reanchorProofMac: Uint8List(32),
        ed25519Sig: Uint8List(64),
      );
      final proofKey = sodium.hkdfSha256(
        ikm: dekOld32!,
        salt: vaultId,
        info: Uint8List.fromList(utf8.encode('yc-vault/v2/reanchor-proof')),
      );
      reanchorMac = sodium.hmacSha256(proofKey, draft.buildPreProofBytes());
      sodium.memzeroBytes(proofKey);
    }

    final envelope = VaultManifestFile(
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      headerRevision: headerRevision,
      manifestId: manifestId,
      writerDeviceId: writerDeviceId,
      writerIncarnation: writerIncarnation,
      writerCounter: writerCounter,
      sigKind: sigKind,
      nonce: nonce,
      cipherAndTag: cipher,
      newDeviceEd25519PubKey: newDevicePubKey32,
      reanchorProofMac: reanchorMac,
      ed25519Sig: Uint8List(64),
    );
    final hash = envelope.computeManifestHash(sodium);
    final sigInput = VaultFormat.buildManifestSignatureInput(
      sigKind: sigKind,
      vaultId16: vaultId,
      dekEpoch: dekEpoch,
      manifestHash32: hash,
    );
    final sig = sodium.ed25519SignDetached(sigInput, signerSecretKey64);
    return VaultManifestFile(
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      headerRevision: headerRevision,
      manifestId: manifestId,
      writerDeviceId: writerDeviceId,
      writerIncarnation: writerIncarnation,
      writerCounter: writerCounter,
      sigKind: sigKind,
      nonce: nonce,
      cipherAndTag: cipher,
      newDeviceEd25519PubKey: newDevicePubKey32,
      reanchorProofMac: reanchorMac,
      ed25519Sig: sig,
    );
  }

  Map<String, dynamic> _loadAndVerifyManifest({
    required VaultNativePool pool,
    required Uint8List manifestHash,
    required Uint8List expectedVaultId,
  }) {
    final name =
        'manifest.${VaultFormat.hexLower(Uint8List.sublistView(manifestHash, 0, 16))}.enc';
    final raw = File('${_manifestsDir.path}/$name').readAsBytesSync();
    final mf = VaultManifestFile.decode(raw);
    if (!sodium.constantTimeEquals(mf.vaultId, expectedVaultId)) {
      throw VaultSecurityException('Manifest vaultId mismatch');
    }
    if (!sodium.constantTimeEquals(mf.computeManifestHash(sodium), manifestHash)) {
      throw VaultSecurityException('Manifest hash mismatch');
    }
    final json = _decryptManifest(pool, mf);

    // Verify writerDeviceId signature & immutable deviceId->pubKey binding.
    final writerHex = VaultFormat.hexLower(mf.writerDeviceId);
    final authList = json['authorizedDevices'] as List<dynamic>;
    String? writerPubHex;
    final seenPubByDevice = <String, String>{};
    for (final item in authList) {
      final d = item as Map<String, dynamic>;
      final dId = d['deviceId'] as String;
      final pHex = d['ed25519PubKey'] as String;
      if (seenPubByDevice.containsKey(dId) && seenPubByDevice[dId] != pHex) {
        throw VaultSecurityException('Conflicting public key for $dId');
      }
      seenPubByDevice[dId] = pHex;
      if (dId == writerHex) {
        writerPubHex = pHex;
      }
    }
    if (writerPubHex == null &&
        mf.sigKind != VaultManifestFile.sigKindReanchorRoot) {
      throw VaultSecurityException('Manifest writer $writerHex not authorized');
    }
    final sigInput = VaultFormat.buildManifestSignatureInput(
      sigKind: mf.sigKind,
      vaultId16: mf.vaultId,
      dekEpoch: mf.dekEpoch,
      manifestHash32: manifestHash,
    );
    final pubKey = mf.sigKind == VaultManifestFile.sigKindReanchorRoot
        ? VaultFormat.parseHex(json['vaultRootPubKey'] as String)
        : VaultFormat.parseHex(writerPubHex!);
    if (!sodium.ed25519VerifyDetached(mf.ed25519Sig, sigInput, pubKey)) {
      throw VaultSecurityException('Manifest Ed25519 signature invalid');
    }
    return json;
  }

  Map<String, dynamic> _decryptManifest(
      VaultNativePool pool, VaultManifestFile mf) {
    final padded = sodium.xchacha20Poly1305DecryptWithKeyPtr(
      keyPtr: pool.manifestKeyPtr,
      nonce24: mf.nonce,
      ciphertextAndTag: mf.cipherAndTag,
      aad: VaultFormat.buildManifestAad(
        vaultId16: mf.vaultId,
        dekEpoch: mf.dekEpoch,
        headerRevision: mf.headerRevision,
        manifestId16: mf.manifestId,
        writerDeviceId16: mf.writerDeviceId,
        writerIncarnation: mf.writerIncarnation,
        writerCounter: mf.writerCounter,
        sigKind: mf.sigKind,
      ),
    );
    final plainBytes = VaultFormat.unpad1KiB(padded);
    final decoded = jsonDecode(utf8.decode(plainBytes)) as Map<String, dynamic>;
    if (decoded['formatVersion'] != VaultFormat.formatVersion) {
      throw VaultFormatException('Invalid manifest formatVersion');
    }
    return decoded;
  }

  void _commitLocalMutation({
    required _UnlockedSession s,
    ({String name, Uint8List bytes})? newHeaderFile,
    BigInt? newHeaderRevision,
    Uint8List? newHeaderDigest,
    required Map<String, Uint8List> newEntryFiles,
    required void Function(
            Map<String, dynamic> entryStates, BigInt counter, BigInt inc)
        updateStates,
  }) {
    final macKey = protector.unprotect(_watermarkKeyFile.readAsBytesSync());
    try {
      final reserve = VaultCounterReserveFile.decodeAndVerify(
          sodium, macKey, _counterReserveFile.readAsBytesSync());
      final nextCounter = reserve.reservedCounter + BigInt.one;
      _writeCounterReserve(
          macKey, s.vaultId, reserve.selfIncarnation, nextCounter);
      crashHook?.call(VaultCrashPoint.afterCounterReserve);

      for (final e in newEntryFiles.entries) {
        AtomicFs.writeBytesAtomic(
            File('${_entriesDir.path}/${e.key}'), e.value);
      }
      if (newEntryFiles.isNotEmpty) {
        crashHook?.call(VaultCrashPoint.afterEntryWrite);
      }

      final activeHeader = newHeaderFile?.name ?? s.activeHeaderFile;
      if (newHeaderFile != null) {
        AtomicFs.writeBytesAtomic(
            File('${_headersDir.path}/${newHeaderFile.name}'),
            newHeaderFile.bytes);
        crashHook?.call(VaultCrashPoint.afterHeaderWrite);
      }

      final nextMap =
          jsonDecode(jsonEncode(s.manifest)) as Map<String, dynamic>;
      final effHeaderRev = newHeaderRevision ?? s.headerRevision;
      nextMap['headerRevision'] = VaultU64.encode(effHeaderRev);
      if (newHeaderDigest != null) {
        nextMap['expectedHeaderDigest'] = VaultFormat.hexLower(newHeaderDigest);
      }
      nextMap['parentManifestHashes'] = s.headManifestHashes
          .map((h) => VaultFormat.hexLower(h))
          .toList();
      final vec = nextMap['deviceSeqVector'] as Map<String, dynamic>;
      vec[VaultFormat.hexLower(s.deviceId)] = <String, String>{
        'incarnation': VaultU64.encode(reserve.selfIncarnation),
        'counter': VaultU64.encode(nextCounter),
      };
      final entryStates = nextMap['entryStates'] as Map<String, dynamic>;
      updateStates(entryStates, nextCounter, reserve.selfIncarnation);

      final mf = _sealManifest(
        pool: s.pool,
        vaultId: s.vaultId,
        dekEpoch: s.dekEpoch,
        headerRevision: effHeaderRev,
        writerDeviceId: s.deviceId,
        writerIncarnation: reserve.selfIncarnation,
        writerCounter: nextCounter,
        sigKind: VaultManifestFile.sigKindNormal,
        signerSecretKey64: s.deviceSecretKey,
        manifestJson: nextMap,
      );
      final mfBytes = mf.encode();
      final mfHash = mf.computeManifestHash(sodium);
      final mfName =
          'manifest.${VaultFormat.hexLower(Uint8List.sublistView(mfHash, 0, 16))}.enc';
      AtomicFs.writeBytesAtomic(
          File('${_manifestsDir.path}/$mfName'), mfBytes);
      crashHook?.call(VaultCrashPoint.afterManifestWrite);

      AtomicFs.writeBytesAtomic(
        _headFile,
        VaultHeadFile(
          vaultId: s.vaultId,
          dekEpoch: s.dekEpoch,
          activeHeaderFile: activeHeader,
          headManifestHashes: <Uint8List>[mfHash],
        ).encode(sodium, macKey),
      );
      crashHook?.call(VaultCrashPoint.afterHeadSwap);

      AtomicFs.writeBytesAtomic(
        _watermarkFile,
        VaultWatermarkFile(
          vaultId: s.vaultId,
          maxDekEpoch: s.dekEpoch,
          minHeaderRevision: effHeaderRev,
          selfIncarnation: reserve.selfIncarnation,
          selfLastCommittedCounter: nextCounter,
          flags: 0,
          lastHeadHashes: <Uint8List>[mfHash],
        ).encode(sodium, macKey),
      );
      crashHook?.call(VaultCrashPoint.afterWatermarkUpdate);

      s.manifest = nextMap;
      s.activeHeaderFile = activeHeader;
      s.headManifestHashes = <Uint8List>[mfHash];
    } finally {
      sodium.memzeroBytes(macKey);
    }
  }

  void _writeCounterReserve(Uint8List macKey32, Uint8List vaultId16,
      BigInt incarnation, BigInt counter) {
    final bytes = VaultCounterReserveFile(
      vaultId: vaultId16,
      selfIncarnation: incarnation,
      reservedCounter: counter,
    ).encode(sodium, macKey32);
    AtomicFs.writeBytesAtomic(_counterReserveFile, bytes);
  }

  BigInt _nextIncarnation(BigInt current) {
    final top32 = (current >> 32) + BigInt.one;
    final r = sodium.randomBytes(4);
    final rand32 = BigInt.from(
        (r[0] << 24) | (r[1] << 16) | (r[2] << 8) | r[3]);
    return (top32 << 32) | rand32;
  }

  VaultHeadFile _parseHeadUnchecked(Uint8List raw) {
    if (raw.length < 66) {
      throw VaultFormatException('HEAD.bin too short');
    }
    final r = VaultByteReader(Uint8List.sublistView(raw, 0, raw.length - 32));
    if (r.readAscii(4) != 'YCHE') {
      throw VaultFormatException('Invalid YCHE magic');
    }
    final ver = r.readU32();
    if (ver != VaultFormat.formatVersion) {
      throw VaultFormatException('Unsupported YCHE version: $ver');
    }
    final vaultId = r.readBytes(16);
    final dekEpoch = r.readU32();
    final activeLen = r.readU16();
    final activeHeaderFile = utf8.decode(r.readBytes(activeLen));
    if (!VaultFormat.activeHeaderFileRegex.hasMatch(activeHeaderFile)) {
      throw VaultFormatException('Illegal activeHeaderFile');
    }
    final headCount = r.readU32();
    final hashes = <Uint8List>[];
    for (var i = 0; i < headCount; i++) {
      hashes.add(r.readBytes(32));
    }
    r.ensureExactEnd();
    return VaultHeadFile(
      vaultId: vaultId,
      dekEpoch: dekEpoch,
      activeHeaderFile: activeHeaderFile,
      headManifestHashes: hashes,
    );
  }

  bool _hashListsEqual(List<Uint8List> a, List<Uint8List> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!sodium.constantTimeEquals(a[i], b[i])) return false;
    }
    return true;
  }
}
