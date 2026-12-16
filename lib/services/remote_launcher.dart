import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_state.dart';

/// 手机端远程桌面：内置 Artemis（GPL-3.0，来自 ClassicOldSong/moonlight-android），
/// 原传负责安装、自动配对（Apollo 一次性口令）和拉起。
class RemoteLauncher {
  static const _channel = MethodChannel('local_file_drop/system');
  static const artemisPackage = 'com.limelight';
  static const streamPort = 47989;

  static Future<void> open(
      BuildContext context, AppState appState, String deviceId) async {
    void toast(String text) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(text)));
    }

    final installed = await _channel.invokeMethod<bool>(
            'isPackageInstalled', {'package': artemisPackage}) ??
        false;
    if (!installed) {
      toast('第一次使用，正在安装远程桌面组件，装好后再点一次');
      try {
        final path = await _channel
            .invokeMethod<String>('extractBundledAsset', {'name': 'artemis.apk'});
        await _channel.invokeMethod<void>('installApk', {'path': path});
      } catch (error) {
        toast('安装失败：$error');
      }
      return;
    }

    String? host;
    for (final item in appState.devices) {
      if (item.device.id == deviceId && item.online) host = item.host;
    }
    if (host == null) {
      toast('电脑不在线');
      return;
    }

    final prefs = await SharedPreferences.getInstance();
    final key = 'artemis_paired_$deviceId';
    if (prefs.getString(key) == host) {
      await _channel.invokeMethod('launchPackage', {'package': artemisPackage});
      return;
    }

    toast('正在和电脑自动配对…');
    final otp = await appState.transferManager.requestRemoteOtp(deviceId);
    if (otp.otp == null || otp.passphrase == null) {
      toast(otp.error ?? '配对失败');
      return;
    }
    final hostPart = host.contains(':') ? '[$host]' : host;
    final url =
        'art://$hostPart:$streamPort?pin=${otp.otp}&passphrase=${otp.passphrase}';
    final ok = await _channel.invokeMethod<bool>(
            'openUrl', {'url': url, 'package': artemisPackage}) ??
        false;
    if (ok) {
      await prefs.setString(key, host);
    } else {
      toast('打不开远程桌面组件');
    }
  }

  /// 配对失效（换了电脑 / 重装）时清掉，下次重新配对。
  static Future<void> forgetPairing(String deviceId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('artemis_paired_$deviceId');
  }
}
