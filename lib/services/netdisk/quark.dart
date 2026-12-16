import 'dart:async';
import 'dart:convert';

import 'common.dart';

/// 夸克网盘：分享 token → 文件列表 → 免转存取直链（失败再转存到临时目录取链）。
class QuarkProvider implements NetdiskProvider {
  static const _api = 'https://drive-pc.quark.cn/1/clouddrive';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
      'quark-cloud-drive/2.5.20 Chrome/100.0.4896.160 Electron/18.3.5.12-a038f7b798 '
      'Safari/537.36 Channel/pckk_other_ch';
  static const _referer = 'https://pan.quark.cn/';

  @override
  NetdiskPlatform get platform => NetdiskPlatform.quark;

  Future<String> _cookie() => NetdiskAccounts.instance.get(platform);

  Map<String, String> _headers(String cookie) => {
        'Cookie': cookie,
        'User-Agent': _ua,
        'Origin': 'https://pan.quark.cn',
        'Referer': _referer,
        'Content-Type': 'application/json',
      };

  /// 响应里带回的新 __puus / __pus 合并回去，保持登录不掉。
  Future<void> _keepCookie(String used, NdResponse response) async {
    if (used.isEmpty || response.setCookies.isEmpty) return;
    final merged =
        mergeSetCookies(used, response.setCookies, const {'__puus', '__pus'});
    if (merged != used) await NetdiskAccounts.instance.set(platform, merged);
  }

  Future<Map<String, dynamic>> _call(String method, String url,
      {Object? body}) async {
    final cookie = await _cookie();
    final response = await NdHttp.send(method, url,
        headers: _headers(cookie), body: body == null ? null : jsonEncode(body));
    await _keepCookie(cookie, response);
    final json = response.json();
    if (jInt(json, 'status') != 200 && jInt(json, 'code') != 0) {
      final message = jStr(json, 'message');
      throw NetdiskException(_explain(jInt(json, 'code'), message));
    }
    return json;
  }

  String _explain(int code, String message) {
    switch (code) {
      case 31001:
        return '夸克登录已失效，请在“账号”里重新粘贴 Cookie';
      case 23018:
        return '没登录夸克只能下载 50MB 以内的文件，请先在“账号”里登录';
      case 41004:
      case 41006:
        return '提取码不对';
      case 41011:
      case 41012:
        return '分享已失效或被取消';
    }
    return message.isEmpty ? '夸克请求失败（$code）' : message;
  }

  /// 校验 Cookie，返回昵称。
  Future<String> verify(String cookie) async {
    final response = await NdHttp.send('GET', 'https://pan.quark.cn/account/info',
        headers: {'Cookie': cookie, 'User-Agent': _ua});
    final json = response.json();
    final name = jStr(jMap(json, 'data'), 'nickname');
    if (json['success'] != true || name.isEmpty) {
      throw NetdiskException('Cookie 无效或已过期');
    }
    return name;
  }

  @override
  Future<ShareSession> open(ParsedShare share, String? pwd) async {
    final pass = (pwd?.trim().isNotEmpty ?? false) ? pwd!.trim() : (share.pwd ?? '');
    final json = await _call('POST', '$_api/share/sharepage/token?pr=ucpro&fr=pc',
        body: {
          'pwd_id': share.shareId,
          'passcode': pass,
          'support_visit_limit_private_share': true,
        });
    final data = jMap(json, 'data');
    final stoken = jStr(data, 'stoken');
    if (stoken.isEmpty) throw NetdiskException('没有拿到分享凭证');
    return ShareSession(
      platform: platform,
      shareId: share.shareId,
      token: stoken,
      title: jStr(data, 'title'),
      pwd: pass,
    );
  }

  @override
  Future<List<NetdiskFile>> list(ShareSession session, String dirId) async {
    final seen = <String, NetdiskFile>{};
    for (var page = 1; page <= 200; page++) {
      final url = '$_api/share/sharepage/detail?pr=ucpro&fr=pc'
          '&pwd_id=${session.shareId}'
          '&stoken=${Uri.encodeQueryComponent(session.token)}'
          '&pdir_fid=${dirId.isEmpty ? '0' : dirId}'
          '&ver=2&force=0&_page=$page&_size=50&_fetch_banner=0&_fetch_share=0'
          '&fetch_relate_conversation=0&_fetch_total=1'
          '&_sort=file_type:asc,file_name:asc';
      final json = await _call('GET', url);
      final items = jList(jMap(json, 'data'), 'list');
      if (items.isEmpty) break;
      final before = seen.length;
      for (final item in items) {
        final file = NetdiskFile(
          id: jStr(item, 'fid'),
          name: jStr(item, 'file_name'),
          size: jInt(item, 'size'),
          isDir: item is Map && item['dir'] == true,
          parentId: jStr(item, 'pdir_fid'),
          token: jStr(item, 'share_fid_token'),
        );
        seen.putIfAbsent(file.id.isEmpty ? '${file.parentId}/${file.name}' : file.id,
            () => file);
      }
      if (seen.length == before) break;
    }
    return seen.values.toList();
  }

  @override
  Future<DirectLink> link(ShareSession session, NetdiskFile file) async {
    final cookie = await _cookie();
    if (cookie.isEmpty) return _guestLink(session, file);
    try {
      // 登录态免转存：直接用分享凭证换直链。
      final url = await _download(session, file);
      return DirectLink(url: url, headers: await _downloadHeaders());
    } on NetdiskException catch (error) {
      if (error.message.contains('登录已失效')) rethrow;
      // 个别分享必须先转存。
      return _linkBySave(session, file);
    }
  }

  Future<String> _download(ShareSession session, NetdiskFile file) async {
    final json = await _call(
        'POST', '$_api/file/download?pr=ucpro&fr=pc&sys=win32&ve=3.23.2',
        body: {
          'fids': [file.id],
          'fids_token': [file.token],
          'pwd_id': session.shareId,
          'stoken': session.token,
          'speedup_session': '',
          'token': '',
        });
    return _firstUrl(json);
  }

  String _firstUrl(Map<String, dynamic> json) {
    final list = jList(json, 'data');
    final url = list.isEmpty ? '' : jStr(list.first, 'download_url');
    if (url.isEmpty) throw NetdiskException('夸克没有返回下载地址');
    return url;
  }

  Future<Map<String, String>> _downloadHeaders({String? cookie}) async => {
        'Cookie': cookie ?? await _cookie(),
        'User-Agent': _ua,
        'Referer': _referer,
      };

  Future<DirectLink> _guestLink(ShareSession session, NetdiskFile file) async {
    final response = await NdHttp.send(
        'POST', '$_api/file/download?pr=ucpro&fr=pc&sys=win32&ve=3.23.2',
        headers: {'User-Agent': _ua, 'Content-Type': 'application/json'},
        body: jsonEncode({
          'fids': [file.id],
          'fids_token': [file.token],
          'pwd_id': session.shareId,
          'stoken': session.token,
          'speedup_session': '',
          'token': '',
        }));
    final json = response.json();
    if (jInt(json, 'status') != 200 && jInt(json, 'code') != 0) {
      throw NetdiskException(_explain(jInt(json, 'code'), jStr(json, 'message')));
    }
    String pugs = '';
    for (final line in response.setCookies) {
      final pair = line.split(';').first.trim();
      if (pair.startsWith('__pugs=') && pair.length > 7) pugs = pair;
    }
    return DirectLink(
        url: _firstUrl(json), headers: await _downloadHeaders(cookie: pugs));
  }

  Future<DirectLink> _linkBySave(ShareSession session, NetdiskFile file) async {
    final base = await _ensureFolder(netdiskTempDir, '0');
    // 每次转存到新的子目录：夸克对同一目标目录会去重，返回旧的已删 fid。
    final sub = await _createFolder(
        'tr_${DateTime.now().microsecondsSinceEpoch}', base);
    final save = await _call('POST', '$_api/share/sharepage/save?pr=ucpro&fr=pc',
        body: {
          'pwd_id': session.shareId,
          'stoken': session.token,
          'pdir_fid': file.parentId.isEmpty ? '0' : file.parentId,
          'to_pdir_fid': sub,
          'fid_list': [file.id],
          'fid_token_list': [file.token],
          'scene': 'link',
        });
    final taskId = jStr(jMap(save, 'data'), 'task_id');
    if (taskId.isEmpty) throw NetdiskException('转存失败');
    String? savedFid;
    for (var i = 0; i < 15 && savedFid == null; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      try {
        final task = await _call('GET',
            '$_api/task?pr=ucpro&fr=pc&task_id=${Uri.encodeQueryComponent(taskId)}&retry_index=$i');
        final data = jMap(task, 'data');
        final done = jInt(data, 'finished_at') > 0 ||
            jInt(data, 'status') == 2 ||
            jInt(data, 'task_status') == 2;
        if (!done) continue;
        final fids = jList(jMap(data, 'save_as'), 'save_as_top_fids');
        if (fids.isNotEmpty) savedFid = fids.first.toString();
      } catch (_) {}
    }
    if (savedFid == null) throw NetdiskException('转存超时，请稍后重试');
    final json = await _call(
        'POST', '$_api/file/download?pr=ucpro&fr=pc&sys=win32&ve=3.23.2',
        body: {
          'fids': [savedFid]
        });
    return DirectLink(
      url: _firstUrl(json),
      headers: await _downloadHeaders(),
      cleanup: () async {
        try {
          await _call('POST', '$_api/file/delete?pr=ucpro&fr=pc&uc_param_str=',
              body: {
                'action_type': 2,
                'filelist': [sub],
                'exclude_fids': [],
              });
        } catch (_) {}
      },
    );
  }

  Future<String?> _findFolder(String name, String parent) async {
    final json = await _call('GET',
        '$_api/file/sort?pr=ucpro&fr=pc&uc_param_str=&pdir_fid=$parent&_page=1&_size=200&_fetch_total=1&_sort=file_type:asc,updated_at:desc');
    for (final item in jList(jMap(json, 'data'), 'list')) {
      if (item is Map && item['dir'] == true && jStr(item, 'file_name') == name) {
        return jStr(item, 'fid');
      }
    }
    return null;
  }

  @override
  Future<List<NetdiskFile>> listTemp([String dirId = '']) async {
    if ((await _cookie()).isEmpty) throw NetdiskException('夸克还没登录');
    final dir = dirId.isEmpty ? '0' : dirId;
    final all = <NetdiskFile>[];
    for (var page = 1; page <= 20; page++) {
      final json = await _call('GET',
          '$_api/file/sort?pr=ucpro&fr=pc&uc_param_str=&pdir_fid=$dir&_page=$page&_size=100&_fetch_total=1&_sort=file_type:asc,updated_at:desc');
      final items = jList(jMap(json, 'data'), 'list');
      for (final item in items) {
        all.add(NetdiskFile(
          id: jStr(item, 'fid'),
          name: jStr(item, 'file_name'),
          size: jInt(item, 'size'),
          isDir: item is Map && item['dir'] == true,
        ));
      }
      if (items.length < 100) break;
    }
    return all;
  }

  @override
  Future<void> deleteTemp(List<NetdiskFile> files) async {
    if (files.isEmpty) return;
    await _call('POST', '$_api/file/delete?pr=ucpro&fr=pc&uc_param_str=', body: {
      'action_type': 2,
      'filelist': [for (final f in files) f.id],
      'exclude_fids': [],
    });
  }

  Future<String> _ensureFolder(String name, String parent) async {
    final json = await _call('GET',
        '$_api/file/sort?pr=ucpro&fr=pc&uc_param_str=&pdir_fid=$parent&_page=1&_size=50&_fetch_total=1&_sort=file_type:asc,updated_at:desc');
    for (final item in jList(jMap(json, 'data'), 'list')) {
      if (item is Map && item['dir'] == true && jStr(item, 'file_name') == name) {
        return jStr(item, 'fid');
      }
    }
    return _createFolder(name, parent);
  }

  Future<String> _createFolder(String name, String parent) async {
    final json = await _call('POST', '$_api/file?pr=ucpro&fr=pc', body: {
      'pdir_fid': parent,
      'file_name': name,
      'dir_path': '',
      'dir_init_lock': false,
    });
    final fid = jStr(jMap(json, 'data'), 'fid');
    if (fid.isEmpty) throw NetdiskException('在夸克里建临时文件夹失败');
    return fid;
  }
}
