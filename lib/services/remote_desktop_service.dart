import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'dart:ffi';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:win32/win32.dart' as win;

import 'remote_cursor.dart';

class RemoteDesktopService extends ChangeNotifier {
  RemoteDesktopService._();
  static final instance = RemoteDesktopService._();
  static const webPort = 47990;
  static const supportedFps = [60, 90, 120];
  static const supportedHeights = [720, 1080];
  static const _fpsKey = 'remote.fps';
  static const _heightKey = 'remote.height';
  static const _lastDeviceKey = 'remote.lastDevice';

  String? hostName;
  String? allowedDevice;
  String? lastDeviceId;
  int targetFps = 90;
  int targetHeight = 1080;
  int get targetWidth => targetHeight == 720 ? 1280 : 1920;
  bool _prefsLoaded = false;

  Process? _process;
  Process? _credsProcess;
  int _job = 0;
  bool busy = false;
  bool get running => _process != null && !busy && allowedDevice != null;
  String? error;
  String _password = '';
  int _generation = 0;

  /// 启动时只读检查到的旧版残留标记；有标记才在界面上提供「恢复系统光标」。
  bool legacyCursorMarker = false;

  /// 内置远控组件（Apollo）是否带光标外观补丁；null 表示尚未启动检查。
  bool? cursorAppearanceSupported;
  String? cursorAppearanceReason;

  Future<void> loadPrefs({bool force = false}) async {
    legacyCursorMarker = RemoteCursor.hasLegacyMarker();
    if (_prefsLoaded && !force) return;
    _prefsLoaded = true;
    final prefs = await SharedPreferences.getInstance();
    final fps = prefs.getInt(_fpsKey);
    targetFps = supportedFps.contains(fps) ? fps! : 90;
    final height = prefs.getInt(_heightKey);
    targetHeight = supportedHeights.contains(height) ? height! : 1080;
    final savedDevice = prefs.getString(_lastDeviceKey);
    lastDeviceId =
        (savedDevice != null && savedDevice.isNotEmpty) ? savedDevice : null;
    notifyListeners();
  }

  Future<void> setTargetFps(int fps) async {
    if (!supportedFps.contains(fps) || targetFps == fps) return;
    targetFps = fps;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_fpsKey, fps);
  }

  Future<void> setTargetHeight(int height) async {
    if (!supportedHeights.contains(height) || targetHeight == height) return;
    targetHeight = height;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_heightKey, height);
  }

  Future<void> setLastDevice(String deviceId) async {
    if (deviceId.isEmpty || lastDeviceId == deviceId) return;
    lastDeviceId = deviceId;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastDeviceKey, deviceId);
  }

  static String? resolveDefaultDevice({
    required List<({String id, bool online})> devices,
    String? runningDeviceId,
    String? manualSelection,
    String? lastDeviceId,
  }) {
    if (devices.isEmpty) return null;
    bool exists(String? id) => id != null && devices.any((d) => d.id == id);
    if (exists(runningDeviceId)) return runningDeviceId;
    if (exists(manualSelection)) return manualSelection;
    if (exists(lastDeviceId) &&
        devices.firstWhere((d) => d.id == lastDeviceId).online) {
      return lastDeviceId;
    }
    for (final d in devices) {
      if (d.online) return d.id;
    }
    if (exists(lastDeviceId)) return lastDeviceId;
    return devices.first.id;
  }

  // Win64 JOBOBJECT_EXTENDED_LIMIT_INFORMATION, LimitFlags at offset 16.
  // Closing the last job handle also stops Apollo on app crash or update.
  int _createJob(Process child) {
    final handle = win.OpenProcess(0x0101, 0, child.pid);
    final limits = calloc<Uint32>(36);
    final job = win.CreateJobObject(nullptr, nullptr);
    try {
      limits[4] = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
      if (job == 0 ||
          handle == 0 ||
          win.SetInformationJobObject(job, 9, limits, 144) == 0 ||
          win.AssignProcessToJobObject(job, handle) == 0) {
        throw StateError('无法绑定远控进程，已停止');
      }
      return job;
    } catch (_) {
      if (job != 0) win.CloseHandle(job);
      rethrow;
    } finally {
      calloc.free(limits);
      if (handle != 0) win.CloseHandle(handle);
    }
  }

  void _attach(Process child) {
    _job = _createJob(child);
  }

  @visibleForTesting
  bool get hasCredsProcess => _credsProcess != null;

  static Future<List<int>> _readProcessBytes(Stream<List<int>> stream) async {
    final bytes = <int>[];
    try {
      await for (final chunk in stream) {
        bytes.addAll(chunk);
      }
    } catch (_) {
      // 进程被终止时管道可能提前断开，保留已读到的字节。
    }
    return bytes;
  }

  /// 执行 `--creds` 初始化：独立追踪进程句柄，支持超时强杀与 stop() 取消。
  @visibleForTesting
  Future<ProcessResult> runCredsSetup(
    String executable,
    List<String> arguments, {
    required String workingDirectory,
    Map<String, String>? environment,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final process = await Process.start(
      executable,
      arguments,
      environment: environment,
      workingDirectory: workingDirectory,
    );
    _credsProcess = process;
    var jobHandle = 0;
    try {
      if (Platform.isWindows) {
        jobHandle = _createJob(process);
      }
      final stdoutFuture = _readProcessBytes(process.stdout);
      final stderrFuture = _readProcessBytes(process.stderr);
      final exitCode = await process.exitCode.timeout(
        timeout,
        onTimeout: () {
          process.kill();
          throw TimeoutException('初始化内置远控超时', timeout);
        },
      );
      // 即使 --creds 拉起了继承管道句柄的子进程，也不让读取永久挂起。
      final out = await stdoutFuture.timeout(
        const Duration(milliseconds: 1500),
        onTimeout: () => <int>[],
      );
      final err = await stderrFuture.timeout(
        const Duration(milliseconds: 1500),
        onTimeout: () => <int>[],
      );
      return ProcessResult(process.pid, exitCode, out, err);
    } catch (_) {
      process.kill();
      rethrow;
    } finally {
      if (identical(_credsProcess, process)) {
        _credsProcess = null;
      }
      // Job 带 KILL_ON_JOB_CLOSE：若进程尚未完全退出，关闭句柄会兜底回收。
      if (jobHandle != 0) {
        win.CloseHandle(jobHandle);
      }
    }
  }

  /// 仅由「恢复系统光标」按钮调用；成功后才清除标记，失败保留以便重试。
  bool restoreLegacySystemCursors() {
    final restored = RemoteCursor.restoreSystemCursors();
    legacyCursorMarker = RemoteCursor.hasLegacyMarker();
    notifyListeners();
    return restored;
  }

  @visibleForTesting
  static String buildSunshineConfig(String safeName) => [
        'origin_web_ui_allowed = pc',
        'address_family = ipv4',
        'upnp = disabled',
        // 新运行时编译期已关闭 SUNSHINE_TRAY；此项兼容本地旧运行时。
        'hide_tray_controls = enabled',
        // 托盘真隐藏靠运行时编译期 SUNSHINE_TRAY=0（无头版），不在配置里
        // 伪造不存在的选项，也不靠启动后扫删图标的事后补救。
        // 同理，不要弹"有新预发布版本"这种带着 Sunshine/Apollo 字样的提示。
        'notify_pre_releases = disabled',
        // Apollo selects the hardware encoder compatible with the display adapter.
        // Force DXGI Desktop Duplication so the patched stream cursor compositor attaches.
        'capture = ddx',
        'qsv_preset = veryfast',
        'nvenc_preset = 1',
        'min_threads = 2',
        'lan_encryption_mode = 1',
        'file_state = yuan_state.json',
        'sunshine_name = $safeName',
      ].join('\n');

  static const _apolloEnvironment = {
    'YUANCHUAN_STREAM_CURSOR': '1',
    'YUANCHUAN_NO_TRAY': '1',
  };

  void stop() {
    _generation++;
    final creds = _credsProcess;
    _credsProcess = null;
    final child = _process;
    _process = null;
    allowedDevice = null;
    _password = '';
    if (_job != 0) win.CloseHandle(_job);
    _job = 0;
    creds?.kill();
    child?.kill();
    notifyListeners();
  }

  Future<void> warmUp() => _launch(null);
  Future<void> start(String device) => _launch(device);
  Future<void> _launch(String? device) async {
    if (busy || running || !Platform.isWindows) return;
    if (_process != null) {
      if (device != null) {
        allowedDevice = device;
        unawaited(setLastDevice(device));
        notifyListeners();
      }
      return;
    }
    busy = true;
    error = null;
    allowedDevice = device;
    if (device != null) unawaited(setLastDevice(device));
    final generation = ++_generation;
    notifyListeners();
    try {
      if (await _webAlive()) {
        throw StateError('远控端口已被占用，请先退出独立运行的 Apollo 或 Sunshine');
      }
      final source =
          Directory(p.join(p.dirname(Platform.resolvedExecutable), 'remote'));
      final dir =
          p.join(Platform.environment['LOCALAPPDATA']!, 'YuanChuan', 'Apollo');
      final config = p.join(dir, 'config');
      await Directory(config).create(recursive: true);
      // Keep credentials and pairing state out of the installation directory.
      final exeSource = File(p.join(source.path, 'sunshine.exe'));
      // 强制核对内置组件是否带光标外观补丁：没有补丁就直说，不让菜单白藏。
      final sourcePatched = await hasCursorPatchMarker(exeSource.path);
      cursorAppearanceSupported = sourcePatched;
      cursorAppearanceReason =
          sourcePatched ? '内置组件已包含光标外观补丁' : '内置组件缺少光标外观补丁，请用完整安装包覆盖安装';
      await syncRuntimeCache(source, Directory(dir));
      if (generation != _generation) return;
      final exe = p.join(dir, 'sunshine.exe');
      final state = File(p.join(config, 'yuan_state.json'));
      if (await state.exists()) await state.delete();
      await File(p.join(config, 'sunshine.conf'))
          .writeAsString(buildSunshineConfig(_safeName()));
      await File(p.join(config, 'apps.json')).writeAsString(
        jsonEncode({
          'env': {},
          'apps': [
            {
              'name': 'Desktop',
              'image-path': 'desktop.png',
              'allow-client-commands': false,
            },
          ],
        }),
      );
      final random = Random.secure();
      _password = base64Url.encode(
        List.generate(30, (_) => random.nextInt(256)),
      );
      final setup = await runCredsSetup(
        exe,
        ['--creds', 'yuan', _password],
        environment: _apolloEnvironment,
        workingDirectory: dir,
      );
      if (generation != _generation) return;
      if (setup.exitCode != 0 || !await state.exists()) {
        if (setup.stderr is List<int>) {
          debugPrint(
            'Apollo --creds 退出码 ${setup.exitCode}：'
            '${utf8.decode(setup.stderr as List<int>, allowMalformed: true)}',
          );
        }
        throw StateError('初始化内置远控失败（退出码 ${setup.exitCode}）');
      }
      if (generation != _generation) return;
      final child = await Process.start(
        exe,
        [],
        workingDirectory: dir,
        environment: _apolloEnvironment,
      );
      if (generation != _generation) {
        child.kill();
        return;
      }
      _process = child;
      _attach(child);
      unawaited(child.stdout.drain<void>());
      unawaited(child.stderr.drain<void>());
      unawaited(
        child.exitCode.then((code) {
          if (_process == child) {
            error = '远控已退出（$code），请检查屏幕、显卡和端口占用';
            stop();
          }
        }),
      );
      for (var i = 0; i < 60; i++) {
        if (_process != child) return;
        if (await _webAlive()) {
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
      throw StateError('启动超时，请检查显示器与显卡驱动');
    } catch (e) {
      if (generation != _generation) return;
      debugPrint('远控启动失败：$e');
      error = e is StateError
          ? e.message
          : e is TimeoutException
              ? '初始化内置远控超时，请稍后重试'
              : '无法启动内置远控，请检查文件和目录权限';
      stop();
    } finally {
      busy = false;
      notifyListeners();
    }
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

  String _safeName() {
    final name = (hostName ?? Platform.localHostname).trim();
    final cleaned = name.replaceAll(RegExp(r'[\r\n=]'), ' ');
    return cleaned.isEmpty ? 'YuanChuan' : cleaned;
  }

  Future<
      ({
        String? otp,
        String? passphrase,
        String? error,
        int? fps,
        int? width,
        int? height
      })> requestOtp(String deviceId, String deviceName) async {
    if (!running || allowedDevice != deviceId) {
      return (
        otp: null,
        passphrase: null,
        error: '请在电脑原传的远程桌面中选择这台手机并开启',
        fps: null,
        width: null,
        height: null,
      );
    }
    final generation = _generation;
    final random = Random.secure();
    final passphrase =
        List.generate(24, (_) => random.nextInt(10).toString()).join();
    final client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
    client.badCertificateCallback =
        (cert, host, port) => host == '127.0.0.1' && port == webPort;
    try {
      final login = await _post(
          client, '/api/login', {'username': 'yuan', 'password': _password});
      await login.drain<void>().timeout(const Duration(seconds: 5));
      if (login.statusCode == 401) {
        return (
          otp: null,
          passphrase: null,
          error: '远程桌面组件登录失败，请重新开启远程桌面',
          fps: null,
          width: null,
          height: null,
        );
      }
      final cookie = login.headers['set-cookie']
          ?.map((c) => c.split(';').first)
          .firstWhere((c) => c.startsWith('auth='), orElse: () => '');
      if (cookie == null || cookie.isEmpty) {
        return (
          otp: null,
          passphrase: null,
          error: '登录远程桌面组件失败',
          fps: null,
          width: null,
          height: null,
        );
      }
      final response = await _post(client, '/api/otp',
          {'passphrase': passphrase, 'deviceName': deviceName},
          cookie: cookie);
      final json = jsonDecode(await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 5)));
      if (_generation == generation &&
          json is Map &&
          json['status'] == true &&
          json['otp'] is String &&
          RegExp(r'^\d{4}$').hasMatch(json['otp'] as String)) {
        return (
          otp: json['otp'] as String,
          passphrase: passphrase,
          error: null,
          fps: targetFps,
          width: targetWidth,
          height: targetHeight,
        );
      }
      return (
        otp: null,
        passphrase: null,
        error: '生成配对口令失败',
        fps: null,
        width: null,
        height: null,
      );
    } catch (error) {
      return (
        otp: null,
        passphrase: null,
        error: '连接远程桌面组件失败：$error',
        fps: null,
        width: null,
        height: null,
      );
    } finally {
      client.close(force: true);
    }
  }

  static Future<List<File>> _runtimeSourceFiles(Directory sourceDir) async {
    if (!await File(p.join(sourceDir.path, 'sunshine.exe')).exists()) {
      throw StateError('内置远控目录缺少 sunshine.exe');
    }
    final files = <File>[];
    await for (final entry
        in sourceDir.list(recursive: true, followLinks: false)) {
      if (entry is! File) continue;
      final parts = p.split(p.relative(entry.path, from: sourceDir.path));
      final rel = parts.join('/');
      if (rel == 'sunshine.exe' ||
          (parts.length == 1 && rel.toLowerCase().endsWith('.dll')) ||
          parts.first == 'assets') {
        files.add(entry);
      }
    }
    files.sort((a, b) {
      final ra =
          p.relative(a.path, from: sourceDir.path).replaceAll('\\', '/');
      final rb =
          p.relative(b.path, from: sourceDir.path).replaceAll('\\', '/');
      return ra.compareTo(rb);
    });
    return files;
  }

  static Future<String> _stampForFiles(
      List<File> files, Directory sourceDir) async {
    final buffer = StringBuffer('apollo-headless-runtime-v2\n');
    for (final file in files) {
      final rel =
          p.relative(file.path, from: sourceDir.path).replaceAll('\\', '/');
      final digest = await sha256.bind(file.openRead()).first;
      buffer.writeln('$rel:$digest');
    }
    return sha256.convert(utf8.encode(buffer.toString())).toString();
  }

  /// 按打包源文件的实际字节内容计算指纹，与 app 版本号、mtime、大小无关。
  @visibleForTesting
  static Future<String> computeRuntimeStamp(Directory sourceDir) async {
    final files = await _runtimeSourceFiles(sourceDir);
    return _stampForFiles(files, sourceDir);
  }

  /// 旧版同步曾用「整批文件改名为 .yc-bak-<token> 再改回」的换名风暴，
  /// 被火绒行为监控判为勒索软件特征（ADV:Ransom/Genalocker.A）。
  /// 本实现连根拔除该方案，只做两件事：
  /// 1. 启动先自愈：把旧版残留的 .yc-bak-<token> 文件在原文件缺失时改名还原，
  ///    原文件已在的残留与 .yc-tmp-<token> 半成品直接删除；
  /// 2. 逐文件 SHA-256 比对：哈希一致完全跳过；不一致的单个文件先写同目录
  ///    临时文件，再用 rename 原子替换（MoveFileEx REPLACE_EXISTING 语义），
  ///    绝不先把原文件改名让位。单个文件替换失败（如旧进程占用）只跳过该
  ///    文件且不写 stamp，下次启动重试，不回滚、不连累其他文件。
  @visibleForTesting
  static Future<void> syncRuntimeCache(
    Directory sourceDir,
    Directory targetDir, {
    bool checkCursorPatch = true,
  }) async {
    await _healLegacyRenameResidue(targetDir);
    final files = await _runtimeSourceFiles(sourceDir);
    final stamp = await _stampForFiles(files, sourceDir);
    final stampFile = File(p.join(targetDir.path, '.runtime_stamp'));
    final targetExe = File(p.join(targetDir.path, 'sunshine.exe'));
    String targetPath(File src) =>
        p.join(targetDir.path, p.relative(src.path, from: sourceDir.path));

    var upToDate = await stampFile.exists() &&
        await stampFile.readAsString() == stamp &&
        await targetExe.exists();
    if (upToDate) {
      for (final src in files) {
        if (!await File(targetPath(src)).exists()) {
          upToDate = false;
          break;
        }
      }
    }
    if (upToDate && checkCursorPatch) {
      upToDate = await hasCursorPatchMarker(targetExe.path);
    }
    if (upToDate) return;

    await targetDir.create(recursive: true);
    var allReplaced = true;
    for (final src in files) {
      final dest = targetPath(src);
      await Directory(p.dirname(dest)).create(recursive: true);
      final destFile = File(dest);
      if (await destFile.exists()) {
        final srcDigest = await sha256.bind(src.openRead()).first;
        final destDigest = await sha256.bind(destFile.openRead()).first;
        if (srcDigest.toString() == destDigest.toString()) continue;
      }
      // 单文件原子替换：同目录写临时文件后 rename 覆盖目标。
      final tmp = File('$dest.part');
      try {
        await src.copy(tmp.path);
        await tmp.rename(dest);
      } on FileSystemException catch (error) {
        allReplaced = false;
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
        debugPrint(
          '替换 ${p.basename(dest)} 失败（旧进程可能仍在占用，下次启动重试）：'
          '${error.osError?.message ?? error.message}',
        );
      }
    }
    if (!allReplaced) return;
    // stamp 同样走单文件原子替换，且只在本轮全部文件就位后写。
    final stampTmp = File('${stampFile.path}.part');
    await stampTmp.writeAsString(stamp, flush: true);
    await stampTmp.rename(stampFile.path);
  }

  /// 自愈旧版换名方案的残留：`<原名>.yc-bak-<token>` 在原文件缺失时改名
  /// 还原（单个文件、一次性，不是批量改名流程）；原文件已存在的残留备份
  /// 与 `<原名>.yc-tmp-<token>` 半成品临时文件直接删除。
  static Future<void> _healLegacyRenameResidue(Directory targetDir) async {
    if (!await targetDir.exists()) return;
    try {
      await for (final entity
          in targetDir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final bakAt = name.indexOf('.yc-bak-');
        final tmpAt = name.indexOf('.yc-tmp-');
        try {
          if (bakAt > 0) {
            final original =
                File(p.join(p.dirname(entity.path), name.substring(0, bakAt)));
            if (await original.exists()) {
              await entity.delete();
            } else {
              await entity.rename(original.path);
            }
          } else if (tmpAt > 0) {
            await entity.delete();
          }
        } catch (_) {
          // 单个残留处理失败不挡启动，下次再试。
        }
      }
    } catch (_) {}
  }

  /// 在二进制里找补丁端点标记（ASCII），决定「光标外观」能力是否可用。
  static Future<bool> hasCursorPatchMarker(String path) async {
    final needle = utf8.encode('yuan-cursor-v1');
    RandomAccessFile? raf;
    try {
      raf = await File(path).open();
      var overlap = <int>[];
      while (true) {
        final chunk = await raf.read(1 << 20);
        if (chunk.isEmpty) break;
        final hay = <int>[...overlap, ...chunk];
        for (var i = 0; i + needle.length <= hay.length; i++) {
          var ok = true;
          for (var j = 0; j < needle.length; j++) {
            if (hay[i + j] != needle[j]) {
              ok = false;
              break;
            }
          }
          if (ok) return true;
        }
        overlap = hay.length >= needle.length - 1
            ? hay.sublist(hay.length - (needle.length - 1))
            : hay;
      }
    } catch (_) {
      return false;
    } finally {
      await raf?.close();
    }
    return false;
  }

  Future<HttpClientResponse> _post(
      HttpClient client, String path, Map<String, Object?> body,
      {String? cookie}) async {
    final request = await client
        .postUrl(Uri.parse('https://127.0.0.1:$webPort$path'))
        .timeout(const Duration(seconds: 5));
    request.headers.contentType = ContentType.json;
    if (cookie != null) request.headers.set('Cookie', cookie);
    final bytes = utf8.encode(jsonEncode(body));
    request.followRedirects = false;
    request.contentLength = bytes.length;
    request.add(bytes);
    return request.close().timeout(const Duration(seconds: 8));
  }
}
