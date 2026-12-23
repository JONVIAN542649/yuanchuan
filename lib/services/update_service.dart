import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../vault/android_keystore.dart';
import '../vault/sodium_ffi.dart';
import '../vault/update_verifier.dart';
import '../vault/windows_dpapi.dart';

/// 当前版本与构建号。发版时与 pubspec.yaml 保持一致。
const appVersion = '0.28.3';
const appBuildNumber = 79;

/// 上次自动更新失败（安装脚本带 --update-failed 重启了原传）。
bool updateFailedOnLaunch = false;

/// 刚由应用内更新启动：旧版本号（`--updated-from=x`），否则 null。
String? updatedFromVersion;

/// 被新文件顶替下来的旧文件后缀；新版启动后清理。
const _oldSuffix = '.yc_old';

/// 进程内替换时遇到被占用、改不了名的文件：退回安装脚本方案。
class _LockedFileException implements Exception {
  const _LockedFileException(this.path);
  final String path;
  @override
  String toString() => '文件被占用：$path';
}

/// 手动检查更新失败时抛出，向用户展示具体原因而不是谎报「已是最新」。
class UpdateCheckException implements Exception {
  const UpdateCheckException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ReleaseInfo {
  const ReleaseInfo({
    required this.version,
    required this.notes,
    required this.pageUrl,
    required this.assetUrl,
    required this.assetName,
    this.sha256,
    this.buildNumber,
    this.expectedSize,
    this.signedVerified = false,
    this.manifestExpiredWarning = false,
  });

  final String version;
  final String notes;
  final String pageUrl;
  final String assetUrl;
  final String assetName;

  /// 期望的包体 SHA-256（小写 hex）；为空表示发布页未提供，拒绝自动覆盖安装。
  final String? sha256;
  final int? buildNumber;
  final int? expectedSize;
  final bool signedVerified;
  final bool manifestExpiredWarning;
}

/// 应用内自更新：从 GitHub Releases 检查新版本、下载、校验哈希并安装。
///
/// 不引入 http/archive 等第三方包，避免改动 native assets 清单导致
/// Windows 打包触发 C++ 重编译。HTTP 用 dart:io HttpClient，
/// Windows 解压用系统自带 PowerShell Expand-Archive。
class UpdateService {
  UpdateService._();

  static const _channel = MethodChannel('local_file_drop/system');
  static const _repoKey = 'local_file_drop.update.repo';
  static const _skipKey = 'local_file_drop.update.skip';
  static const _lastCheckKey = 'local_file_drop.update.last_check';
  static const _checkInterval = Duration(hours: 6);

  static const defaultRepo = 'JONVIAN542649/yuanchuan';

  static Future<String?> configuredRepo() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_repoKey)?.trim() ?? '';
    // 未填写时默认本项目仓库：装上就能检查更新，不必手动配置。
    return raw.isEmpty ? defaultRepo : raw;
  }

  static Future<void> setRepo(String repo) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_repoKey, repo.trim());
  }

  static Future<bool> isSkipped(String version) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_skipKey) == version;
  }

  static Future<void> skip(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_skipKey, version);
  }

  static bool isNewerVersion(String candidate, String current) {
    List<int> parse(String value) => value
        .replaceFirst(RegExp(r'^v'), '')
        .split(RegExp(r'[+.\-]'))
        .take(3)
        .map((part) => int.tryParse(part) ?? 0)
        .toList()
      ..addAll(List.filled(3, 0));
    final a = parse(candidate);
    final b = parse(current);
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }

  /// 从 GitHub asset 的 digest 字段或独立 `.sha256` 资源解析期望哈希。
  static String? parseAssetDigest(Object? digest) {
    if (digest is! String) return null;
    final trimmed = digest.trim().toLowerCase();
    final match = RegExp(r'(?:sha256:)?([a-f0-9]{64})').firstMatch(trimmed);
    return match?.group(1);
  }

  /// 从 `*.sha256` 文件正文解析（支持 `hex` 或 `hex  filename`）。
  static String? parseSha256FileBody(String body) {
    final match =
        RegExp(r'([a-fA-F0-9]{64})').firstMatch(body.trim().split('\n').first);
    return match?.group(1)?.toLowerCase();
  }

  /// 检查更新。未配置仓库或未到检查间隔时返回 null。
  static Future<ReleaseInfo?> check({bool force = false}) async {
    final repo = await configuredRepo();
    if (repo == null) return null;
    final prefs = await SharedPreferences.getInstance();
    final last = prefs.getInt(_lastCheckKey) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - last < _checkInterval.inMilliseconds) return null;
    await prefs.setInt(_lastCheckKey, now);

    final client = HttpClient();
    try {
      Map<String, dynamic>? json;
      String? apiFailure;
      try {
        final request = await client.getUrl(
          Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
        );
        request.headers
          ..set('User-Agent', 'YuanChuan-Updater')
          ..set('Accept', 'application/vnd.github+json');
        final response =
            await request.close().timeout(const Duration(seconds: 15));
        if (response.statusCode == 200) {
          final body = await utf8.decoder.bind(response).join();
          json = jsonDecode(body) as Map<String, dynamic>;
        } else {
          await response.drain<void>();
          apiFailure = 'GitHub API 返回 HTTP ${response.statusCode}';
        }
      } catch (e) {
        apiFailure = 'GitHub API 请求异常（$e）';
      }

      if (json == null) {
        // API 超时/限流时，走 Release 页面 302 跳转地址拿最新标签（不占 API 配额）。
        final tag = await _fetchLatestTagViaRedirect(client, repo);
        if (tag == null) {
          if (!force) return null;
          throw UpdateCheckException(
              '检查更新失败：${apiFailure ?? '无法连接 GitHub'}，请检查网络后重试');
        }
        final version = tag.replaceFirst(RegExp(r'^v'), '');
        if (!isNewerVersion(version, appVersion)) return null;

        final assetName = Platform.isAndroid
            ? 'yuanchuan-$version-android.apk'
            : 'yuanchuan-$version-windows.zip';
        final baseUrl = 'https://github.com/$repo/releases/download/$tag';
        final assetUrl = '$baseUrl/$assetName';
        final digest = await _downloadSha256Text(client, '$assetUrl.sha256');
        if (digest == null) {
          if (!force) return null;
          throw UpdateCheckException(
              '发现新版本 $version，但校验文件暂未就绪，请稍后再试');
        }
        return ReleaseInfo(
          version: version,
          notes: '最新版本 $version',
          pageUrl: 'https://github.com/$repo/releases/tag/$tag',
          assetUrl: assetUrl,
          assetName: assetName,
          sha256: digest,
        );
      }

      final version =
          (json['tag_name'] as String? ?? '').replaceFirst(RegExp(r'^v'), '');
      if (version.isEmpty || !isNewerVersion(version, appVersion)) return null;

      final assets = (json['assets'] as List<dynamic>? ?? const []);
      final wanted = Platform.isAndroid ? '.apk' : '.zip';
      Map<String, dynamic>? picked;
      for (final raw in assets) {
        if (raw is! Map<String, dynamic>) continue;
        final name = (raw['name'] as String? ?? '').toLowerCase();
        if (name.endsWith(wanted)) picked = raw;
      }
      if (picked == null) {
        if (!force) return null;
        throw UpdateCheckException('已发现新版本 $version，但安装包暂未上传完成，请稍后再试');
      }
      // 校验文件必须与安装包同名（xxx.apk.sha256 / xxx.zip.sha256），
      // 避免同一 Release 里有多个 .sha256 时拿错。
      final pickedName = (picked['name'] as String).toLowerCase();
      Map<String, dynamic>? shaAsset;
      for (final raw in assets) {
        if (raw is! Map<String, dynamic>) continue;
        final name = (raw['name'] as String? ?? '').toLowerCase();
        if (name == '$pickedName.sha256') shaAsset = raw;
      }

      var digest = parseAssetDigest(picked['digest']);
      if (digest == null && shaAsset != null) {
        digest = await _downloadSha256Text(
          client,
          shaAsset['browser_download_url'] as String,
        );
      }
      // 正文里也允许写 `SHA256: <hex>`（发版说明）。
      digest ??= parseAssetDigest(json['body'] as String?);

      int? verifiedBuildNumber;
      int? verifiedSize;
      var signedVerified = false;
      var manifestExpiredWarning = false;

      Map<String, dynamic>? manifestAsset;
      Map<String, dynamic>? manifestSigAsset;
      for (final raw in assets) {
        if (raw is! Map<String, dynamic>) continue;
        final name = (raw['name'] as String? ?? '').toLowerCase();
        if (name == 'release-manifest.json') manifestAsset = raw;
        if (name == 'release-manifest.json.sig') manifestSigAsset = raw;
      }
      if (manifestAsset != null && manifestSigAsset != null) {
        final rawManifest = await _downloadRawBytes(
          client,
          manifestAsset['browser_download_url'] as String,
        );
        final rawSig = await _downloadRawBytes(
          client,
          manifestSigAsset['browser_download_url'] as String,
        );
        if (rawManifest == null || rawSig == null) {
          debugPrint('已拒绝更新：release-manifest 下载失败');
          return null;
        }
        try {
          final result = await verifySignedReleaseBytes(
            rawManifestBytes: rawManifest,
            signature64: rawSig,
            currentBuildNumber: appBuildNumber,
          );
          digest = result.asset.sha256;
          verifiedBuildNumber = result.manifest.buildNumber;
          verifiedSize = result.asset.size;
          signedVerified = true;
          manifestExpiredWarning = result.isExpiredWarning;
        } catch (error) {
          debugPrint('已拒绝更新：签名清单校验失败（$error）');
          return null;
        }
      }

      return ReleaseInfo(
        version: version,
        notes: json['body'] as String? ?? '',
        pageUrl: json['html_url'] as String? ?? '',
        assetUrl: picked['browser_download_url'] as String,
        assetName: picked['name'] as String,
        sha256: digest,
        buildNumber: verifiedBuildNumber,
        expectedSize: verifiedSize,
        signedVerified: signedVerified,
        manifestExpiredWarning: manifestExpiredWarning,
      );
    } catch (error) {
      debugPrint('检查更新失败：$error');
      if (force) {
        if (error is UpdateCheckException) rethrow;
        throw UpdateCheckException('检查更新失败：$error');
      }
      return null;
    } finally {
      client.close();
    }
  }

  /// 从 `.../releases/latest` 302 跳转的 Location 中解析标签名。
  static String? parseReleaseTagFromLocation(String? location) {
    if (location == null || location.isEmpty) return null;
    final match =
        RegExp(r'/releases/tag/([^/?#\s]+)').firstMatch(location);
    if (match == null) return null;
    final tag = Uri.decodeComponent(match.group(1)!);
    return tag.isEmpty ? null : tag;
  }

  static Future<String?> _fetchLatestTagViaRedirect(
    HttpClient client,
    String repo,
  ) async {
    try {
      final request = await client.getUrl(
        Uri.parse('https://github.com/$repo/releases/latest'),
      );
      request.followRedirects = false;
      request.headers.set('User-Agent', 'YuanChuan-Updater');
      final response =
          await request.close().timeout(const Duration(seconds: 15));
      await response.drain<void>();
      if (response.statusCode >= 300 && response.statusCode < 400) {
        return parseReleaseTagFromLocation(
          response.headers.value(HttpHeaders.locationHeader),
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _downloadSha256Text(
    HttpClient client,
    String url,
  ) async {
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.headers.set('User-Agent', 'YuanChuan-Updater');
      final response =
          await request.close().timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }
      final body = await utf8.decoder.bind(response).join();
      return parseSha256FileBody(body);
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> _downloadRawBytes(
    HttpClient client,
    String url,
  ) async {
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.headers.set('User-Agent', 'YuanChuan-Updater');
      final response =
          await request.close().timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        builder.add(chunk);
      }
      return builder.takeBytes();
    } catch (_) {
      return null;
    }
  }

  static Future<Directory> _controlledAppDir(String subDir) async {
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory(p.join(base.path, subDir));
      await dir.create(recursive: true);
      return dir;
    } catch (_) {
      final fallback = Directory(
          p.join(Directory.current.path, '.yuanchuan_runtime', subDir));
      await fallback.create(recursive: true);
      return fallback;
    }
  }

  static Future<UpdateVerificationResult> verifySignedReleaseBytes({
    required Uint8List rawManifestBytes,
    required Uint8List signature64,
    int currentBuildNumber = appBuildNumber,
    String? platformKey,
    Directory? updateStateDir,
    LocalKeyProtector? protector,
    UpdateTrustAnchors trustAnchors = UpdateTrustAnchors.defaultAnchors,
    DateTime? nowUtc,
  }) async {
    final sodium = SodiumFfi.open();
    final stateDir = updateStateDir ?? await _controlledAppDir('update_state');
    AndroidKeystoreKeyProtector? ownedAndroidProtector;
    final LocalKeyProtector resolvedProtector;
    if (protector != null) {
      resolvedProtector = protector;
    } else if (Platform.isWindows) {
      resolvedProtector = WindowsDpapiKeyProtector();
    } else if (Platform.isAndroid) {
      ownedAndroidProtector = await AndroidKeystoreKeyProtector.open(
        sodium: sodium,
        backend: MethodChannelKeystoreBackend(),
        sealedWrapKeyFile: File(p.join(stateDir.path, 'update_ks_wrap.bin')),
      );
      resolvedProtector = ownedAndroidProtector;
    } else {
      throw UnsupportedError('No LocalKeyProtector for ${Platform.operatingSystem}');
    }
    try {
      final verifier = UpdateVerifier(
        sodium: sodium,
        trustAnchors: trustAnchors,
        updateStateDir: stateDir,
        protector: resolvedProtector,
      );
      final key = platformKey ??
          (Platform.isAndroid ? 'android-arm64' : 'windows-x64');
      return verifier.verifyManifestBytes(
        rawManifestBytes: rawManifestBytes,
        signature64: signature64,
        currentBuildNumber: currentBuildNumber,
        platformKey: key,
        nowUtc: nowUtc,
      );
    } finally {
      ownedAndroidProtector?.dispose();
    }
  }

  /// 下载更新包并校验 SHA-256，返回本地路径。
  static Future<String> download(
    ReleaseInfo release, {
    void Function(double progress)? onProgress,
  }) async {
    final expected = release.sha256?.toLowerCase();
    if (expected == null || expected.length != 64) {
      throw StateError('发布页未提供 SHA-256，已拒绝下载，以免覆盖安装被篡改的包');
    }

    final cache = Platform.isAndroid
        ? await getTemporaryDirectory()
        : Directory.systemTemp;
    final directory = await cache.createTemp('yuanchuan-update-');
    await directory.create(recursive: true);
    final target = File(p.join(directory.path, p.basename(release.assetName)));

    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(release.assetUrl));
      request.headers.set('User-Agent', 'YuanChuan-Updater');
      final response =
          await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        await response.drain<void>();
        throw StateError('下载失败（HTTP ${response.statusCode}）');
      }
      final total = response.contentLength;
      final sink = target.openWrite();
      final digestSink = AccumulatorSink<Digest>();
      final hashInput = sha256.startChunkedConversion(digestSink);
      var received = 0;
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          hashInput.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress?.call(received / total);
        }
      } finally {
        await sink.close();
        hashInput.close();
      }
      final actual = digestSink.events.single.toString();
      if (release.expectedSize != null && received != release.expectedSize) {
        try {
          await target.delete();
        } catch (_) {}
        throw StateError('更新包校验失败：大小不匹配，已删除下载文件');
      }
      if (actual != expected) {
        try {
          await target.delete();
        } catch (_) {}
        throw StateError('更新包校验失败：SHA-256 不匹配，已删除下载文件');
      }
      return target.path;
    } finally {
      client.close();
    }
  }

  /// 安装更新。Windows 写一次性 PowerShell 脚本：等主进程退出后解压覆盖并重启。
  /// Android 走原生 FileProvider 拉起系统安装器。
  ///
  /// [expectedSha256] 会再次传入脚本，覆盖前复验文件哈希。
  static Future<void> install(
    String packagePath, {
    String? expectedSha256,
  }) async {
    if (!Platform.isAndroid && !Platform.isWindows) return;
    final hash = expectedSha256?.toLowerCase();
    if (hash == null || hash.length != 64) {
      throw StateError('缺少校验哈希，已拒绝覆盖安装');
    }
    // 覆盖前再算一遍，防止下载后、安装前文件被替换。
    final actual = await sha256.bind(File(packagePath).openRead()).first;
    if (actual.toString() != hash) {
      throw StateError('安装前复验失败：SHA-256 不匹配');
    }
    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('installApk', {'path': packagePath});
      return;
    }
    // 优先在进程内直接替换：不再依赖隐藏的 PowerShell 脚本（会被杀毒软件
    // 静默拦截，出错也只写进没人看得到的日志）。失败原因会直接显示在更新弹窗里。
    try {
      await _installInProcess(packagePath);
      return; // 成功时进程已退出，走不到这里
    } on _LockedFileException catch (error) {
      debugPrint('进程内替换遇到占用文件，改用安装脚本：$error');
    }
    final exe = File(Platform.resolvedExecutable);
    final targetDir = exe.parent.path;
    final script =
        File(p.join(Directory.systemTemp.path, 'yuanchuan_updater.ps1'));
    // 带 BOM 的 UTF-8：Windows PowerShell 5.1 读无 BOM 文件会按 GBK 解析。
    await script.writeAsBytes(
        [0xEF, 0xBB, 0xBF, ...utf8.encode(_windowsUpdaterScript())]);
    await Process.start(
      'powershell.exe',
      [
        // 不再用 -WindowStyle Hidden：隐藏窗口 + 绕过策略的 PowerShell
        // 最容易被杀毒软件静默拦截（0.4.9 就是这样，连日志都没生成）。
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        script.path,
        packagePath,
        targetDir,
        p.basename(exe.path),
        pid.toString(),
        hash,
      ],
      mode: ProcessStartMode.detached,
    );
    // 关键：脚本要等本进程退出才能覆盖文件。旧版只启动脚本、自己不退出，
    // 脚本干等 90 秒后覆盖失败（exe 被占用），表现为“下载完没反应”。
    // 这里留 600ms 让脚本起来，然后直接结束进程（托盘图标由系统回收）。
    await Future<void>.delayed(const Duration(milliseconds: 600));
    exit(0);
  }

  /// 解压更新包：优先系统自带 tar.exe（Win10 1803+ 支持 zip），不行再用 PowerShell。
  static Future<void> _extractZip(String zip, String to) async {
    final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final tar = p.join(systemRoot, 'System32', 'tar.exe');
    if (File(tar).existsSync()) {
      final result = await Process.run(tar, ['-xf', zip, '-C', to]);
      if (result.exitCode == 0) return;
      debugPrint('tar 解压失败（${result.exitCode}）：${result.stderr}');
    }
    final escapedZip = zip.replaceAll("'", "''");
    final escapedTo = to.replaceAll("'", "''");
    final result = await Process.run('powershell.exe', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      "Expand-Archive -LiteralPath '$escapedZip' -DestinationPath '$escapedTo' -Force",
    ]);
    if (result.exitCode != 0) {
      throw StateError('解压更新包失败：${result.stderr}');
    }
  }

  static String _describeFsError(FileSystemException error) {
    final code = error.osError?.errorCode;
    if (code == 5) {
      return '没有写入权限。原传装在需要管理员权限的目录（如 Program Files），'
          '请把整个原传文件夹移到 D 盘或用户目录下再更新';
    }
    if (code == 32 || code == 33) return '文件被其他程序占用';
    return error.osError?.message ?? error.message;
  }

  /// 进程内覆盖安装：
  /// 1. 解压到临时目录；
  /// 2. 把要替换的旧文件全部改名让位（Windows 允许给运行中的 exe/dll 改名）；
  /// 3. 放入新文件；任何一步失败都整体回滚，原版本不受影响；
  /// 4. 启动新版（新版先等本进程退出再做单实例检查），然后退出。
  static Future<void> _installInProcess(String packagePath) async {
    final exe = File(Platform.resolvedExecutable);
    final targetDir = exe.parent.path;
    final exeName = p.basename(exe.path);
    final updatesDir = await _controlledAppDir('updates');
    final staging = await updatesDir.createTemp('staging-');
    await _extractZip(packagePath, staging.path);
    var src = staging;
    final top = staging.listSync();
    if (top.length == 1 && top.first is Directory) {
      src = top.first as Directory;
    }
    if (!File(p.join(src.path, exeName)).existsSync()) {
      throw StateError('更新包里没有 $exeName');
    }
    final files = src.listSync(recursive: true).whereType<File>().toList();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final moved = <(String, String)>[];
    final written = <String>[];
    void rollback() {
      for (final path in written.reversed) {
        try {
          File(path).deleteSync();
        } catch (_) {}
      }
      for (final (original, backup) in moved.reversed) {
        try {
          File(backup).renameSync(original);
        } catch (_) {}
      }
    }

    try {
      for (final file in files) {
        final dest = p.join(targetDir, p.relative(file.path, from: src.path));
        if (!File(dest).existsSync()) continue;
        final backup = '$dest.$stamp$_oldSuffix';
        try {
          File(dest).renameSync(backup);
        } on FileSystemException catch (error) {
          final code = error.osError?.errorCode;
          if (code == 32 || code == 33) throw _LockedFileException(dest);
          throw StateError('无法替换 $dest：${_describeFsError(error)}');
        }
        moved.add((dest, backup));
      }
      for (final file in files) {
        final dest = p.join(targetDir, p.relative(file.path, from: src.path));
        try {
          Directory(p.dirname(dest)).createSync(recursive: true);
          file.copySync(dest);
        } on FileSystemException catch (error) {
          throw StateError('写入 $dest 失败：${_describeFsError(error)}');
        }
        written.add(dest);
      }
    } catch (_) {
      rollback();
      rethrow;
    }
    try {
      await Process.start(
        exe.path,
        ['--wait-pid=$pid', '--updated-from=$appVersion'],
        mode: ProcessStartMode.detached,
        workingDirectory: targetDir,
      );
    } catch (error) {
      rollback();
      throw StateError('新版本启动失败，已恢复旧版本：$error');
    }
    try {
      staging.deleteSync(recursive: true);
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 300));
    exit(0);
  }

  /// 新版启动后删掉被顶替下来的旧文件（旧进程已退出，不再占用）。
  static void cleanupAfterUpdate() {
    if (kIsWeb || !Platform.isWindows) return;
    Timer(const Duration(seconds: 3), () {
      try {
        final dir = File(Platform.resolvedExecutable).parent;
        for (final entity in dir.listSync(recursive: true)) {
          if (entity is File && entity.path.endsWith(_oldSuffix)) {
            try {
              entity.deleteSync();
            } catch (_) {}
          }
        }
        // 增量覆盖更新不会删掉新包中已移除的旧音效文件，启动时顺带清理。
        const currentWavs = {
          'dew.wav',
          'velvet.wav',
          'kalimba.wav',
          'chime.wav',
          'bubble.wav',
          'felt.wav',
        };
        final soundsDir = Directory(p.join(dir.path, 'sounds'));
        if (soundsDir.existsSync()) {
          for (final entity in soundsDir.listSync()) {
            if (entity is File &&
                entity.path.toLowerCase().endsWith('.wav') &&
                !currentWavs.contains(p.basename(entity.path).toLowerCase())) {
              try {
                entity.deleteSync();
              } catch (_) {}
            }
          }
        }
      } catch (_) {}
    });
  }

  static String _windowsUpdaterScript() => r'''
param([string]$Zip, [string]$Target, [string]$Exe, [int]$AppPid, [string]$ExpectedSha256)
$ErrorActionPreference = 'Stop'
$log = Join-Path $env:TEMP 'yuanchuan_update.log'
function Log([string]$text) { "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $text" | Out-File $log -Append -Encoding utf8 }
"" | Out-File $log -Encoding utf8
Log "start: $Zip -> $Target"
$ok = $false
try {
  $actual = (Get-FileHash -Algorithm SHA256 -Path $Zip).Hash.ToLowerInvariant()
  if ($actual -ne $ExpectedSha256.ToLowerInvariant()) { throw "sha256 mismatch: $actual" }
  $deadline = (Get-Date).AddSeconds(20)
  while ((Get-Process -Id $AppPid -ErrorAction SilentlyContinue) -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 200
  }
  Stop-Process -Id $AppPid -Force -ErrorAction SilentlyContinue
  # Also kill any other copy running from the target folder.
  Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($Exe)) -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith($Target, [StringComparison]::OrdinalIgnoreCase) } |
    Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 800
  $extract = Join-Path $env:TEMP 'yuanchuan_update_extract'
  if (Test-Path $extract) { Remove-Item $extract -Recurse -Force }
  Expand-Archive -Path $Zip -DestinationPath $extract -Force
  $src = $extract
  $items = @(Get-ChildItem -Force $extract)
  if ($items.Count -eq 1 -and $items[0].PSIsContainer) { $src = $items[0].FullName }
  if (-not (Test-Path (Join-Path $src $Exe))) { throw "package has no $Exe" }
  # robocopy merges folders correctly. Copy-Item -Recurse into an existing
  # 'data' folder could nest it as data\data, leaving the old app.so in place:
  # the app restarted but was still the old version.
  & robocopy $src $Target /E /IS /IT /R:15 /W:1 /NFL /NDL /NJH /NP | Out-Null
  $code = $LASTEXITCODE
  Log "robocopy exit $code"
  if ($code -ge 8) { throw "copy failed, robocopy exit $code" }
  $newSo = Join-Path $src 'data\app.so'
  $oldSo = Join-Path $Target 'data\app.so'
  if ((Test-Path $newSo) -and (-not (Test-Path $oldSo) -or (Get-FileHash $newSo).Hash -ne (Get-FileHash $oldSo).Hash)) {
    throw 'app.so was not replaced'
  }
  $ok = $true
  Log 'done'
} catch {
  Log "FAILED: $_"
}
if ($ok) {
  Start-Process -FilePath (Join-Path $Target $Exe)
} else {
  Start-Process -FilePath (Join-Path $Target $Exe) -ArgumentList '--update-failed'
}
''';
}
