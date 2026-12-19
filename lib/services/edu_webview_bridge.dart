import 'dart:io';

import 'package:flutter/services.dart';

import 'edu_extract.dart';

/// 内置教务 WebView 桥：Android 走原生 WebView Activity，Windows 走 WebView2（desktop_webview_window）。
class EduWebViewBridge {
  const EduWebViewBridge._();

  static const MethodChannel _channel = MethodChannel('yuanchuan/edu_webview');
  // 学校教务目前仍走 http（证书/端口未开 https），Android 已在 network_security_config 放行。
  static const String defaultUrl = 'http://jwglxt.haut.edu.cn';

  /// Android：打开原生 WebView 登录页，用户点「抓取当前页」后返回 JSON 文本；取消返回 null。
  static Future<String?> openAndExtractAndroid({String url = defaultUrl}) async {
    if (!Platform.isAndroid) return null;
    return _channel.invokeMethod<String>('openAndExtract', {
      'url': url.trim().isEmpty ? defaultUrl : url.trim(),
      'script': eduPageExtractorScript,
    });
  }
}
