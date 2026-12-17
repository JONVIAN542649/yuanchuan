import 'dart:async';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'baidu.dart';
import 'common.dart';
import 'downloader.dart';
import 'quark.dart';
import 'xunlei.dart';

/// 网盘一键登录：弹出系统自带的 Edge 内核（WebView2）窗口打开官网，
/// 用户扫码 / 输密码登录后，自动取出登录信息并永久保存，窗口自己关闭。
class NetdiskWebLogin {
  NetdiskWebLogin._();

  static const _urls = {
    NetdiskPlatform.baidu: 'https://pan.baidu.com/',
    NetdiskPlatform.quark: 'https://pan.quark.cn/',
    NetdiskPlatform.xunlei: 'https://pan.xunlei.com/',
  };

  static const _domains = {
    NetdiskPlatform.baidu: 'baidu.com',
    NetdiskPlatform.quark: 'quark.cn',
    NetdiskPlatform.xunlei: 'xunlei.com',
  };

  static bool get supported => Platform.isWindows;

  static final _active = <NetdiskPlatform>{};

  static Future<T> _exclusive<T>(
      NetdiskPlatform platform, Future<T> Function() action) async {
    if (!_active.add(platform)) throw NetdiskException('请先关闭已打开的网盘窗口');
    try {
      return await action();
    } finally {
      _active.remove(platform);
    }
  }

  static Future<void> logout(NetdiskPlatform platform) =>
      _exclusive(platform, () async {
        await NetdiskAccounts.instance.set(platform, '');
        await clearSession(platform);
      });

  static Future<Webview> _open(NetdiskPlatform platform,
      {required bool login}) async {
    if (!supported) throw NetdiskException('只支持 Windows');
    if (!await WebviewWindow.isWebviewAvailable()) {
      throw NetdiskException('这台电脑缺少 Microsoft Edge WebView2 运行库，请先从微软官网安装');
    }
    final support = await getApplicationSupportDirectory();
    final dataDir = p.join(support.path, 'netdisk_webview_${platform.name}');
    // 每次登录都用干净的浏览器：不然会直接读到上一个账号的登录状态，
    // 表现就是点“更换”“退出再登录”都没用。
    if (login) await clearSession(platform);
    try {
      return await WebviewWindow.create(
        configuration: CreateConfiguration(
          windowWidth: 1100,
          windowHeight: 760,
          title: login
              ? '登录${platform.label}（登录成功后会自动关闭）'
              : '${platform.label}官网（完成后关闭此窗口）',
          titleBar: const TitleBarOptions(showHost: true),
          windows: WindowsWebviewOptions(
            userDataFolder: dataDir,
          ),
        ),
      );
    } catch (error) {
      throw NetdiskException('打不开登录窗口：$error');
    }
  }

  /// 复用网页登录目录。验证窗口由用户关闭，期间只在内存里保留最新的 Cookie。
  static Future<void> openForVerify(NetdiskPlatform platform, {String? shareId}) =>
      _exclusive(platform, () async {
        final webview = await _open(platform, login: false);
        final baidu = platform == NetdiskPlatform.baidu;
        var closed = false;
        final done = webview.onClose.then((_) {
          closed = true;
        });
        String? latest;
        try {
          await webview.launch(
              baidu ? (shareId == null ? 'https://pan.baidu.com/disk/main' : BaiduProvider.sharePage(shareId)) : _urls[platform]!);
          while (baidu && !closed) {
            try {
              final cookie = await _cookieString(webview, platform)
                  .timeout(const Duration(seconds: 2));
              if (cookie.contains('BDUSS=') && cookie.contains('STOKEN=')) {
                latest = cookie;
              } else {
                latest = null;
              }
            } catch (_) {
              // WebView 可能正在跳转或关闭。
            }
            if (!closed) {
              await Future.any([
                done,
                Future<void>.delayed(const Duration(milliseconds: 500))
              ]);
            }
          }
          await done;
          if (baidu && latest != null) {
            final provider =
                NetdiskDownloader.instance.provider(platform) as BaiduProvider;
            await provider.verify(latest);
            await NetdiskAccounts.instance.set(platform, latest);
          }
        } finally {
          if (!closed) await webview.close();
        }
      });

  static Future<String?> login(NetdiskPlatform platform) =>
      _exclusive(platform, () => _login(platform));

  static Future<String?> _login(NetdiskPlatform platform) async {
    final webview = await _open(platform, login: true);
    final result = Completer<String?>();
    var closed = false;
    unawaited(webview.onClose.then((_) {
      closed = true;
      if (!result.isCompleted) result.complete(null);
    }));
    try {
      await webview.launch(_urls[platform]!);
    } catch (_) {
      if (!closed) await webview.close();
      rethrow;
    }

    Future<String?>? capturing;
    String? lastError;
    final timer = Timer.periodic(const Duration(milliseconds: 1500), (_) async {
      if (capturing != null || closed || result.isCompleted) return;
      try {
        capturing = _tryCapture(platform, webview);
        final name = await capturing;
        if (name != null && !result.isCompleted) result.complete(name);
      } on NetdiskException catch (error) {
        lastError = error.message;
      } catch (_) {
        // 页面还在加载 / 跳转，下一轮再试。
      } finally {
        capturing = null;
      }
    });

    try {
      final name = await result.future
          .timeout(const Duration(minutes: 10), onTimeout: () => null);
      final error = lastError;
      if (name == null && error != null) {
        throw NetdiskException(error);
      }
      return name;
    } finally {
      timer.cancel();
      // 关窗时仍在校验的登录不能在下一次换号后才写入。
      await capturing?.catchError((Object _) => null);
      if (!closed) {
        try {
          await webview.close();
        } catch (_) {}
      }
    }
  }

  static String _xunleiScript(String key) => "(function(){try{"
      "var sub=localStorage.getItem('current_sub');"
      "var v=sub?localStorage.getItem('$key@'+sub):null;"
      "if(!v)v=localStorage.getItem('$key');"
      "if(!v)return '';"
      "var d=JSON.parse(v);"
      "var all=document.cookie.split(';');"
      "for(var i=0;i<all.length;i++){var s=all[i].trim();"
      "if(s.indexOf('deviceid=')===0){var x=decodeURIComponent(s.slice(9));"
      "d.device_id=(x.indexOf('.')>-1&&x.length>32)?x.split('.')[1].slice(0,32):x;}}"
      "return JSON.stringify(d);"
      "}catch(e){return ''}})()";

  /// 读到有效登录信息时校验并保存，返回显示名；还没登录返回 null。
  static Future<String?> _tryCapture(
      NetdiskPlatform platform, Webview webview) async {
    final dl = NetdiskDownloader.instance;
    switch (platform) {
      case NetdiskPlatform.baidu:
        final cookie = await _cookieString(webview, platform);
        if (!cookie.contains('BDUSS=') || !cookie.contains('STOKEN=')) {
          return null;
        }
        final name =
            await (dl.provider(platform) as BaiduProvider).verify(cookie);
        await NetdiskAccounts.instance.set(platform, cookie);
        return name;
      case NetdiskPlatform.quark:
        final cookie = await _cookieString(webview, platform);
        if (!cookie.contains('__pus=')) return null;
        final name =
            await (dl.provider(platform) as QuarkProvider).verify(cookie);
        await NetdiskAccounts.instance.set(platform, cookie);
        return name;
      case NetdiskPlatform.xunlei:
        final raw = await webview.evaluateJavaScript(
            _xunleiScript('credentials_${XunleiProvider.clientId}'));
        final text = raw?.toString() ?? '';
        if (!text.contains('token')) return null;
        final cred = XunleiProvider.parsePasted(text);
        return (dl.provider(platform) as XunleiProvider).verifyAndSave(cred);
    }
  }

  /// 清掉这个网盘在登录窗口里留下的网页登录状态（退出 / 换号时用）。
  static Future<void> clearSession(NetdiskPlatform platform) async {
    try {
      final support = await getApplicationSupportDirectory();
      final dir =
          Directory(p.join(support.path, 'netdisk_webview_${platform.name}'));
      for (var i = 0; i < 5 && dir.existsSync(); i++) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }
    } catch (_) {}
  }

  /// 取出该网盘域名下的全部 Cookie（含网页脚本读不到的 HttpOnly 项）。
  static Future<String> _cookieString(
      Webview webview, NetdiskPlatform platform) async {
    final domain = _domains[platform]!;
    final cookies = await webview.getAllCookies();
    final byName = <String, String>{};
    for (final cookie in cookies) {
      final host = cookie.domain.startsWith('.')
          ? cookie.domain.substring(1)
          : cookie.domain;
      if (host != domain && !host.endsWith('.$domain')) continue;
      if (cookie.value.isEmpty) continue;
      byName[cookie.name] = cookie.value;
    }
    return byName.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }
}
