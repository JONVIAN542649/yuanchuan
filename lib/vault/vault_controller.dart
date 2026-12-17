import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'android_keystore.dart';
import 'password_policy.dart';
import 'recovery_key.dart';
import 'sodium_ffi.dart';
import 'vault_engine.dart';
import 'vault_platform.dart';
import 'windows_dpapi.dart';

/// Stateful controller bridging [VaultEngine], [LocalKeyProtector], and
/// [VaultPlatform] for Phase 2 local UI & terminal isolation.
class VaultController extends ChangeNotifier {
  VaultController({
    SodiumFfi? sodium,
    Directory? rootDir,
    LocalKeyProtector? protector,
    VaultPlatform? platform,
    this.onBeforeCopySecret,
    this.idleTimeout = const Duration(minutes: 5),
    this.clipboardTtl = const Duration(seconds: 30),
  })  : _injectedSodium = sodium,
        _injectedRootDir = rootDir,
        _injectedProtector = protector,
        _platform = platform ?? DefaultVaultPlatform();

  final SodiumFfi? _injectedSodium;
  final Directory? _injectedRootDir;
  final LocalKeyProtector? _injectedProtector;
  final VaultPlatform _platform;
  final void Function(String secret)? onBeforeCopySecret;
  final Duration idleTimeout;
  final Duration clipboardTtl;

  SodiumFfi? _sodium;
  Directory? _rootDir;
  LocalKeyProtector? _protector;
  AndroidKeystoreKeyProtector? _ownedAndroidProtector;
  VaultEngine? _engine;

  Timer? _idleTimer;
  Timer? _clipboardTimer;

  bool initialized = false;
  bool busy = false;
  bool hasVault = false;
  bool isUnlocked = false;
  bool keystoreLost = false;
  WatermarkStatus? watermarkStatus;
  String? watermarkReason;
  bool needsPeerCrossCheck = false;
  String captureProtectionMode = 'none';
  List<VaultEntryIndex> entries = const [];
  int clipboardSecondsLeft = 0;
  String? errorMessage;
  String? vaultAnchor;

  SodiumFfi get sodium => _sodium!;

  File get _ksWrapFile =>
      File(p.join(_rootDir!.path, 'vault_state', 'android_ks_wrap.bin'));

  Future<void> initialize() async {
    if (initialized) return;
    busy = true;
    errorMessage = null;
    notifyListeners();
    try {
      _sodium = _injectedSodium ?? SodiumFfi.open();
      _rootDir = _injectedRootDir ?? await _resolveRootDir();
      final storeDir = Directory(p.join(_rootDir!.path, 'vault_store'));
      final stateDir = Directory(p.join(_rootDir!.path, 'vault_state'));

      if (_injectedProtector != null) {
        _protector = _injectedProtector;
      } else if (Platform.isWindows) {
        _protector = WindowsDpapiKeyProtector();
      } else if (Platform.isAndroid) {
        try {
          _ownedAndroidProtector = await AndroidKeystoreKeyProtector.open(
            sodium: _sodium!,
            backend: MethodChannelKeystoreBackend(),
            sealedWrapKeyFile: _ksWrapFile,
          );
          _protector = _ownedAndroidProtector;
        } on StateError catch (e) {
          keystoreLost = true;
          watermarkStatus = WatermarkStatus.unverifiable;
          watermarkReason = e.message;
        }
      } else {
        throw UnsupportedError(
            'Unsupported platform for Vault: ${Platform.operatingSystem}');
      }

      if (_protector != null) {
        _engine = VaultEngine(
          vaultStoreDir: storeDir,
          vaultStateDir: stateDir,
          sodium: _sodium!,
          protector: _protector!,
        );
      } else {
        hasVault = stateDir.existsSync() &&
            File(p.join(stateDir.path, 'HEAD.bin')).existsSync();
      }

      initialized = true;
      refreshStatus();
    } catch (e) {
      errorMessage = '$e';
      initialized = true;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  static Future<Directory> _resolveRootDir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'vault'));
    await dir.create(recursive: true);
    return dir;
  }

  void refreshStatus() {
    final eng = _engine;
    if (eng == null) {
      isUnlocked = false;
      entries = const [];
      vaultAnchor = null;
      notifyListeners();
      return;
    }
    hasVault = eng.hasVault;
    isUnlocked = eng.isUnlocked;
    if (hasVault) {
      final wm = eng.checkWatermarkState();
      watermarkStatus = wm.status;
      watermarkReason = wm.reason;
      needsPeerCrossCheck = eng.needsPeerCrossCheck;
    } else {
      watermarkStatus = null;
      watermarkReason = null;
      needsPeerCrossCheck = false;
    }
    if (isUnlocked) {
      entries = eng.listEntries();
      vaultAnchor = eng.computeVaultAnchor();
    } else {
      entries = const [];
      vaultAnchor = null;
    }
    notifyListeners();
  }

  void touchActivity() {
    if (!isUnlocked) return;
    _idleTimer?.cancel();
    _idleTimer = Timer(idleTimeout, () {
      unawaited(lock());
    });
  }

  Future<T> _runBusy<T>(T Function() action) async {
    busy = true;
    errorMessage = null;
    notifyListeners();
    // Allow Flutter to paint the progress indicator before synchronous Argon2id.
    await Future<void>.delayed(const Duration(milliseconds: 24));
    try {
      return action();
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<Uint8List> createVault(String masterPassword) async {
    final eng = _requireEngine();
    final key = await _runBusy(() {
      final recovery = eng.createVault(masterPassword: masterPassword);
      refreshStatus();
      touchActivity();
      return recovery;
    });
    return key;
  }

  Future<void> unlockWithPassword(String password) async {
    final eng = _requireEngine();
    await _runBusy(() {
      eng.unlockWithPassword(password);
      refreshStatus();
      touchActivity();
    });
  }

  Future<void> unlockWithRecoveryKey(String rawInput) async {
    final eng = _requireEngine();
    final key32 = parseRecoveryKeyInput(sodium, rawInput);
    try {
      await _runBusy(() {
        eng.unlockWithRecoveryKey(key32);
        refreshStatus();
        touchActivity();
      });
    } finally {
      sodium.memzeroBytes(key32);
    }
  }

  Future<void> lock() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    await clearClipboard();
    _engine?.lock();
    isUnlocked = false;
    entries = const [];
    vaultAnchor = null;
    notifyListeners();
  }

  VaultEntrySecret readSecret(String entryId) {
    touchActivity();
    return _requireEngine().readSecret(entryId);
  }

  String saveEntry({
    String? entryId,
    required String title,
    String domain = '',
    String url = '',
    String username = '',
    List<String> tags = const <String>[],
    required String password,
    String totpSecret = '',
    String notes = '',
  }) {
    touchActivity();
    final id = _requireEngine().putEntry(
      entryId: entryId,
      title: title,
      domain: domain,
      url: url,
      username: username,
      tags: tags,
      password: password,
      totpSecret: totpSecret,
      notes: notes,
    );
    refreshStatus();
    return id;
  }

  void deleteEntry(String entryId) {
    touchActivity();
    _requireEngine().deleteEntry(entryId);
    refreshStatus();
  }

  Future<void> changePasswordPath1(String newPassword) async {
    final eng = _requireEngine();
    await _runBusy(() {
      eng.changePasswordPath1(newPassword);
      refreshStatus();
      touchActivity();
    });
  }

  Future<Uint8List> rotateDekPath2({
    required String newPassword,
    String? existingRecoveryKeyInput,
    bool forceNewRecoveryKey = false,
  }) async {
    final eng = _requireEngine();
    final Uint8List? existingKey = existingRecoveryKeyInput != null &&
            existingRecoveryKeyInput.trim().isNotEmpty
        ? parseRecoveryKeyInput(sodium, existingRecoveryKeyInput)
        : null;
    try {
      return await _runBusy(() {
        final key = eng.rotateDekPath2(
          newMasterPassword: newPassword,
          existingRecoveryKey32: existingKey,
          forceNewRecoveryKey: forceNewRecoveryKey,
        );
        refreshStatus();
        touchActivity();
        return key;
      });
    } finally {
      if (existingKey != null) sodium.memzeroBytes(existingKey);
    }
  }

  Future<void> reanchorWatermark(String masterPassword) async {
    final eng = _requireEngine();
    await _runBusy(() {
      eng.reanchorWatermark(masterPassword: masterPassword);
      refreshStatus();
    });
  }

  Uint8List exportColdArchive() {
    touchActivity();
    return _requireEngine().exportColdArchive();
  }

  Future<Uint8List> importColdArchive({
    required Uint8List ycv1Bytes,
    String? masterPassword,
    String? recoveryKeyInput,
    String? newMasterPassword,
  }) async {
    if (keystoreLost && Platform.isAndroid && _injectedProtector == null) {
      if (_ksWrapFile.existsSync()) _ksWrapFile.deleteSync();
      _ownedAndroidProtector?.dispose();
      _ownedAndroidProtector = await AndroidKeystoreKeyProtector.open(
        sodium: sodium,
        backend: MethodChannelKeystoreBackend(),
        sealedWrapKeyFile: _ksWrapFile,
      );
      _protector = _ownedAndroidProtector;
      keystoreLost = false;
      _engine = VaultEngine(
        vaultStoreDir: Directory(p.join(_rootDir!.path, 'vault_store')),
        vaultStateDir: Directory(p.join(_rootDir!.path, 'vault_state')),
        sodium: sodium,
        protector: _protector!,
      );
    }

    final eng = _requireEngine();
    final Uint8List? recKey =
        recoveryKeyInput != null && recoveryKeyInput.trim().isNotEmpty
            ? parseRecoveryKeyInput(sodium, recoveryKeyInput)
            : null;
    try {
      return await _runBusy(() {
        final result = eng.importColdArchiveAndReanchor(
          ycv1Bytes: ycv1Bytes,
          masterPassword: masterPassword,
          recoveryKey32: recKey,
          newMasterPassword: newMasterPassword,
          allowOverwriteExisting: true,
        );
        refreshStatus();
        touchActivity();
        return result.activeRecoveryKey32;
      });
    } finally {
      if (recKey != null) sodium.memzeroBytes(recKey);
    }
  }

  Future<void> copySecret(String secret) async {
    touchActivity();
    onBeforeCopySecret?.call(secret);
    await _platform.copySecret(secret);
    _clipboardTimer?.cancel();
    clipboardSecondsLeft = clipboardTtl.inSeconds;
    notifyListeners();
    _clipboardTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (clipboardSecondsLeft <= 1) {
        timer.cancel();
        unawaited(clearClipboard());
      } else {
        clipboardSecondsLeft -= 1;
        notifyListeners();
      }
    });
  }

  Future<void> clearClipboard() async {
    _clipboardTimer?.cancel();
    _clipboardTimer = null;
    if (clipboardSecondsLeft != 0) {
      clipboardSecondsLeft = 0;
      notifyListeners();
    }
    await _platform.clearSecretClipboard();
  }

  Future<void> setCaptureProtected(bool enabled) async {
    captureProtectionMode = await _platform.setCaptureProtected(enabled);
    notifyListeners();
  }

  String generatePassphrase({int words = 5}) =>
      PasswordPolicy.generateDicewarePassphrase(sodium, wordCount: words);

  String generateStrongPassword({int length = 20}) {
    const chars =
        'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#\$%^&*-_+=';
    final bytes = sodium.randomBytes(length);
    final buf = StringBuffer();
    for (final b in bytes) {
      buf.write(chars[b % chars.length]);
    }
    sodium.memzeroBytes(bytes);
    return buf.toString();
  }

  static Uint8List parseRecoveryKeyInput(SodiumFfi sodium, String raw) {
    final trimmed = raw.trim();
    final words = trimmed.split(RegExp(r'\s+'));
    if (words.length == 24) {
      return RecoveryKeyCodec.decodeBip39(sodium, words);
    }
    return RecoveryKeyCodec.decodeCrockford(sodium, trimmed);
  }

  VaultEngine _requireEngine() {
    final eng = _engine;
    if (eng == null) {
      throw StateError('Vault engine unavailable (Keystore reset requires cold recovery)');
    }
    return eng;
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _clipboardTimer?.cancel();
    _engine?.lock();
    _ownedAndroidProtector?.dispose();
    super.dispose();
  }
}
