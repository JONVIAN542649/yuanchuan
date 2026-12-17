import 'dart:io';

import 'package:flutter/services.dart';

/// Platform abstraction for terminal security (capture protection & isolated
/// clipboard write/clear) across Windows and Android.
abstract class VaultPlatform {
  Future<String> setCaptureProtected(bool enabled);
  Future<bool> copySecret(String secret);
  Future<void> clearSecretClipboard();
}

class DefaultVaultPlatform implements VaultPlatform {
  DefaultVaultPlatform();

  static const _winChannel = MethodChannel('yuanchuan/native');
  static const _androidChannel = MethodChannel('local_file_drop/vault_keystore');

  @override
  Future<String> setCaptureProtected(bool enabled) async {
    if (Platform.isWindows) {
      return await _winChannel.invokeMethod<String>(
              'setCaptureProtected', {'enabled': enabled}) ??
          'none';
    }
    if (Platform.isAndroid) {
      return await _androidChannel.invokeMethod<String>(
              'setCaptureProtected', {'enabled': enabled}) ??
          'none';
    }
    return 'none';
  }

  @override
  Future<bool> copySecret(String secret) async {
    if (Platform.isWindows) {
      return await _winChannel.invokeMethod<bool>(
              'copyVaultSecret', {'text': secret}) ??
          false;
    }
    if (Platform.isAndroid) {
      return await _androidChannel.invokeMethod<bool>(
              'copyVaultSecret', {'text': secret}) ??
          false;
    }
    await Clipboard.setData(ClipboardData(text: secret));
    return true;
  }

  @override
  Future<void> clearSecretClipboard() async {
    if (Platform.isWindows) {
      await _winChannel.invokeMethod<void>('clearVaultClipboard');
      return;
    }
    if (Platform.isAndroid) {
      await _androidChannel.invokeMethod<void>('clearVaultClipboard');
      return;
    }
  }
}

/// Deterministic in-memory [VaultPlatform] for unit and widget tests.
class TestVaultPlatform implements VaultPlatform {
  bool captureProtected = false;
  String captureMode = 'none';
  String? clipboard;
  int clearCount = 0;

  @override
  Future<String> setCaptureProtected(bool enabled) async {
    captureProtected = enabled;
    captureMode = enabled ? 'exclude' : 'none';
    return captureMode;
  }

  @override
  Future<bool> copySecret(String secret) async {
    clipboard = secret;
    return true;
  }

  @override
  Future<void> clearSecretClipboard() async {
    clipboard = null;
    clearCount++;
  }
}
