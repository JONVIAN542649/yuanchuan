import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// 远程桌面（电脑端）：内置 Apollo 0.4.6（GPL-3.0，源码见
/// https://github.com/ClassicOldSong/Apollo/tree/v0.4.6），原传负责：
///
/// 1. 安装：随原传一起打包的官方安装包，静默安装（一次 UAC 授权，含虚拟显示器驱动）；
/// 2. 配置：自动写好 NVENC、只允许局域网、账号密码（随机生成，存在本机）；
/// 3. 运行：Apollo 装好后作为 Windows 服务常驻，原传只负责检查和拉起；
/// 4. 配对：手机通过原传已有的加密通道发来 4 位 PIN，原传调用 Apollo 的
///    本地接口（/api/login → /api/pin）自动填入，不用到电脑前输入。
class RemoteDesktopService {
  RemoteDesktopService._();

  static final instance = RemoteDesktopService._();

  /// 内置的 Apollo 版本与官方安装包校验值（下载自 GitHub Releases）。
  static const apolloVersion = '0.4.6';
  static const installerName = 'Apollo-0.4.6.exe';
  static const installerSha256 =
      '42b2aefaacb3474511517a56b96ee9f0517f30ac38b5dd2fda9fd5b478f5021a';

  static const _userKey = 'local_file_drop.remote.user';
  static const _passKey = 'local_file_drop.remote.pass';
  static const webPort = 47990;

  /// Apollo 的默认安装目录。
  static String get installDir {
    final programFiles =
        Platform.environment['ProgramFiles'] ?? r'C:\Program Files';
    return p.join(programFiles, 'Apollo');
  }

  static String get _exe => p.join(installDir, 'sunshine.exe');
  static String get _configDir => p.join(installDir, 'config');
  static String get _configFile => p.join(_configDir, 'sunshine.conf');

  /// 随原传一起放在 exe 旁边的安装包。
  static String get bundledInstaller => p.join(
      File(Platform.resolvedExecutable).parent.path, 'remote', installerName);

  bool get supported => !kIsWeb && Platform.isWindows;

  bool get installed => supported && File(_exe).existsSync();

  bool get installerAvailable => File(bundledInstaller).existsSync();

  /// 状态文字（设置页显示用）。
  Future<RemoteStatus> status() async {
    if (!supported) return RemoteStatus.unsupported;
    if (!installed) {
      return installerAvailable
          ? RemoteStatus.notInstalled
          : RemoteStatus.installerMissing;
    }
    return await _webAlive() ? RemoteStatus.running : RemoteStatus.stopped;
  }

  Future<bool> _webAlive() async {
    try {
      final socket = await Socket.connect('127.0.0.1', webPort,
          timeout: const Duration(milliseconds: 800));
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  // ───────────── 安装 ─────────────

  /// 静默安装（弹一次 Windows 授权）。装完自动写配置并启动。
  /// 返回 null 表示成功，否则是失败原因。
  Future<String?> install() async {
    if (!supported) return '只支持 Windows';
    final installer = File(bundledInstaller);
    if (!installer.existsSync()) {
      return '安装包缺失：$bundledInstaller\n请重新安装原传';
    }
    final actual =
        (await sha256.bind(installer.openRead()).first).toString();
    if (actual != installerSha256) {
      return '安装包校验失败，可能已损坏，请重新安装原传';
    }
    final creds = await _credentials();
    // 一次提权里做完：静默安装 → 停服务 → 写配置 → 设账号 → 启服务。
    final script = StringBuffer()
      ..writeln("\$ErrorActionPreference = 'Continue'")
      ..writeln(
          "\$p = Start-Process -FilePath '${_ps(installer.path)}' -ArgumentList '/S' -Wait -PassThru")
      ..writeln('if (\$p.ExitCode -ne 0) { \$global:LASTEXITCODE = \$p.ExitCode; return }')
      ..writeln(_writeConfigScript())
      ..writeln(
          "& '${_ps(_exe)}' --creds '${_ps(creds.$1)}' '${_ps(creds.$2)}' | Out-Null")
      ..writeln(_serviceSetupScript)
      ..writeln("Stop-Service -Name 'ApolloService' -ErrorAction SilentlyContinue")
      ..writeln('\$global:LASTEXITCODE = 0');
    final code = await _runElevated(script.toString(),
        timeout: const Duration(minutes: 5));
    if (code == 1223) return '没有授权（在 Windows 弹窗里点了“否”）';
    if (code != 0) return '安装失败（代码 $code）';
    if (!installed) return '安装程序已运行，但没有找到 Apollo，请重试';
    // 服务起来需要一点时间。
    for (var i = 0; i < 20 && !await _webAlive(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return null;
  }

  /// 重新写入原传需要的配置（已安装但被改乱时用）。
  Future<String?> repair() async {
    if (!installed) return '还没有安装';
    final creds = await _credentials();
    final script = StringBuffer()
      ..writeln("Stop-Service -Name 'ApolloService' -ErrorAction SilentlyContinue")
      ..writeln(_writeConfigScript())
      ..writeln(
          "& '${_ps(_exe)}' --creds '${_ps(creds.$1)}' '${_ps(creds.$2)}' | Out-Null")
      ..writeln(_serviceSetupScript)
      ..writeln('\$global:LASTEXITCODE = 0');
    final code = await _runElevated(script.toString());
    if (code == 1223) return '没有授权';
    return code == 0 ? null : '修复失败（代码 $code）';
  }

  /// 原传要的配置：NVENC 编码、只允许局域网访问网页、主机名用原传里的名字。
  String _writeConfigScript() {
    final lines = [
      'sunshine_name = ${_safeName()}',
      'encoder = nvenc',
      'origin_web_ui_allowed = pc',
      'min_log_level = info',
    ];
    final body = lines.join('`r`n');
    return [
      "New-Item -ItemType Directory -Force -Path '${_ps(_configDir)}' | Out-Null",
      "\$conf = '${_ps(_configFile)}'",
      // 保留用户在 Apollo 里改过的其它设置，只覆盖我们关心的几项。
      "\$keep = @()",
      "if (Test-Path \$conf) { \$keep = Get-Content \$conf | Where-Object { \$_ -notmatch '^(sunshine_name|encoder|origin_web_ui_allowed|min_log_level)\\s*=' } }",
      "\$new = \"$body\" -split '`r`n'",
      "Set-Content -Path \$conf -Value (\$keep + \$new) -Encoding UTF8",
    ].join('\n');
  }

  String? hostName;

  String _safeName() {
    final name = (hostName ?? Platform.localHostname).trim();
    final cleaned = name.replaceAll(RegExp(r'[\r\n=]'), ' ');
    return cleaned.isEmpty ? 'YuanChuan' : cleaned;
  }

  /// 网页账号密码：第一次随机生成，存在本机，之后一直用它。
  Future<(String, String)> _credentials() async {
    final preferences = await SharedPreferences.getInstance();
    var user = preferences.getString(_userKey);
    var pass = preferences.getString(_passKey);
    if (user == null || pass == null) {
      final random = Random.secure();
      String token(int length) => List.generate(
          length,
          (_) => 'abcdefghjkmnpqrstuvwxyz23456789'[
              random.nextInt(31)]).join();
      user = 'yc_${token(6)}';
      pass = token(24);
      await preferences.setString(_userKey, user);
      await preferences.setString(_passKey, pass);
    }
    return (user, pass);
  }

  // ───────────── 运行 ─────────────

  /// 服务改成“手动启动”（不开机自启），并允许普通用户开关它：
  /// 以后在原传里点“开启 / 关闭”不再弹管理员确认。
  static const _serviceSetupScript =
      "sc.exe config ApolloService start= demand | Out-Null\r\n"
      "sc.exe sdset ApolloService 'D:(A;;CCLCSWRPWPDTLOCRRC;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCSWLOCRRC;;;IU)(A;;CCLCSWLOCRRC;;;SU)(A;;CCLCSWRPWPDTLOCRRC;;;AU)' | Out-Null";

  /// 开启远程桌面服务。返回 null 表示成功。
  Future<String?> start() async {
    if (!installed) return '还没有安装远程桌面组件';
    if (await _webAlive()) return null;
    final result = await _sc(['start', 'ApolloService']);
    if (result == 5) {
      return '没有权限开启服务：点一次下面的“修复”（只需授权一次），以后就能直接开关';
    }
    for (var i = 0; i < 30; i++) {
      if (await _webAlive()) return null;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return '服务没能启动（代码 $result），点“修复”试试';
  }

  /// 关闭远程桌面服务。
  Future<String?> stop() async {
    if (!installed) return null;
    final result = await _sc(['stop', 'ApolloService']);
    if (result == 5) return '没有权限关闭服务：点一次“修复”后就能直接开关';
    for (var i = 0; i < 20; i++) {
      if (!await _webAlive()) return null;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return null;
  }

  Future<int> _sc(List<String> args) async {
    try {
      final result = await Process.run('sc.exe', args)
          .timeout(const Duration(seconds: 10));
      final out = '${result.stdout}${result.stderr}';
      // 1056 = 已经在运行，1062 = 本来就没运行，都算成功。
      if (out.contains('1056') || out.contains('1062')) return 0;
      if (out.contains(' 5:') || out.contains('拒绝') || out.contains('denied')) {
        return 5;
      }
      return result.exitCode;
    } catch (_) {
      return -1;
    }
  }

  /// 手机来要配对时：服务没开就直接告诉对方，不再偷偷拉起。
  Future<String?> _requireRunning() async {
    if (!installed) return '电脑上还没有安装远程桌面组件';
    if (await _webAlive()) return null;
    return '电脑上的远程桌面没有开启：在电脑原传左侧“远程桌面”页里点“开启”';
  }

  // ───────────── 自动配对 ─────────────

  /// 手机通过原传发来的 PIN：登录 Apollo 网页接口，提交 PIN。
  /// 返回 null 表示成功。
  Future<String?> submitPin(String pin, String deviceName) async {
    if (!installed) return '电脑上还没有安装远程桌面组件';
    if (!RegExp(r'^\d{4}$').hasMatch(pin)) return 'PIN 格式不对';
    final notRunning = await _requireRunning();
    if (notRunning != null) return notRunning;
    final creds = await _credentials();
    final client = HttpClient()
      // Apollo 用的是自签名证书，而且只连本机 127.0.0.1。
      ..badCertificateCallback = (cert, host, port) => host == '127.0.0.1';
    try {
      final login = await _post(client, '/api/login',
          {'username': creds.$1, 'password': creds.$2});
      if (login.statusCode == 401) {
        return '远程桌面组件的登录信息不对，请在设置里点“修复”';
      }
      final cookie = login.headers['set-cookie']
          ?.map((c) => c.split(';').first)
          .firstWhere((c) => c.startsWith('auth='), orElse: () => '');
      if (cookie == null || cookie.isEmpty) return '登录远程桌面组件失败';
      final result = await _post(
          client, '/api/pin', {'pin': pin, 'name': deviceName},
          cookie: cookie);
      final body = await utf8.decoder.bind(result).join();
      final json = jsonDecode(body);
      if (json is Map && json['status'] == true) return null;
      return 'PIN 不对或已过期，请在手机上重新点一次';
    } catch (error) {
      return '连接远程桌面组件失败：$error';
    } finally {
      client.close(force: true);
    }
  }

  /// 让 Apollo 生成一次性配对口令（3 分钟有效），返回 (otp, 口令)。
  /// 手机拿到后用 art:// 链接拉起 Artemis，全自动配对，不用输 PIN。
  Future<({String? otp, String? passphrase, String? error})> requestOtp(
      String deviceName) async {
    if (!installed) {
      return (otp: null, passphrase: null, error: '电脑上还没有安装远程桌面组件（电脑原传 设置 → 远程桌面 → 安装）');
    }
    final notRunning = await _requireRunning();
    if (notRunning != null) {
      return (otp: null, passphrase: null, error: notRunning);
    }
    final creds = await _credentials();
    final random = Random.secure();
    final passphrase =
        List.generate(8, (_) => random.nextInt(10).toString()).join();
    final client = HttpClient()
      ..badCertificateCallback = (cert, host, port) => host == '127.0.0.1';
    try {
      final login = await _post(client, '/api/login',
          {'username': creds.$1, 'password': creds.$2});
      if (login.statusCode == 401) {
        return (otp: null, passphrase: null, error: '远程桌面组件登录失败，请在电脑设置里点“修复”');
      }
      final cookie = login.headers['set-cookie']
          ?.map((c) => c.split(';').first)
          .firstWhere((c) => c.startsWith('auth='), orElse: () => '');
      if (cookie == null || cookie.isEmpty) {
        return (otp: null, passphrase: null, error: '登录远程桌面组件失败');
      }
      // /api/otp 在 Apollo 里是 GET，但要带 JSON 正文。
      final request = await client
          .openUrl('GET', Uri.parse('https://127.0.0.1:$webPort/api/otp'))
          .timeout(const Duration(seconds: 5));
      request.headers.contentType = ContentType.json;
      request.headers.set('Cookie', cookie);
      request.write(jsonEncode({'passphrase': passphrase, 'deviceName': deviceName}));
      final response = await request.close().timeout(const Duration(seconds: 8));
      final json = jsonDecode(await utf8.decoder.bind(response).join());
      if (json is Map && json['status'] == true && json['otp'] is String) {
        return (otp: json['otp'] as String, passphrase: passphrase, error: null);
      }
      return (otp: null, passphrase: null, error: '生成配对口令失败');
    } catch (error) {
      return (otp: null, passphrase: null, error: '连接远程桌面组件失败：$error');
    } finally {
      client.close(force: true);
    }
  }

  Future<HttpClientResponse> _post(
      HttpClient client, String path, Map<String, Object?> body,
      {String? cookie}) async {
    final request = await client
        .postUrl(Uri.parse('https://127.0.0.1:$webPort$path'))
        .timeout(const Duration(seconds: 5));
    request.headers.contentType = ContentType.json;
    if (cookie != null) request.headers.set('Cookie', cookie);
    request.write(jsonEncode(body));
    return request.close().timeout(const Duration(seconds: 8));
  }

  // ───────────── 工具 ─────────────

  static String _ps(String text) => text.replaceAll("'", "''");

  /// 通过 UAC 以管理员身份跑一段 PowerShell；返回退出码（1223 = 用户拒绝）。
  static const _native = MethodChannel('yuanchuan/native');

  /// 以管理员身份跑一段 PowerShell，只弹一次 UAC；返回退出码（1223 = 用户拒绝）。
  /// 脚本写成带 BOM 的 UTF-8 .ps1 文件（中文路径不乱码），由原生代码直接提权运行，
  /// 结束时把退出码写进 .done 文件，这边轮询。
  static Future<int> _runElevated(String script,
      {Duration timeout = const Duration(minutes: 2)}) async {
    final dir = await Directory.systemTemp.createTemp('yuanchuan-remote-');
    final ps1 = File(p.join(dir.path, 'setup.ps1'));
    final done = File(p.join(dir.path, 'setup.done'));
    final wrapped = '\$code = 0\r\n'
        'try {\r\n& {\r\n$script\r\n}\r\n\$code = \$LASTEXITCODE; if (\$code -eq \$null) { \$code = 0 }\r\n'
        '} catch { \$code = 1 }\r\n'
        "Set-Content -LiteralPath '${_ps(done.path)}' -Value \$code -Encoding ASCII\r\n";
    await ps1.writeAsBytes([0xEF, 0xBB, 0xBF, ...utf8.encode(wrapped)]);
    final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final powershell =
        p.join(systemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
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
          return int.tryParse(text) ?? 0;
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

  static List<int> _utf16le(String text) {
    final bytes = <int>[];
    for (final unit in text.codeUnits) {
      bytes
        ..add(unit & 0xff)
        ..add(unit >> 8);
    }
    return bytes;
  }
}

enum RemoteStatus {
  unsupported('当前系统不支持'),
  installerMissing('安装包缺失'),
  notInstalled('未安装'),
  stopped('已安装，未运行'),
  running('运行中');

  const RemoteStatus(this.label);

  final String label;
}
