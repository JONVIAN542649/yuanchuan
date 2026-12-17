import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'common.dart';

/// 迅雷云盘：分享解析（可匿名）→ 转存到临时目录 → 文件详情里取直链 → 删除临时文件。
/// 登录用网页版 pan.xunlei.com 的登录数据（localStorage 里的 credentials_…），
/// 验证码 token 用网页版的签名算法本地生成。
class XunleiProvider implements NetdiskProvider {
  static const _pan = 'https://api-pan.xunlei.com/drive/v1';
  static const _auth = 'https://xluser-ssl.xunlei.com/v1';
  static const clientId = 'Xqp0kJBXWhwaTpB6';
  static const _webVersion = '1.93.10';
  static const _host = 'pan.xunlei.com';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/131.0.0.0 Safari/537.36';
  // 网页版签名盐，顺序敏感；迅雷改版后可能需要更新。
  static const _salts = [
    'DVM8BRQfJWDsIE0JbH5GCUM0z0jU1yGymBTj4Eyloazv1F+w0G7ig',
    'T',
    'a1fUxfjOO1/dW++DpGupRgw9P93L',
    'aktKbp+/lQc3MvlMHIupt65LjAgJOL6ttMFvTKK+7+WKubSf9rT',
    'SB/ne9FQUnQmWz4Wuv9KqKfGOBOCUubpHpECxOHfD4hNoMclYA2Yq',
    'sOZFBQ8IMFy3OFjAIf/eA65iqFvS9TIKzLyrhiT6',
    'ZhJdLgL7MGh2GanboB0yk',
    'Osf',
    'v',
  ];

  final Map<String, (String, DateTime)> _captchas = {};
  final Map<String, String> _passCodes = {};
  String? _guestDevice;
  String _activeVersion = _webVersion;
  List<String> _activeSalts = _salts;
  bool _signLoaded = false;

  @visibleForTesting
  static ({String version, List<String> salts})? parseSignConfig(String raw) {
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      final version = json['version'];
      final salts = json['salts'];
      if (version is! String || version.trim().isEmpty || salts is! List) {
        return null;
      }
      final list = <String>[
        for (final item in salts)
          if (item is String && item.isNotEmpty) item,
      ];
      if (list.isEmpty || list.length != salts.length) return null;
      return (version: version.trim(), salts: list);
    } catch (_) {
      return null;
    }
  }

  void _ensureSignConfig() {
    if (_signLoaded) return;
    _signLoaded = true;
    if (!Platform.isWindows) return;
    final appData = Platform.environment['LOCALAPPDATA'];
    if (appData == null || appData.isEmpty) return;
    try {
      final file = File(p.join(appData, 'YuanChuan', 'xunlei_sign.json'));
      if (!file.existsSync()) return;
      final parsed = parseSignConfig(file.readAsStringSync());
      if (parsed != null) {
        _activeVersion = parsed.version;
        _activeSalts = parsed.salts;
      }
    } catch (_) {}
  }

  @override
  NetdiskPlatform get platform => NetdiskPlatform.xunlei;

  // ───────── 凭据 ─────────

  /// 存储格式：{"access":..,"refresh":..,"device":..,"sub":..}
  Future<Map<String, String>> _cred([String? stored]) async {
    final raw = stored ?? await NetdiskAccounts.instance.get(platform);
    if (raw.isEmpty) return const {};
    try {
      final value = jsonDecode(raw);
      if (value is Map) {
        return value.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
      }
    } catch (_) {}
    return const {};
  }

  Future<void> _saveCred(Map<String, String> cred) =>
      NetdiskAccounts.instance.set(platform, jsonEncode(cred));

  /// 解析用户粘贴的网页登录数据（整段 JSON 或裸 access_token），返回要保存的凭据。
  static Map<String, String> parsePasted(String raw) {
    var text = raw.trim();
    if (text.startsWith('"')) {
      try {
        final inner = jsonDecode(text);
        if (inner is String) text = inner.trim();
      } catch (_) {}
    }
    if (!text.startsWith('{')) {
      final token =
          text.replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
      if (token.length < 16 || token.contains(' ')) {
        throw NetdiskException('看不懂粘贴的内容');
      }
      return {'access': token, 'refresh': '', 'device': '', 'sub': ''};
    }
    Object? value;
    try {
      value = jsonDecode(text);
    } catch (_) {
      throw NetdiskException('粘贴的 JSON 不完整');
    }
    final outer = value is Map ? value : const {};
    var map = outer;
    for (var i = 0; i < 2; i++) {
      if (map.containsKey('access_token') || map.containsKey('refresh_token')) {
        break;
      }
      final nested = map['credentials'] ?? map['token'] ?? map['data'];
      if (nested is Map) {
        map = nested;
      } else {
        break;
      }
    }
    String pick(List<String> keys) {
      for (final key in keys) {
        final v = map[key] ?? outer[key];
        if (v != null && v.toString().trim().isNotEmpty) {
          return v.toString().trim();
        }
      }
      return '';
    }

    final access = pick(['access_token', 'accessToken']);
    final refresh = pick(['refresh_token', 'refreshToken']);
    if (access.isEmpty && refresh.isEmpty) {
      throw NetdiskException('里面没有 access_token / refresh_token');
    }
    return {
      'access': access,
      'refresh': refresh,
      'device': pick(['device_id', 'deviceId']),
      'sub': pick(['sub', 'user_id', 'userId']),
    };
  }

  /// 校验凭据，成功后保存，返回显示名。
  Future<String> verifyAndSave(Map<String, String> cred) async {
    final next = Map<String, String>.from(cred);
    if ((next['device'] ?? '').isEmpty) next['device'] = randomHex(32);
    if ((next['access'] ?? '').isEmpty || _expired(next['access']!)) {
      final refreshed = await _refresh(next);
      if (refreshed == null) throw NetdiskException('登录数据已过期，请重新登录');
    }
    _captchas.clear();
    final payload = jwtPayload(next['access'] ?? '');
    final sub = jStr(payload, 'sub');
    if (sub.isNotEmpty) {
      next['sub'] = sub;
    }
    // 真正请求一次，确认能用。
    await _call('GET', '$_pan/about', 'GET:/drive/v1/about', cred: next);
    await _saveCred(next);
    return sub.isEmpty ? '已登录' : '用户 $sub';
  }

  bool _expired(String token) {
    final exp = jInt(jwtPayload(token), 'exp');
    if (exp == 0) return false;
    return exp - DateTime.now().millisecondsSinceEpoch ~/ 1000 < 60;
  }

  /// 用 refresh_token 换新 access_token（网页 client_id，不带 secret）。成功会改写 [cred]。
  Future<String?> _refresh(Map<String, String> cred) async {
    final refresh = cred['refresh'] ?? '';
    if (refresh.isEmpty) return null;
    final response = await NdHttp.send('POST', '$_auth/auth/token',
        headers: {
          'Content-Type': 'application/json',
          'X-Device-Id': cred['device'] ?? '',
          'X-Client-Id': clientId,
          'Origin': 'https://pan.xunlei.com',
          'Referer': 'https://pan.xunlei.com/',
          'User-Agent': _ua,
        },
        body: jsonEncode({
          'grant_type': 'refresh_token',
          'client_id': clientId,
          'refresh_token': refresh,
        }));
    Map<String, dynamic> json;
    try {
      json = response.json();
    } catch (_) {
      return null;
    }
    final access = jStr(json, 'access_token');
    if (access.isEmpty) return null;
    cred['access'] = access;
    final newRefresh = jStr(json, 'refresh_token');
    if (newRefresh.isNotEmpty) cred['refresh'] = newRefresh;
    final sub = jStr(json, 'sub');
    if (sub.isNotEmpty) cred['sub'] = sub;
    return access;
  }

  // ───────── 验证码 ─────────

  String _sign(String device, int ts) {
    _ensureSignConfig();
    var h = '$clientId$_activeVersion$_host$device$ts';
    for (final salt in _activeSalts) {
      h = md5.convert(utf8.encode(h + salt)).toString();
    }
    return '1.$h';
  }

  Future<String> _captcha(String action, Map<String, String> cred,
      {bool fresh = false}) async {
    final device = cred['device'] ?? '';
    final key = "${cred['sub']}:$device:$action";
    final cached = _captchas[key];
    if (!fresh && cached != null && cached.$2.isAfter(DateTime.now())) {
      return cached.$1;
    }
    final ts = DateTime.now().millisecondsSinceEpoch;
    final response = await NdHttp.send('POST', '$_auth/shield/captcha/init',
        headers: {
          'Accept': '*/*',
          'Content-Type': 'text/plain;charset=UTF-8',
          'Origin': 'https://pan.xunlei.com',
          'Referer': 'https://pan.xunlei.com/',
          'User-Agent': _ua,
        },
        body: jsonEncode({
          'client_id': clientId,
          'action': action,
          'device_id': device,
          'meta': {
            'username': '',
            'phone_number': '',
            'email': '',
            'package_name': _host,
            'client_version': _activeVersion,
            'captcha_sign': _sign(device, ts),
            'timestamp': '$ts',
            'user_id': cred['sub'] ?? '',
          },
        }));
    final json = response.json();
    final token = jStr(json, 'captcha_token');
    if (token.isEmpty) {
      final detail = jStr(json, 'error_description');
      throw NetdiskException(
          '迅雷验证码获取失败${detail.isEmpty ? '' : '：$detail'}（签名可能已被迅雷更新）');
    }
    final seconds = jInt(json, 'expires_in');
    _captchas[key] = (
      token,
      DateTime.now().add(Duration(seconds: (seconds > 60 ? seconds : 300) - 30))
    );
    return token;
  }

  // ───────── 请求 ─────────

  Future<Map<String, dynamic>> _call(String method, String url, String action,
      {Object? body, Map<String, String>? cred, bool anonymous = false}) async {
    var stored =
        cred == null ? await NetdiskAccounts.instance.get(platform) : '';
    final account = cred ?? Map<String, String>.from(await _cred(stored));
    Future<void> saveRefresh() async {
      if (cred != null) return;
      final next = jsonEncode(account);
      await NetdiskAccounts.instance.set(platform, next, expected: stored);
      stored = next;
    }

    final device = anonymous
        ? (_guestDevice ??= randomHex(32))
        : (account['device'] ?? randomHex(32));
    if (!anonymous) {
      if ((account['access'] ?? '').isEmpty) {
        throw NetdiskException('迅雷必须登录才能下载，请先在“账号”里登录');
      }
      if (_expired(account['access']!)) {
        if (await _refresh(account) == null) {
          throw NetdiskException('迅雷登录已过期，请重新登录');
        }
        await saveRefresh();
      }
    }
    var freshCaptcha = false;
    for (var attempt = 0; attempt < 2; attempt++) {
      final headers = <String, String>{
        'User-Agent': _ua,
        'X-Device-Id': device,
        'X-Client-Id': clientId,
        'Content-Type': 'application/json',
        'Origin': 'https://pan.xunlei.com',
        'Referer': 'https://pan.xunlei.com/',
      };
      if (!anonymous) {
        headers['Authorization'] = 'Bearer ${account['access']}';
        headers['X-Captcha-Token'] =
            await _captcha(action, account, fresh: freshCaptcha);
      }
      final response = await NdHttp.send(method, url,
          headers: headers, body: body == null ? null : jsonEncode(body));
      final json = response.json();
      final error = jStr(json, 'error');
      if (response.status < 300 && error.isEmpty) return json;
      if (!anonymous && attempt == 0) {
        if (response.status == 401 || error == 'unauthenticated') {
          if (await _refresh(account) != null) {
            await saveRefresh();
            freshCaptcha = true;
            continue;
          }
          throw NetdiskException('迅雷登录已过期，请重新登录');
        }
        if (error == 'captcha_invalid') {
          freshCaptcha = true;
          continue;
        }
      }
      final message = jStr(json, 'error_description').isNotEmpty
          ? jStr(json, 'error_description')
          : (error.isEmpty ? '迅雷请求失败（HTTP ${response.status}）' : error);
      throw NetdiskException(message);
    }
    throw NetdiskException('迅雷验证码刷新后仍然失败');
  }

  static bool protectedFolder(Object? item) {
    if (jStr(item, 'kind') != 'drive#folder') return false;
    final params = jMap(item, 'params');
    for (final fields in [item, params]) {
      for (final key in ['is_system', 'is_system_folder', 'system_folder']) {
        if (const {'true', '1'}.contains(jStr(fields, key).toLowerCase())) return true;
      }
      if (const {'false', '0'}.contains(jStr(fields, 'can_delete').toLowerCase())) return true;
      if (jStr(fields, 'folder_type').toUpperCase().contains('SYSTEM')) return true;
    }
    return false;
  }

  NetdiskFile _file(Object? item) => NetdiskFile(
        id: jStr(item, 'id'),
        name: jStr(item, 'name'),
        size: jInt(item, 'size'),
        isDir: jStr(item, 'kind') == 'drive#folder',
        parentId: jStr(item, 'parent_id'),
        protected: protectedFolder(item),
      );

  Future<bool> _loggedIn() async =>
      (await _cred())['access']?.isNotEmpty ?? false;

  // ───────── 分享 ─────────

  Future<Map<String, dynamic>> _sharePage(
      String shareId, String pass, String pageToken) async {
    final url = '$_pan/share?share_id=$shareId'
        '&pass_code=${Uri.encodeQueryComponent(pass)}'
        '&limit=100&page_token=${Uri.encodeQueryComponent(pageToken)}'
        '&thumbnail_size=SIZE_SMALL';
    final json = await _call('GET', url, 'GET:/drive/v1/share',
        anonymous: !await _loggedIn());
    switch (jStr(json, 'share_status')) {
      case 'PASS_CODE_EMPTY':
      case 'PASS_CODE_NEED':
        throw NetdiskException('这个分享需要提取码');
      case 'PASS_CODE_ERROR':
        throw NetdiskException('提取码不对');
      case 'SENSITIVE_RESOURCE':
      case 'BANNED':
        throw NetdiskException('分享内容被迅雷屏蔽了');
      case 'NOT_FOUND':
      case 'DELETED':
      case 'EXPIRED':
        throw NetdiskException('分享已失效或被取消');
    }
    return json;
  }

  @override
  Future<ShareSession> open(ParsedShare share, String? pwd) async {
    final pass =
        (pwd?.trim().isNotEmpty ?? false) ? pwd!.trim() : (share.pwd ?? '');
    final json = await _sharePage(share.shareId, pass, '');
    _passCodes[share.shareId] = pass;
    return ShareSession(
      platform: platform,
      shareId: share.shareId,
      token: jStr(json, 'pass_code_token'),
      title: jStr(json, 'title'),
      pwd: pass,
    );
  }

  @override
  Future<List<NetdiskFile>> list(ShareSession session, String dirId) async {
    final files = <NetdiskFile>[];
    var pageToken = '';
    for (var page = 0; page < 100; page++) {
      Map<String, dynamic> json;
      if (dirId.isEmpty) {
        json = await _sharePage(session.shareId,
            _passCodes[session.shareId] ?? session.pwd, pageToken);
      } else {
        final url = '$_pan/share/detail?share_id=${session.shareId}'
            '&parent_id=$dirId'
            '&pass_code_token=${Uri.encodeQueryComponent(session.token)}'
            '&limit=100&page_token=${Uri.encodeQueryComponent(pageToken)}'
            '&thumbnail_size=SIZE_SMALL';
        json = await _call('GET', url, 'GET:/drive/v1/share/detail',
            anonymous: !await _loggedIn());
      }
      files.addAll(jList(json, 'files').map(_file));
      pageToken = jStr(json, 'next_page_token');
      if (pageToken.isEmpty) break;
    }
    return files;
  }

  @override
  Future<DirectLink> link(ShareSession session, NetdiskFile file) async {
    final dir = await _ensureTempDir();
    final restore = await _call(
        'POST', '$_pan/share/restore', 'POST:/drive/v1/share/restore',
        body: {
          'share_id': session.shareId,
          'pass_code_token': session.token,
          'parent_id': dir,
          'ancestor_ids': [],
          'file_ids': [file.id],
          'specify_parent_id': true,
        });
    var newId = '';
    final trace = jStr(jMap(restore, 'params'), 'trace_file_ids');
    if (trace.isNotEmpty) {
      try {
        final map = jsonDecode(trace);
        if (map is Map) newId = map[file.id]?.toString() ?? '';
      } catch (_) {}
    }
    if (newId.isEmpty) newId = jStr(restore, 'file_id');
    final confirmedId = newId.isNotEmpty;
    // 转存是异步任务时，轮询完成后到临时目录里按名字找。
    if (newId.isEmpty) {
      final taskId = jStr(restore, 'restore_task_id');
      for (var i = 0; i < 15 && newId.isEmpty; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (taskId.isNotEmpty) {
          try {
            final task = await _call('GET', '$_pan/tasks/$taskId?type=share',
                'GET:/drive/v1/tasks/$taskId');
            final phase = jStr(task, 'phase');
            if (phase.isNotEmpty && phase != 'PHASE_TYPE_COMPLETE') continue;
          } catch (_) {}
        }
        for (final item in await _listDir(dir)) {
          if (!item.isDir && item.name == file.name && item.size == file.size) {
            if (newId.isNotEmpty) throw NetdiskException('临时目录有同名文件，请检查后重试');
            newId = item.id;
          }
        }
      }
    }
    if (newId.isEmpty) throw NetdiskException('迅雷转存失败');

    final detail = await _call(
        'GET',
        '$_pan/files/$newId?_magic=2021&usage=PLAY&thumbnail_size=SIZE_LARGE',
        'GET:/drive/v1/files/$newId');
    var url =
        jStr(jMap(jMap(detail, 'links'), 'application/octet-stream'), 'url');
    if (url.isEmpty) url = jStr(detail, 'web_content_link');
    if (url.isEmpty) {
      for (final media in jList(detail, 'medias')) {
        final link = jStr(jMap(media, 'link'), 'url');
        if (link.isNotEmpty) {
          url = link;
          break;
        }
      }
    }
    final id = newId;
    // 直链自带签名，立刻删掉转存文件不影响下载。
    // 仅按名称找到的文件可能早就存在，不能自动删除。
    if (confirmedId) unawaited(_trash([id]));
    if (url.isEmpty) throw NetdiskException('迅雷没有返回下载地址');
    return DirectLink(url: url, headers: {'User-Agent': _ua});
  }

  Future<List<NetdiskFile>> _listDir(String parent,
      {bool completeOnly = false}) async {
    final filters = Uri.encodeQueryComponent(jsonEncode({
      'trashed': {'eq': false},
      if (completeOnly) 'phase': {'eq': 'PHASE_TYPE_COMPLETE'},
    }));
    final all = <NetdiskFile>[];
    var pageToken = '';
    final seen = <String>{};
    for (var page = 0; page < 50; page++) {
      final json = await _call(
          'GET',
          '$_pan/files?parent_id=${Uri.encodeQueryComponent(parent)}'
              '&page_token=${Uri.encodeQueryComponent(pageToken)}'
              '&limit=100&with_audit=true&filters=$filters'
              '${completeOnly ? "&space=&thumbnail_size=SIZE_SMALL" : ""}',
          'GET:/drive/v1/files');
      final data = json['files'] is List ? json : jMap(json, 'data');
      if (data['files'] is! List) {
        if (completeOnly) return _listDir(parent);
        throw NetdiskException('迅雷没有返回文件列表，请在网页版检查账号和目录');
      }
      for (final item in jList(data, 'files')) {
        final file = _file(item);
        if (file.id.isEmpty || file.name.isEmpty) {
          throw NetdiskException('迅雷返回的文件信息不完整，请在网页版查看');
        }
        all.add(file);
      }
      pageToken = jStr(data, 'next_page_token');
      if (pageToken.isEmpty || !seen.add(pageToken)) break;
    }
    // 网页筛选可能排除未标注完成状态的目录，空列表时使用转存流程的基础查询。
    if (all.isEmpty && completeOnly) return _listDir(parent);
    return all;
  }

  Future<String> _ensureTempDir() async {
    for (final item in await _listDir('')) {
      if (item.isDir && item.name == netdiskTempDir) return item.id;
    }
    final json =
        await _call('POST', '$_pan/files', 'POST:/drive/v1/files', body: {
      'kind': 'drive#folder',
      'name': netdiskTempDir,
      'parent_id': '',
      'space': '',
    });
    var id = jStr(jMap(json, 'file'), 'id');
    if (id.isEmpty) id = jStr(json, 'id');
    if (id.isEmpty) throw NetdiskException('在迅雷里建临时文件夹失败');
    return id;
  }

  @override
  Future<List<NetdiskFile>> listTemp([String dirId = '']) async {
    if (!await _loggedIn()) throw NetdiskException('迅雷还没登录');
    return _listDir(dirId, completeOnly: true);
  }

  @override
  Future<void> deleteTemp(List<NetdiskFile> files) async {
    final skipped = await deleteSelection(files, (ids) async {
      await _call('POST', '$_pan/files:batchDelete', 'POST:/drive/v1/files:batchDelete',
          body: {'ids': ids, 'space': ''});
    });
    if (skipped.isNotEmpty) {
      throw NetdiskException('已跳过 ${skipped.length} 个受保护项目：${skipped.take(3).join('、')}。可进入目录清理普通文件。');
    }
  }

  // 未标记的系统目录也可能被服务端拒绝。只隔离这一类错误，不重试网络或权限错误。
  static Future<List<String>> deleteSelection(List<NetdiskFile> files,
      Future<void> Function(List<String>) remove) async {
    final skipped = <String>[];
    final regular = <String>[];
    final folders = <NetdiskFile>[];
    for (final file in files) {
      if (file.id.isEmpty || file.protected) {
        skipped.add(file.name);
      } else if (file.isDir) {
        folders.add(file);
      } else {
        regular.add(file.id);
      }
    }
    for (var start = 0; start < regular.length; start += 100) {
      await remove(regular.skip(start).take(100).toList());
    }
    for (final folder in folders) {
      try {
        await remove([folder.id]);
      } on NetdiskException catch (error) {
        if (!error.message.contains('系统文件夹') && !error.message.contains('system_folder')) rethrow;
        skipped.add(folder.name);
      }
    }
    return skipped;
  }

  Future<void> _trash(List<String> ids) async {
    try {
      await _call(
          'POST', '$_pan/files:batchDelete', 'POST:/drive/v1/files:batchDelete',
          body: {'ids': ids, 'space': ''});
    } catch (_) {}
  }
}
