import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// 仅供用户主动点击的 Windows 安装和修复操作使用。
class WindowsSetup {
  WindowsSetup._();
  static String quote(String value) => "'${value.replaceAll("'", "''")}'";

  static const _native = MethodChannel('yuanchuan/native');

  /// 以管理员身份跑一段 PowerShell，只弹一次 UAC；返回退出码（1223 = 用户拒绝）。
  /// 脚本写成带 BOM 的 UTF-8 .ps1 文件（中文路径不乱码），由原生代码直接提权运行，
  /// 结束时把退出码写进 .done 文件，这边轮询。
  static Future<int> run(String script,
      {Duration timeout = const Duration(minutes: 2)}) async {
    final dir = await Directory.systemTemp.createTemp('yuanchuan-setup-');
    final ps1 = File(p.join(dir.path, 'setup.ps1'));
    final done = File(p.join(dir.path, 'setup.done'));
    final wrapped = '\$code = 0\r\n'
        'try {\r\n& {\r\n$script\r\n}\r\n\$code = \$LASTEXITCODE; if (\$code -eq \$null) { \$code = 0 }\r\n'
        '} catch { \$code = 1 }\r\n'
        "Set-Content -LiteralPath ${quote(done.path)} -Value \$code -Encoding ASCII\r\n";
    await ps1.writeAsBytes([0xEF, 0xBB, 0xBF, ...utf8.encode(wrapped)]);
    final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final powershell = p.join(
        systemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
    try {
      final started = await _native.invokeMethod<int>('runElevated', {
        'file': powershell,
        'params':
            '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "${ps1.path}"',
      });
      if (started != 0) return started ?? -1;
      final deadline = DateTime.now().add(timeout);
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (done.existsSync()) {
          final text = done.readAsStringSync().trim();
          final code = int.tryParse(text);
          if (code != null) return code;
        }
      }
      return -1;
    } catch (_) {
      return -1;
    } finally {
      unawaited(Future<void>.delayed(const Duration(seconds: 2), () async {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }));
    }
  }
}
