import 'dart:async';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/app_state.dart';
import '../services/edu_extract.dart';
import '../services/edu_webview_bridge.dart';
import '../theme/app_theme.dart';

/// 内置教务 WebView 导入页：
/// - Android：原生 WebView 窗口内登录后点「抓取当前页」，自动识别课表/考试/成绩并导入；
/// - Windows：desktop_webview_window（WebView2）打开官网，登录后回本页点「抓取当前页」。
class EduWebViewImportPage extends StatefulWidget {
  const EduWebViewImportPage({required this.appState, super.key});

  final AppState appState;

  @override
  State<EduWebViewImportPage> createState() => _EduWebViewImportPageState();
}

class _EduWebViewImportPageState extends State<EduWebViewImportPage> {
  final _url = TextEditingController(text: EduWebViewBridge.defaultUrl);
  Webview? _webview;
  bool _busy = false;
  bool _importing = false;
  String _status = '';

  AppState get app => widget.appState;

  @override
  void dispose() {
    _url.dispose();
    final webview = _webview;
    _webview = null;
    if (webview != null) unawaited(webview.close());
    super.dispose();
  }

  void _setStatus(String message) {
    if (mounted) setState(() => _status = message);
  }

  Future<void> _openAndCapture() async {
    if (_busy) return;
    final url = _url.text.trim().isEmpty
        ? EduWebViewBridge.defaultUrl
        : _url.text.trim();
    if (Platform.isAndroid) {
      setState(() => _busy = true);
      try {
        final raw = await EduWebViewBridge.openAndExtractAndroid(url: url);
        if (raw == null) {
          _setStatus('已取消');
          return;
        }
        await _importExtracted(raw);
      } catch (error) {
        _setStatus('打开教务窗口失败：$error');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    if (Platform.isWindows) {
      try {
        if (_webview == null) {
          if (!await WebviewWindow.isWebviewAvailable()) {
            _setStatus('缺少 Microsoft Edge WebView2 运行库，请先从微软官网安装');
            return;
          }
          final support = await getApplicationSupportDirectory();
          final dir = p.join(support.path, 'edu_webview_login');
          final webview = await WebviewWindow.create(
            configuration: CreateConfiguration(
              windowWidth: 1100,
              windowHeight: 780,
              title: '教务登录（登录后回到本页点抓取）',
              titleBar: const TitleBarOptions(showHost: true),
              windows: WindowsWebviewOptions(userDataFolder: dir),
            ),
          );
          _webview = webview;
          unawaited(webview.onClose.then((_) {
            if (mounted) setState(() => _webview = null);
          }));
        }
        await _webview!.launch(url);
        _setStatus('教务窗口已打开：请在窗口里登录并进入课表 / 考试 / 成绩页面，再回到这里点「抓取当前页」');
      } catch (error) {
        _setStatus('打开教务窗口失败：$error');
      }
      return;
    }
    _setStatus('当前平台不支持内置教务窗口，请使用 F12 探针脚本 + JSON 导入');
  }

  Future<void> _captureWindows() async {
    final webview = _webview;
    if (webview == null) {
      _setStatus('请先点「打开教务网站」');
      return;
    }
    setState(() => _busy = true);
    try {
      final raw = await webview.evaluateJavaScript(eduPageExtractorScript);
      await _importExtracted(normalizeExtractedJson(raw));
    } catch (error) {
      _setStatus('抓取失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importExtracted(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || text == 'null') {
      _setStatus('页面没有可导入的数据');
      return;
    }
    if (text.contains('"error"') && text.contains('no-data')) {
      _setStatus('未识别到课表/考试/成绩表格：请先打开对应页面并等它加载完');
      return;
    }
    setState(() => _importing = true);
    try {
      final result = await app.scheduleStore.importText(text);
      for (final device in app.onlineDevices) {
        unawaited(app.syncScheduleTo(device.device.id));
      }
      _setStatus(result.summary);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已导入：${result.summary}')));
      }
    } on Exception catch (error) {
      _setStatus('解析失败：$error');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hint = Platform.isAndroid
        ? '点击下方按钮打开内置教务窗口（WebView）：登录并进入课表/考试/成绩页面后，点窗口顶部「抓取当前页」。'
        : Platform.isWindows
            ? '点击「打开教务网站」弹出 WebView2 登录窗口；登录并进入课表 / 考试 / 成绩页面后，回到本页点「抓取当前页」。'
            : '当前平台不支持内置教务窗口，请使用 F12 探针脚本 + JSON 导入。';
    return Scaffold(
      backgroundColor: context.canvas,
      appBar: AppBar(title: const Text('教务导入（WebView）')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(hint,
                style:
                    TextStyle(fontSize: 13.5, color: context.ink, height: 1.5)),
            const SizedBox(height: 12),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: '教务网址',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _openAndCapture,
                  icon: const Icon(Icons.open_in_browser_rounded),
                  label: Text(Platform.isAndroid ? '打开教务网站并抓取' : '打开教务网站'),
                ),
                if (Platform.isWindows)
                  OutlinedButton.icon(
                    onPressed: _busy || _webview == null ? null : _captureWindows,
                    icon: const Icon(Icons.download_for_offline_outlined),
                    label: const Text('抓取当前页'),
                  ),
              ],
            ),
            if (_busy || _importing)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(minHeight: 2),
              ),
            if (_status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Text(_status,
                    style: TextStyle(fontSize: 13, color: context.subtle)),
              ),
            const SizedBox(height: 16),
            Text(
              '说明：只读取你当前已登录页面的表格内容；密码、验证码只在学校官网窗口里输入，不会写入原传，也不会发给任何服务器。',
              style: TextStyle(fontSize: 12, color: context.subtle, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}
