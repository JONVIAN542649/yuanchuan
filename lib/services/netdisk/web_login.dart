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

  /// 打开登录窗口。成功返回显示名；用户关掉窗口返回 null；出错抛 [NetdiskException]。
  static Future<String?> login(NetdiskPlatform platform) async {
    if (!supported) throw NetdiskException('只支持 Windows');
    if (!await WebviewWindow.isWebviewAvailable()) {
      throw NetdiskException(
          '这台电脑缺少 Microsoft Edge WebView2 运行库，请先从微软官网安装，或者用“手动粘贴”登录');
    }
    final support = await getApplicationSupportDirectory();
    final dataDir = p.join(support.path, 'netdisk_webview_${platform.name}');
    // 每次登录都用干净的浏览器：不然会直接读到上一个账号的登录状态，
    // 表现就是点“更换”“退出再登录”都没用。
    await clearSession(platform);
    final Webview webview;
    try {
      webview = await WebviewWindow.create(
        configuration: CreateConfiguration(
          windowWidth: 1100,
          windowHeight: 760,
          title: '登录${platform.label}（登录成功后会自动关闭）',
          titleBar: const TitleBarOptions(showHost: true),
          windows: WindowsWebviewOptions(
            userDataFolder: dataDir,
          ),
        ),
      );
    } catch (error) {
      throw NetdiskException('打不开登录窗口：$error');
    }

    final result = Completer<String?>();
    var closed = false;
    unawaited(webview.onClose.then((_) {
      closed = true;
      if (!result.isCompleted) result.complete(null);
    }));
    await webview.launch(_urls[platform]!);

    var busy = false;
    String? lastError;
    final timer = Timer.periodic(const Duration(milliseconds: 1500), (_) async {
      if (busy || closed || result.isCompleted) return;
      busy = true;
      try {
        final name = await _tryCapture(platform, webview);
        if (name != null && !result.isCompleted) result.complete(name);
      } on NetdiskException catch (error) {
        lastError = error.message;
      } catch (_) {
        // 页面还在加载 / 跳转，下一轮再试。
      } finally {
        busy = false;
      }
    });

    try {
      final name = await result.future
          .timeout(const Duration(minutes: 10), onTimeout: () => null);
      final error = lastError;
      if (name == null && error != null && !closed) {
        throw NetdiskException(error);
      }
      return name;
    } finally {
      timer.cancel();
      if (!closed) {
        try {
          await webview.close();
        } catch (_) {}
      }
    }
  }

  static String _xunleiScript(String key) =>
      "(function(){try{"
      "var sub=localStorage.getItem('current_sub');"
      "var v=sub?localStorage.getItem('" + key + "@'+sub):null;"
      "if(!v)v=localStorage.getItem('" + key + "');"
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
      final dir = Directory(
          p.join(support.path, 'netdisk_webview_${platform.name}'));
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
