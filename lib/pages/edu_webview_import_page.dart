import 'dart:async';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/app_state.dart';
import '../services/edu_extract.dart';
import '../services/edu_universities.dart';
import '../services/edu_webview_bridge.dart';
import '../theme/app_theme.dart';

/// 内置教务 WebView 导入页：
/// - Android：原生 WebView 窗口内登录后点「抓取当前页」，自动识别课表/考试/成绩并导入；
/// - Windows：desktop_webview_window（WebView2）打开官网，登录后回本页点「抓取当前页」；
/// - 目录区虚拟滚动展示教育部全量 3,000+ 所高校，支持多维搜索与常用入口置顶记忆。
class EduWebViewImportPage extends StatefulWidget {
  const EduWebViewImportPage({
    required this.appState,
    this.openUrlOverride,
    super.key,
  });

  final AppState appState;

  /// 测试/宿主可注入的打开地址回调；为空时走内置 WebView。
  final Future<void> Function(String url)? openUrlOverride;

  @override
  State<EduWebViewImportPage> createState() => _EduWebViewImportPageState();
}

class _EduWebViewImportPageState extends State<EduWebViewImportPage> {
  final _url = TextEditingController(text: EduWebViewBridge.defaultUrl);
  final _search = TextEditingController();
  String? _selectedLetter;
  String? _selectedName;
  String? _selectedUrl;
  Webview? _webview;
  bool _busy = false;
  bool _importing = false;
  bool _loadingDirectory = false;
  String _status = '';
  List<EduUniversity> _all = EduUniversityDirectory.cached;

  AppState get app => widget.appState;

  @override
  void initState() {
    super.initState();
    _all = EduUniversityDirectory.cached;
    _url.addListener(_onUrlChanged);
    if (!EduUniversityDirectory.isBaseLoaded) {
      _loadingDirectory = true;
      unawaited(_loadDirectory());
    }
  }

  Future<void> _loadDirectory() async {
    try {
      final list = await EduUniversityDirectory.load();
      if (!mounted) return;
      setState(() {
        _all = list;
        _loadingDirectory = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingDirectory = false);
    }
  }

  void _onUrlChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _url.removeListener(_onUrlChanged);
    _url.dispose();
    _search.dispose();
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
    await _launchUrl(
      url,
      importAfter: Platform.isAndroid,
      statusMessage: Platform.isWindows
          ? '教务窗口已打开：请在窗口里登录并进入课表 / 考试 / 成绩页面，再回到这里点「抓取当前页」'
          : '教务窗口已打开',
    );
  }

  Future<void> _openAuxiliarySearch(EduUniversity univ) async {
    if (_busy) return;
    final searchUrl = univ.auxiliarySearchUrl;
    _setStatus('未收录 ${univ.name} 的教务网址，正在内置窗口检索「${univ.name} 教务系统」：$searchUrl');
    await _launchUrl(
      searchUrl,
      importAfter: false,
      overrideStatus: false,
      statusMessage: '已在教务窗口检索「${univ.name} 教务系统」，找到后请复制网址填到上方「教务网址」并保存',
    );
  }

  Future<void> _launchUrl(
    String url, {
    required bool importAfter,
    required String statusMessage,
    bool overrideStatus = true,
  }) async {
    final override = widget.openUrlOverride;
    if (override != null) {
      await override(url);
      if (overrideStatus || _status.isEmpty) _setStatus(statusMessage);
      return;
    }
    if (Platform.isAndroid) {
      if (importAfter) {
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
      setState(() => _busy = true);
      try {
        await EduWebViewBridge.openAndExtractAndroid(url: url);
        if (overrideStatus || _status.isEmpty) _setStatus(statusMessage);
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
        if (overrideStatus || _status.isEmpty) _setStatus(statusMessage);
      } catch (error) {
        _setStatus('打开教务窗口失败：$error');
      }
      return;
    }
    _setStatus('当前平台不支持内置教务窗口，请使用 本地文件导入');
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
      // 成功抓取导入即记住该教务入口，下次打开自动置顶。
      await _rememberCurrent(silent: true);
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

  Future<EduUniversity?> _rememberCurrent({bool silent = false}) async {
    final raw = _url.text.trim();
    if (raw.isEmpty) {
      if (!silent) _setStatus('请先填写教务网址');
      return null;
    }
    final preferred =
        (_selectedUrl != null && _selectedUrl == raw) ? _selectedName : null;
    final entry = await EduUniversityDirectory.rememberByUrl(
      raw,
      preferredName: preferred,
    );
    if (entry == null) return null;
    if (mounted) {
      setState(() => _all = EduUniversityDirectory.cached);
    }
    if (!silent) _setStatus('已保存为常用教务入口：${entry.name}');
    return entry;
  }

  @override
  Widget build(BuildContext context) {
    final rows = _buildRows();
    final matchCount = rows.whereType<EduUniversity>().length;
    return Scaffold(
      backgroundColor: context.canvas,
      appBar: AppBar(title: const Text('教务导入（WebView）')),
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _platformHint(),
                      style: TextStyle(
                          fontSize: 13.5, color: context.ink, height: 1.5),
                    ),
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
                            onPressed: _busy || _webview == null
                                ? null
                                : _captureWindows,
                            icon: const Icon(
                                Icons.download_for_offline_outlined),
                            label: const Text('抓取当前页'),
                          ),
                        OutlinedButton.icon(
                          key: const ValueKey('edu-save-common'),
                          onPressed: _busy
                              ? null
                              : () {
                                  unawaited(_rememberCurrent());
                                },
                          icon: const Icon(Icons.push_pin_outlined),
                          label: const Text('保存常用入口'),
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
                        child: Text(
                          _status,
                          key: const ValueKey('edu-status'),
                          style: TextStyle(
                              fontSize: 13, color: context.subtle),
                        ),
                      ),
                    const SizedBox(height: 16),
                    Text(
                      '说明：只读取你当前已登录页面的表格内容；密码、验证码只在学校官网窗口里输入，不会写入原传，也不会发给任何服务器。',
                      style: TextStyle(
                          fontSize: 12, color: context.subtle, height: 1.5),
                    ),
                    const SizedBox(height: 14),
                    Divider(height: 1, color: context.line),
                    const SizedBox(height: 14),
                    TextField(
                      key: const ValueKey('edu-univ-search'),
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon:
                            const Icon(Icons.search_rounded, size: 18),
                        suffixIcon: _search.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清空搜索',
                                icon: const Icon(Icons.close_rounded, size: 16),
                                onPressed: () {
                                  _search.clear();
                                  setState(() {});
                                },
                              ),
                        hintText:
                            '搜索校名 / 简称 / 拼音 / 省份 / 层次 / 域名 / 教务类型（如 河南 / 职业 / zzuli）',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          ChoiceChip(
                            label: const Text('全部'),
                            selected: _selectedLetter == null,
                            onSelected: (_) =>
                                setState(() => _selectedLetter = null),
                          ),
                          const SizedBox(width: 6),
                          for (final letter in _letters()) ...[
                            ChoiceChip(
                              key: ValueKey('edu-letter-$letter'),
                              label: Text(letter),
                              selected: _selectedLetter == letter,
                              onSelected: (selected) => setState(() =>
                                  _selectedLetter = selected ? letter : null),
                            ),
                            const SizedBox(width: 6),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _loadingDirectory
                          ? '正在加载全国高校名录…'
                          : '匹配 $matchCount 所院校（共 ${_all.length} 所）',
                      key: const ValueKey('edu-univ-count'),
                      style: TextStyle(fontSize: 12, color: context.subtle),
                    ),
                    if (_loadingDirectory)
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: LinearProgressIndicator(minHeight: 2),
                      ),
                    const SizedBox(height: 4),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              sliver: rows.isEmpty
                  ? SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        child: Center(
                          child: Text(
                            '未匹配到预设院校：可直接在上方教务网址框输入本校地址，或点「保存常用入口」置顶记忆',
                            key: const ValueKey('edu-univ-empty'),
                            style: TextStyle(
                                fontSize: 12.5, color: context.subtle),
                          ),
                        ),
                      ),
                    )
                  : SliverList.builder(
                      itemCount: rows.length,
                      itemBuilder: (context, index) =>
                          _buildRow(context, rows[index]),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  String _platformHint() {
    if (Platform.isAndroid) {
      return '点击下方按钮打开内置教务窗口（WebView）：登录并进入课表/考试/成绩页面后，点窗口顶部「抓取当前页」。';
    }
    if (Platform.isWindows) {
      return '点击「打开教务网站」弹出 WebView2 登录窗口；登录并进入课表 / 考试 / 成绩页面后，回到本页点「抓取当前页」。';
    }
    return '当前平台不支持内置教务窗口，请使用 本地文件导入。';
  }

  List<String> _letters() {
    final letters = _all.map((u) => u.letter).toSet().toList()..sort();
    return letters.isEmpty ? eduUniversityLetters : letters;
  }

  List<Object> _buildRows() {
    final query = _search.text;
    final filtered = <EduUniversity>[];
    for (final u in _all) {
      if (_selectedLetter != null && u.letter != _selectedLetter) continue;
      if (!u.matches(query)) continue;
      filtered.add(u);
    }
    final rows = <Object>[];
    final remembered = filtered.where((u) => u.isRemembered).toList();
    if (remembered.isNotEmpty) {
      rows.add('常用 / 已记忆院校');
      rows.addAll(remembered);
    }
    final grouped = <String, List<EduUniversity>>{};
    for (final u in filtered) {
      if (u.isRemembered) continue;
      grouped.putIfAbsent(u.letter, () => []).add(u);
    }
    final letters = grouped.keys.toList()..sort();
    for (final letter in letters) {
      rows.add(letter);
      rows.addAll(grouped[letter]!);
    }
    return rows;
  }

  Widget _buildRow(BuildContext context, Object row) {
    if (row is String) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
        child: Text(
          row,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: context.subtle,
          ),
        ),
      );
    }
    final univ = row as EduUniversity;
    final currentUrl = _url.text.trim();
    final selected = univ.url.isNotEmpty && currentUrl == univ.url;
    final subtitleParts = <String>[
      if (univ.province.isNotEmpty) univ.province,
      if (univ.level.isNotEmpty) univ.level,
      if (univ.hasUrl) univ.hostLabel else '未收录教务网址 · 点击检索教务入口',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? context.chip : context.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(10),
        child: ListTile(
          key: ValueKey('edu-univ-${univ.name}'),
          dense: true,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(
              color: selected
                  ? context.ink.withValues(alpha: 0.25)
                  : context.line,
            ),
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  univ.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: context.ink,
                  ),
                ),
              ),
              if (univ.isDefault) ...[
                const SizedBox(width: 6),
                _badge(context, '默认'),
              ],
              if (univ.isRemembered) ...[
                const SizedBox(width: 6),
                _badge(context, '常用'),
              ],
              if (univ.system.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  univ.system,
                  style: TextStyle(fontSize: 11, color: context.subtle),
                ),
              ],
            ],
          ),
          subtitle: Text(
            subtitleParts.join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, color: context.subtle),
          ),
          trailing: univ.hasUrl
              ? null
              : IconButton(
                  tooltip: '检索教务入口',
                  icon: const Icon(Icons.travel_explore_rounded, size: 18),
                  onPressed: () {
                    unawaited(_openAuxiliarySearch(univ));
                  },
                ),
          onTap: () {
            if (!univ.hasUrl) {
              unawaited(_openAuxiliarySearch(univ));
              return;
            }
            _selectedName = univ.name;
            _selectedUrl = univ.url;
            _url.value = TextEditingValue(
              text: univ.url,
              selection: TextSelection.collapsed(offset: univ.url.length),
            );
            _setStatus('已填入 ${univ.name} 教务网址');
          },
        ),
      ),
    );
  }

  Widget _badge(BuildContext context, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: context.line,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 10, color: context.subtle),
      ),
    );
  }
}
