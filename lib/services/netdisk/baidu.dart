import 'dart:async';
import 'dart:convert';

import 'common.dart';

/// 百度网盘：verify 拿 sekey → 列文件 → 转存到临时目录 → locatedownload 拿直链 → 删掉临时文件。
/// 非会员会被百度限速，这是百度的规则，绕不过。
class BaiduProvider implements NetdiskProvider {
  static const _appId = '250528';
  static const _uaWeb =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/124.0.0.0 Safari/537.36';
  static const _uaNetdisk =
      'netdisk;12.24.6;piano;android-android;16;JSbridge4.4.0;jointBridge;1.1.0';

  String? _bdstoken;
  String? _tokenCookie;

  static String sharePage(String shareId) {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(shareId)) {
      throw NetdiskException('百度分享链接无效，请重新解析');
    }
    return 'https://pan.baidu.com/s/1$shareId';
  }

  static bool matchesSavedFile(NetdiskFile source, NetdiskFile saved) =>
      !saved.isDir && saved.size == source.size && saved.name == source.name &&
      !{'', '.', '..'}.contains(saved.name) && !saved.name.contains('/') &&
      (saved.id == '/$netdiskTempDir/${saved.name}' ||
          saved.id == '/${saved.name}');

  static bool needsVerification(String message) =>
      RegExp(r'errno=(9013|9019|8888|-6)\b').hasMatch(message) ||
      message.contains('百度登录已失效') ||
      message.contains('验证登录状态');

  @override
  NetdiskPlatform get platform => NetdiskPlatform.baidu;

  Future<String> _cookie() => NetdiskAccounts.instance.get(platform);

  Future<Map<String, dynamic>> _json(String method, String url,
      {Map<String, String> headers = const {}, String? form}) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final response = await NdHttp.send(method, url,
          headers: {
            if (form != null)
              'Content-Type':
                  'application/x-www-form-urlencoded; charset=UTF-8',
            'Accept': '*/*',
            'Accept-Language': 'zh-CN,zh;q=0.9',
            ...headers,
          },
          body: form);
      final json = response.json();
      // 8888 = 接口限流，等一下再试。
      if (jInt(json, 'errno') == 8888 && attempt < 3) {
        await Future<void>.delayed(const Duration(seconds: 2));
        continue;
      }
      return json;
    }
    throw NetdiskException('百度接口限流，请稍后再试');
  }

  void _check(Map<String, dynamic> json, String fallback) {
    final errno = jInt(json, 'errno');
    if (errno == 0) return;
    String message;
    switch (errno) {
      case -9:
      case -12:
        message = '提取码不对';
        break;
      case -6:
        message = '百度登录已失效，请在“账号”里重新登录';
        break;
      case 105:
      case 115:
      case 145:
        message = '分享已失效或被取消';
        break;
      case 12:
        message = '转存失败：网盘空间不足或文件太多';
        break;
      case 31066:
        message = '文件不存在';
        break;
      case 8888:
        message = '百度暂时限制操作，请在网页检查账号或稍后重试';
        break;
      case 9013:
      case 9019:
        _bdstoken = null;
        final reason = jStr(json, 'show_msg').trim();
        message = '百度拒绝了请求（$fallback）${reason.isEmpty ? '' : '：$reason'}';
        break;
      case 4:
      case 120:
        message = '转存失败：网盘里有同名文件或文件太多';
        break;
      default:
        final text = jStr(json, 'show_msg').isNotEmpty
            ? jStr(json, 'show_msg')
            : jStr(json, 'err_msg');
        message = text.isEmpty ? fallback : text;
    }
    throw NetdiskException('$message（errno=$errno）');
  }

  Future<Map<String, dynamic>> _template(String cookie, String field) async {
    final url = 'https://pan.baidu.com/api/gettemplatevariable?clienttype=0'
        '&app_id=$_appId&web=1&fields=${Uri.encodeQueryComponent('["$field"]')}';
    final json = await _json('GET', url,
        headers: {'Cookie': cookie, 'User-Agent': _uaWeb});
    _check(json, '百度登录已失效');
    return jMap(json, 'result');
  }

  /// 校验 Cookie，返回用户名。
  Future<String> verify(String cookie) async {
    if (!cookie.contains('BDUSS=')) {
      throw NetdiskException('Cookie 里没有 BDUSS，复制得不完整');
    }
    final name = jStr(await _template(cookie, 'username'), 'username');
    if (name.isEmpty) throw NetdiskException('Cookie 无效或已过期');
    _bdstoken = null;
    return name;
  }

  Future<String> _token(String cookie) async {
    final cached = _bdstoken;
    if (cached != null && cached.isNotEmpty && _tokenCookie == cookie) {
      return cached;
    }
    final token = jStr(await _template(cookie, 'bdstoken'), 'bdstoken');
    if (token.isEmpty) throw NetdiskException('百度登录已失效，请重新登录');
    _tokenCookie = cookie;
    _bdstoken = token;
    return token;
  }

  @override
  Future<ShareSession> open(ParsedShare share, String? pwd) async {
    final cookie = await _cookie();
    final pass =
        (pwd?.trim().isNotEmpty ?? false) ? pwd!.trim() : (share.pwd ?? '');
    var sekey = '';
    if (pass.isNotEmpty) {
      final json = await _json(
          'POST', 'https://pan.baidu.com/share/verify?surl=${share.shareId}',
          headers: {
            'Cookie': cookie,
            'User-Agent': _uaWeb,
            'Referer': 'https://pan.baidu.com/s/1${share.shareId}',
          },
          form: 'pwd=${Uri.encodeQueryComponent(pass)}&vcode_str=&vcode=');
      _check(json, '验证提取码失败');
      sekey = jStr(json, 'randsk');
      if (sekey.isEmpty) throw NetdiskException('百度没有返回分享密钥');
    }
    final session = ShareSession(
        platform: platform, shareId: share.shareId, token: sekey, pwd: pass);
    return session;
  }

  @override
  Future<List<NetdiskFile>> list(ShareSession session, String dirId) async {
    final cookie = await _cookie();
    final root = dirId.isEmpty || dirId == '/';
    // randsk 本身已是 URL 编码形式。
    final sekeyPart = session.token.isEmpty ? '' : '&sekey=${session.token}';
    final authCookie = session.token.isEmpty
        ? cookie
        : setCookieValue(cookie, 'BDCLND', session.token);
    final files = <NetdiskFile>[];
    for (var page = 1; page <= 100; page++) {
      final url = 'https://pan.baidu.com/rest/2.0/xpan/share?method=list'
          '&shorturl=${session.shareId}&page=$page&num=100&root=${root ? 1 : 0}'
          '&dir=${Uri.encodeQueryComponent(root ? '/' : dirId)}$sekeyPart';
      final json = await _json('GET', url, headers: {
        'Cookie': authCookie,
        'User-Agent': _uaWeb,
        'Referer': 'https://pan.baidu.com/s/1${session.shareId}',
      });
      final errno = jInt(json, 'errno');
      if (const {-9, -12, -6}.contains(errno) && session.token.isEmpty) {
        throw NetdiskException(errno == -6
            ? '这个分享需要提取码，或者需要先登录百度（errno=$errno）'
            : '这个分享需要提取码（errno=$errno）');
      }
      _check(json, '获取文件列表失败');
      if (jStr(json, 'share_id').isNotEmpty) {
        session.extra['share_id'] = jStr(json, 'share_id');
        session.extra['uk'] = jStr(json, 'uk');
      }
      final items = jList(json, 'list');
      for (final item in items) {
        final isDir = jStr(item, 'isdir') == '1';
        final path = jStr(item, 'path');
        files.add(NetdiskFile(
          id: isDir ? path : jStr(item, 'fs_id'),
          name: jStr(item, 'server_filename'),
          size: jInt(item, 'size'),
          isDir: isDir,
          parentId: path,
        ));
      }
      if (items.length < 100) break;
    }
    return files;
  }

  @override
  Future<DirectLink> link(ShareSession session, NetdiskFile file) async {
    final cookie = await _cookie();
    if (!cookie.contains('BDUSS=')) {
      throw NetdiskException('百度网盘必须登录才能下载，请先在“账号”里登录');
    }
    if (session.extra['renew'] == '1') {
      session = await open(ParsedShare(platform, session.shareId, session.pwd), session.pwd);
    }
    if (session.extra['share_id'] == null) await list(session, '');
    final shareId = session.extra['share_id'] ?? '';
    final uk = session.extra['uk'] ?? '';
    if (shareId.isEmpty || uk.isEmpty) throw NetdiskException('没拿到分享信息');
    final bdstoken = await _token(cookie);
    final dir = await _ensureTempDir(cookie, bdstoken);

    final authCookie = session.token.isEmpty
        ? cookie
        : setCookieValue(cookie, 'BDCLND', session.token);
    final transfer = await _json(
        'POST',
        'https://pan.baidu.com/share/transfer?shareid=$shareId&from=$uk'
            '&channel=chunlei&sekey=${session.token}&ondup=newcopy&web=1'
            '&app_id=$_appId&bdstoken=$bdstoken&clienttype=0',
        headers: {
          'Cookie': authCookie,
          'User-Agent': _uaWeb,
          'Origin': 'https://pan.baidu.com',
          'Referer': sharePage(session.shareId),
          'X-Requested-With': 'XMLHttpRequest',
        },
        form: 'fsidlist=${Uri.encodeQueryComponent('["${file.id}"]')}'
            '&path=${Uri.encodeQueryComponent(dir)}');
    if (const {9013, 9019}.contains(jInt(transfer, 'errno'))) {
      session.extra['renew'] = '1';
    }
    _check(transfer, '转存失败');
    final first = jList(jMap(transfer, 'extra'), 'list');
    final path = first.isEmpty ? '' : jStr(first.first, 'to');
    if (path.isEmpty) throw NetdiskException('转存失败：没有返回新文件');
    if (!path.startsWith('$dir/') || path.split('/').contains('..')) {
      throw NetdiskException('百度返回的转存位置异常，请在网页版检查文件');
    }

    final url = await _locate(path, cookie);
    return DirectLink(url: url, headers: {
      'User-Agent': _uaNetdisk,
      'Cookie': cookie,
    }, cleanup: () => _delete([path], cookie, bdstoken));
  }

  // 只使用用户在网页中手动保存并确认的文件，不自动删除。
  Future<DirectLink> savedLink(NetdiskFile source, NetdiskFile saved) async {
    if (!matchesSavedFile(source, saved)) throw NetdiskException('转存文件与任务不匹配');
    final cookie = await _cookie();
    final url = await _locate(saved.id, cookie);
    return DirectLink(url: url, headers: {'User-Agent': _uaNetdisk, 'Cookie': cookie});
  }

  Future<String> _locate(String path, String cookie) async {
    final time = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final url =
        'https://d.pcs.baidu.com/rest/2.0/pcs/file?method=locatedownload'
        '&app_id=$_appId&clienttype=17&ver=4.0'
        '&ant=1&check_blue=1&es=1&esl=1&apn_id=1_-1'
        '&freeisp=0&queryfree=0&use=1&dtype=1&eck=1&ehps=1'
        '&err_ver=1.0&network_type=WIFI&channel=0'
        '&path=${Uri.encodeQueryComponent(path)}'
        '&time=$time'
        '&rand=5ed606e9da222cde0474cdf70eda884b'
        '&devuid=0F1E9FC2E084472DA5A61C4CF4C759AF'
        '&cuid=0F1E9FC2E084472DA5A61C4CF4C759AF'
        '&deviceid=348642637967375013'
        '&psign=860a071f77c860e8cea06e4e54c518f3'
        '&version=2.2.111.34&version_app=12.24.6&vip=0';
    final json = await _json('POST', url,
        headers: {
          'Cookie': cookie,
          'User-Agent': _uaNetdisk,
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        form: '0');
    _check(json, '获取下载链接失败');
    final candidates = jList(json, 'urls')
        .whereType<Map>()
        .where((item) => jStr(item, 'url').isNotEmpty)
        .toList();
    // 优先不加密（encrypt=0）的 https 直链；d2-ant 是加密通道，排除。
    final plain = candidates
        .where((item) => item['encrypt']?.toString() == '0')
        .toList()
      ..sort((a, b) => (jStr(a, 'url').startsWith('https') ? 0 : 1)
          .compareTo(jStr(b, 'url').startsWith('https') ? 0 : 1));
    if (plain.isNotEmpty) return jStr(plain.first, 'url');
    for (final item in candidates) {
      if (jStr(item, 'url').startsWith('https')) return jStr(item, 'url');
    }
    if (candidates.isNotEmpty) return jStr(candidates.first, 'url');
    throw NetdiskException('百度没有返回下载地址');
  }

  Future<String> _ensureTempDir(String cookie, String bdstoken) async {
    const dir = '/$netdiskTempDir';
    final json = await _json(
        'GET',
        'https://pan.baidu.com/api/list?clienttype=0&app_id=$_appId&web=1'
            '&channel=chunlei&order=time&desc=1&dir=%2F&num=100&page=1&bdstoken=$bdstoken',
        headers: {
          'Cookie': cookie,
          'User-Agent': _uaWeb,
          'Referer': 'https://pan.baidu.com/disk/main',
        });
    _check(json, '读取百度网盘失败');
    for (final item in jList(json, 'list')) {
      if (jStr(item, 'path') == dir && jInt(item, 'isdir') == 1) return dir;
    }
    final created = await _json(
        'POST',
        'https://pan.baidu.com/api/create?a=commit&channel=chunlei&web=1'
            '&app_id=$_appId&clienttype=0&bdstoken=$bdstoken',
        headers: {
          'Cookie': cookie,
          'User-Agent': _uaWeb,
          'Referer': 'https://pan.baidu.com/disk/main',
        },
        form:
            'path=${Uri.encodeQueryComponent(dir)}&isdir=1&size&block_list=%5B%5D&method=post&dataType=json');
    if (jInt(created, 'errno') == 0) return dir;
    // 并行任务可能刚创建好目录，也可能在根目录后面的分页中。
    if (const {-8, 4, 120}.contains(jInt(created, 'errno'))) {
      final folders = await listTemp();
      if (folders.any((entry) => entry.isDir && entry.id == dir)) return dir;
    }
    _check(created, '创建百度临时转存目录失败');
    throw NetdiskException('无法确认百度临时转存目录');
  }

  @override
  Future<List<NetdiskFile>> listTemp([String dirId = '']) async {
    final cookie = await _cookie();
    if (!cookie.contains('BDUSS=')) throw NetdiskException('百度还没登录');
    final dir = dirId.isEmpty ? '/' : dirId;
    // 和网页版一样带 bdstoken / channel / Referer，不然容易被判成异常请求（8888）。
    final token = await _token(cookie);
    final all = <NetdiskFile>[];
    for (var page = 1; page <= 20; page++) {
      final json = await _json(
          'GET',
          'https://pan.baidu.com/api/list?clienttype=0&app_id=$_appId&web=1'
              '&channel=chunlei&showempty=0&order=time&desc=1'
              '&dir=${Uri.encodeQueryComponent(dir)}&num=100&page=$page'
              '&bdstoken=$token',
          headers: {
            'Cookie': cookie,
            'User-Agent': _uaWeb,
            'X-Requested-With': 'XMLHttpRequest',
            'Referer': 'https://pan.baidu.com/disk/main',
          });
      final errno = jInt(json, 'errno');
      if (errno == -9 || errno == 31066) {
        throw NetdiskException('找不到该目录，请返回我的网盘刷新');
      }
      if (errno == 8888) {
        throw NetdiskException('百度暂时限制操作（errno=8888），请在网页检查账号或稍后刷新');
      }
      _check(json, '读取网盘文件失败');
      if (json['list'] is! List) throw NetdiskException('百度未返回文件列表，请打开网页版查看');
      final items = jList(json, 'list');
      for (final item in items) {
        all.add(NetdiskFile(
          id: jStr(item, 'path'),
          name: jStr(item, 'server_filename'),
          size: jInt(item, 'size'),
          isDir: jInt(item, 'isdir') == 1,
        ));
      }
      if (items.length < 100) break;
    }
    return all;
  }

  @override
  Future<void> deleteTemp(List<NetdiskFile> files) async {
    if (files.isEmpty) return;
    final cookie = await _cookie();
    final bdstoken = await _token(cookie);
    final json = await _json(
        'POST',
        'https://pan.baidu.com/api/filemanager?async=2&onnest=fail&opera=delete'
            '&bdstoken=$bdstoken&newVerify=1&clienttype=0&app_id=$_appId&web=1',
        headers: {'Cookie': cookie, 'User-Agent': _uaWeb},
        form: 'filelist=${Uri.encodeQueryComponent(jsonEncode([
              for (final f in files) f.id
            ]))}');
    _check(json, '删除失败');
  }

  Future<void> _delete(
      List<String> paths, String cookie, String bdstoken) async {
    try {
      await _json(
          'POST',
          'https://pan.baidu.com/api/filemanager?async=2&onnest=fail&opera=delete'
              '&bdstoken=$bdstoken&newVerify=1&clienttype=0&app_id=$_appId&web=1',
          headers: {'Cookie': cookie, 'User-Agent': _uaWeb},
          form: 'filelist=${Uri.encodeQueryComponent(jsonEncode(paths))}');
    } catch (_) {}
  }
}
