import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:win32/win32.dart' as win;

import 'remote_cursor.dart';
import 'update_service.dart';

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
  void _attach(Process child) {
    final handle = win.OpenProcess(0x0101, 0, child.pid);
    final limits = calloc<Uint32>(36);
    try {
      _job = win.CreateJobObject(nullptr, nullptr);
      limits[4] = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
      if (_job == 0 ||
          handle == 0 ||
          win.SetInformationJobObject(_job, 9, limits, 144) == 0 ||
          win.AssignProcessToJobObject(_job, handle) == 0) {
        throw StateError('无法绑定远控进程，已停止');
      }
    } finally {
      calloc.free(limits);
      if (handle != 0) win.CloseHandle(handle);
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
        // Apollo v0.4.6 ignores system_tray. This hides only tray controls.
        'hide_tray_controls = enabled',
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

  Timer? _trayTimer;

  @visibleForTesting
  bool get traySweepActive => _trayTimer?.isActive ?? false;

  @visibleForTesting
  void startTraySweep(VoidCallback sweep) {
    _trayTimer?.cancel();
    sweep();
    _trayTimer = Timer.periodic(const Duration(milliseconds: 50), (timer) {
      if (timer.tick >= 100) {
        timer.cancel();
        // Explorer restarts can trigger another NIM_ADD during residency.
        _trayTimer = Timer.periodic(const Duration(seconds: 3), (_) => sweep());
      }
      sweep();
    });
  }

  @visibleForTesting
  static bool isApolloTray(int pid, int owner, String windowClass) =>
      pid > 0 && owner == pid && windowClass.toUpperCase() == 'TRAY';

  // Pinned LizardByte/tray uses a hidden top-level TRAY window and uID 0.
  // The old runtime can only be cleaned up after NIM_ADD, so a flash is possible.
  static void _removeTrayIcons(int pid) {
    using((arena) {
      final owner = arena<Uint32>();
      final name = arena<Uint16>(256).cast<Utf16>();
      final nid = arena<win.NOTIFYICONDATA>();
      nid.ref.cbSize = sizeOf<win.NOTIFYICONDATA>();

      int inspect(int hwnd, int _) {
        if (win.GetWindowThreadProcessId(hwnd, owner) == 0 ||
            owner.value != pid) {
          return 1;
        }
        final length = win.GetClassName(hwnd, name, 256);
        if (length == 0 ||
            !isApolloTray(
              pid,
              owner.value,
              name.toDartString(length: length),
            )) {
          return 1;
        }
        nid.ref.hWnd = hwnd;
        for (var id = 0; id <= 4; id++) {
          if (win.GetWindowThreadProcessId(hwnd, owner) == 0 ||
              owner.value != pid) {
            break;
          }
          nid.ref.uID = id;
          win.Shell_NotifyIcon(win.NIM_DELETE, nid);
        }
        return 1;
      }

      final callback = NativeCallable<win.WNDENUMPROC>.isolateLocal(
        inspect,
        exceptionalReturn: 1,
      );
      try {
        win.EnumWindows(callback.nativeFunction, 0);
      } finally {
        callback.close();
      }
      final trayClass = 'TRAY'.toNativeUtf16(allocator: arena);
      var hwnd = 0;
      while ((hwnd = win.FindWindowEx(
            win.HWND_MESSAGE,
            hwnd,
            trayClass,
            nullptr,
          )) !=
          0) {
        inspect(hwnd, 0);
      }
    });
  }

  void stop() {
    _generation++;
    _trayTimer?.cancel();
    _trayTimer = null;
    final child = _process;
    _process = null;
    allowedDevice = null;
    _password = '';
    if (_job != 0) win.CloseHandle(_job);
    _job = 0;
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
      final dllSource = File(p.join(source.path, 'zlib1.dll'));
      final exeStat = await exeSource.stat();
      final dllStat = await dllSource.stat();
      // 强制核对内置组件是否带光标外观补丁：没有补丁就直说，不让菜单白藏。
      final sourcePatched = await hasCursorPatchMarker(exeSource.path);
      cursorAppearanceSupported = sourcePatched;
      cursorAppearanceReason =
          sourcePatched ? '内置组件已包含光标外观补丁' : '内置组件缺少光标外观补丁，请用完整安装包覆盖安装';
      final stamp =
          '$appVersion:${exeStat.size}:${exeStat.modified.millisecondsSinceEpoch}:${dllStat.size}';
      final stampFile = File(p.join(dir, '.runtime_stamp'));
      final exe = p.join(dir, 'sunshine.exe');
      final upToDate = await stampFile.exists() &&
          await stampFile.readAsString() == stamp &&
          await File(exe).exists() &&
          await hasCursorPatchMarker(exe) &&
          await File(p.join(dir, 'zlib1.dll')).exists() &&
          await File(p.join(dir, 'assets', 'desktop.png')).exists();
      if (!upToDate) {
        await for (final entry
            in source.list(recursive: true, followLinks: false)) {
          if (entry is! File) continue;
          final path = p.relative(entry.path, from: source.path);
          if (!['sunshine.exe', 'zlib1.dll'].contains(path) &&
              p.split(path).first != 'assets') {
            continue;
          }
          final target = File(p.join(dir, path));
          await target.parent.create(recursive: true);
          await entry.copy(target.path);
        }
        await stampFile.writeAsString(stamp);
      }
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
      final setup = await Process.run(
        exe,
        ['--creds', 'yuan', _password],
        environment: _apolloEnvironment,
        workingDirectory: dir,
        stdoutEncoding: null,
        stderrEncoding: null,
      ).timeout(const Duration(seconds: 15));
      if (setup.exitCode != 0 || !await state.exists()) {
        throw StateError('初始化内置远控失败');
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
      startTraySweep(() => _removeTrayIcons(child.pid));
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
      error = e is StateError ? e.message : '无法启动内置远控，请检查文件和目录权限';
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
