// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_state.dart';

class RemoteLauncher {
  static const _channel = MethodChannel('local_file_drop/system');
  static bool _busy = false;

  static Future<void> open(
      BuildContext context, AppState appState, String deviceId) async {
    void toast(String text) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }

    if (_busy) return;
    _busy = true;
    try {
      toast('正在连接电脑…');
      final otp = await appState.transferManager.requestRemoteOtp(deviceId);
      if (!context.mounted) return;
      if (otp.host == null || otp.otp == null || otp.passphrase == null) {
        toast(otp.error ?? '请先更新电脑端并开启远程桌面');
        return;
      }
      await _channel.invokeMethod<void>('startStream', {
        'host': otp.host,
        'device': deviceId,
        'otp': otp.otp,
        'passphrase': otp.passphrase,
        if (otp.fps != null) 'fps': otp.fps,
        if (otp.width != null) 'width': otp.width,
        if (otp.height != null) 'height': otp.height,
      });
    } on PlatformException catch (error) {
      toast(error.message ?? '连接失败，请检查电脑防火墙和局域网');
    } finally {
      _busy = false;
    }
  }

  static Future<void> forgetPairing(String deviceId) =>
      _channel.invokeMethod<void>('forgetStream', {'device': deviceId});
}
