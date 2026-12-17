import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 原传内置网盘下载（电脑端）。接口实现参考了开源项目 YunX-Desktop（AGPL-3.0），
/// 由原传自行维护，不跟随上游更新。只支持百度网盘、夸克网盘、迅雷云盘。

enum NetdiskPlatform {
  baidu('百度网盘'),
  quark('夸克网盘'),
  xunlei('迅雷云盘');

  const NetdiskPlatform(this.label);

  final String label;
}

class NetdiskException implements Exception {
  NetdiskException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 从链接 / 整段分享文案里识别出的分享。
class ParsedShare {
  const ParsedShare(this.platform, this.shareId, this.pwd);

  final NetdiskPlatform platform;
  final String shareId;
  final String? pwd;
}

final _shareUrl = RegExp(
  r'https?://pan\.(quark\.cn|xunlei\.com|baidu\.com)/s/([A-Za-z0-9_-]+)',
  caseSensitive: false,
);
final _pwdInUrl = RegExp(r'[?&]pwd=([A-Za-z0-9]+)');
final _pwdInText = RegExp(r'(?:提取码|访问码|密码)\s*[：:]\s*([A-Za-z0-9]{4,8})');

ParsedShare? parseShareLink(String text) {
  for (final match in _shareUrl.allMatches(text)) {
    final domain = match.group(1)!.toLowerCase();
    final id = match.group(2)!;
    final query = text.substring(match.end).split(RegExp(r'[\s，。；]')).first;
    final pwd = _pwdInUrl.firstMatch(query)?.group(1) ??
        _pwdInText.firstMatch(text)?.group(1);
    switch (domain) {
      case 'quark.cn':
        return ParsedShare(NetdiskPlatform.quark, id, pwd);
      case 'xunlei.com':
        return ParsedShare(NetdiskPlatform.xunlei, id, pwd);
      case 'baidu.com':
        if (id.startsWith('1') && id.length > 1) {
          return ParsedShare(NetdiskPlatform.baidu, id.substring(1), pwd);
        }
    }
  }
  return null;
}

/// 分享里的一个文件 / 文件夹。
class NetdiskFile {
  const NetdiskFile({
    required this.id,
    required this.name,
    required this.size,
    required this.isDir,
    this.parentId = '',
    this.protected = false,
    this.token = '',
  });

  /// 文件 id（百度：文件夹是路径，文件是 fs_id）。
  final String id;
  final String name;
  final int size;
  final bool isDir;
  final String parentId;
  final bool protected;

  /// 夸克的 share_fid_token。
  final String token;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'size': size,
        'isDir': isDir,
        'parentId': parentId,
        if (protected) 'protected': true,
        'token': token,
      };

  static NetdiskFile fromJson(Map<String, dynamic> json) => NetdiskFile(
        id: json['id'] as String,
        name: json['name'] as String,
        size: (json['size'] as num?)?.toInt() ?? 0,
        isDir: json['isDir'] == true,
        protected: json['protected'] == true,
        parentId: json['parentId'] as String? ?? '',
        token: json['token'] as String? ?? '',
      );
}

/// 打开一个分享后的会话。
class ShareSession {
  ShareSession({
    required this.platform,
    required this.shareId,
    required this.token,
    this.title = '',
    this.pwd = '',
  });

  final NetdiskPlatform platform;
  final String shareId;

  /// 夸克 stoken / 百度 sekey / 迅雷 pass_code_token。
  final String token;
  final String title;
  final String pwd;

  /// 平台私有数据（百度 share_id、uk）。
  final Map<String, String> extra = {};

  Map<String, Object?> toJson() => {
        'platform': platform.name,
        'shareId': shareId,
        'token': token,
        'title': title,
        'pwd': pwd,
        'extra': extra,
      };

  static ShareSession fromJson(Map<String, dynamic> json) {
    final session = ShareSession(
      platform: NetdiskPlatform.values.byName(json['platform'] as String),
      shareId: json['shareId'] as String,
      token: json['token'] as String? ?? '',
      title: json['title'] as String? ?? '',
      pwd: json['pwd'] as String? ?? '',
    );
    final extra = json['extra'];
    if (extra is Map) {
      extra.forEach((k, v) => session.extra[k.toString()] = v.toString());
    }
    return session;
  }
}

/// 能直接下载的链接。
class DirectLink {
  DirectLink({
    required this.url,
    required this.headers,
    this.cleanup,
  });

  final String url;
  final Map<String, String> headers;

  /// 下载结束后清理网盘里的临时转存（失败也不影响）。
  final Future<void> Function()? cleanup;
}

abstract class NetdiskProvider {
  NetdiskPlatform get platform;

  Future<ShareSession> open(ParsedShare share, String? pwd);

  /// [dirId] 为空表示分享的根目录。
  Future<List<NetdiskFile>> list(ShareSession session, String dirId);

  Future<DirectLink> link(ShareSession session, NetdiskFile file);

  /// 列出自己网盘里某个文件夹的内容（[dirId] 为空 = 根目录），用于清理转存。
  Future<List<NetdiskFile>> listTemp([String dirId = '']);

  /// 删除自己网盘里的这些文件 / 文件夹。
  Future<void> deleteTemp(List<NetdiskFile> files);
}

// ───────────── HTTP ─────────────

class NdResponse {
  NdResponse(this.status, this.body, this.setCookies);

  final int status;
  final String body;
  final List<String> setCookies;

  Map<String, dynamic> json() {
    try {
      final value = jsonDecode(body);
      if (value is Map<String, dynamic>) return value;
    } catch (_) {}
    throw NetdiskException('服务器返回的内容看不懂（HTTP $status）');
  }
}

class NdHttp {
  NdHttp._();

  static final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 20);

  static Future<NdResponse> send(
    String method,
    String url, {
    Map<String, String> headers = const {},
    String? body,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    try {
      final request =
          await _client.openUrl(method, Uri.parse(url)).timeout(timeout);
      headers.forEach((key, value) {
        if (value.isNotEmpty) request.headers.set(key, value);
      });
      if (body != null) {
        final bytes = utf8.encode(body);
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close().timeout(timeout);
      final text = await const Utf8Decoder(allowMalformed: true)
          .bind(response)
          .join()
          .timeout(timeout);
      return NdResponse(response.statusCode, text,
          response.headers[HttpHeaders.setCookieHeader] ?? const []);
    } on TimeoutException {
      throw NetdiskException('网络超时，请检查网络后重试');
    } on SocketException catch (error) {
      throw NetdiskException('网络连接失败：${error.message}');
    } on HandshakeException {
      throw NetdiskException('安全连接失败，请检查网络或代理设置');
    }
  }
}

// ───────────── 小工具 ─────────────

String jStr(Object? map, String key) {
  if (map is! Map) return '';
  final value = map[key];
  return value == null ? '' : value.toString();
}

int jInt(Object? map, String key) {
  if (map is! Map) return 0;
  final value = map[key];
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

Map<String, dynamic> jMap(Object? map, String key) {
  if (map is! Map) return const {};
  final value = map[key];
  return value is Map<String, dynamic> ? value : const {};
}

List<dynamic> jList(Object? map, String key) {
  if (map is! Map) return const [];
  final value = map[key];
  return value is List ? value : const [];
}

String randomHex(int length) {
  final random = Random.secure();
  const hex = '0123456789abcdef';
  return List.generate(length, (_) => hex[random.nextInt(16)]).join();
}

/// 把响应 Set-Cookie 里指定的几项合并回原 Cookie 串。
String mergeSetCookies(
    String original, List<String> setCookies, Set<String> tracked) {
  var cookie = original;
  for (final line in setCookies) {
    final pair = line.split(';').first.trim();
    final eq = pair.indexOf('=');
    if (eq <= 0) continue;
    final name = pair.substring(0, eq);
    if (!tracked.contains(name)) continue;
    cookie = setCookieValue(cookie, name, pair.substring(eq + 1));
  }
  return cookie;
}

String setCookieValue(String cookie, String name, String value) {
  final parts = cookie
      .split(';')
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList();
  final index = parts.indexWhere((part) => part.startsWith('$name='));
  if (index >= 0) {
    parts[index] = '$name=$value';
  } else {
    parts.add('$name=$value');
  }
  return parts.join('; ');
}

/// 用户粘贴的 Cookie：去掉 “Cookie:” 前缀和换行。
String cleanCookie(String raw) {
  var text = raw.trim();
  if (text.toLowerCase().startsWith('cookie:')) text = text.substring(7);
  return text.replaceAll(RegExp(r'[\r\n]+'), '').trim();
}

Map<String, dynamic> jwtPayload(String token) {
  try {
    final parts = token.split('.');
    if (parts.length < 2) return const {};
    final text = utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
    final value = jsonDecode(text);
    return value is Map<String, dynamic> ? value : const {};
  } catch (_) {
    return const {};
  }
}

// ───────────── 账号 ─────────────

/// 三个网盘的登录凭据，存在系统加密存储里。
class NetdiskAccounts {
  NetdiskAccounts._();

  static final instance = NetdiskAccounts._();

  static const _storage = FlutterSecureStorage();
  final Map<NetdiskPlatform, String> _cache = {};
  Future<void>? _loading;
  Future<void> _writes = Future.value();

  String _key(NetdiskPlatform platform) => 'netdisk.${platform.name}';

  Future<void> _load() => _loading ??= _readAccounts();

  Future<void> _readAccounts() async {
    for (final platform in NetdiskPlatform.values) {
      try {
        final value = await _storage.read(key: _key(platform));
        if (value != null && value.isNotEmpty) _cache[platform] = value;
      } catch (_) {}
    }
  }

  Future<String> get(NetdiskPlatform platform) async {
    await _load();
    return _cache[platform] ?? '';
  }

  Future<void> set(NetdiskPlatform platform, String value, {String? expected}) {
    final write = _writes.then((_) async {
      await _load();
      // 续期请求可能晚于退出或换号返回，不允许它恢复旧账号。
      if (expected != null && (_cache[platform] ?? '') != expected) return;
      try {
        if (value.isEmpty) {
          await _storage.delete(key: _key(platform));
          _cache.remove(platform);
        } else {
          await _storage.write(key: _key(platform), value: value);
          _cache[platform] = value;
        }
      } catch (_) {
        throw NetdiskException('无法更新本机加密存储，请重试');
      }
    });
    _writes = write.catchError((Object _) {});
    return write;
  }
}

/// 网盘里临时转存用的文件夹名。
const netdiskTempDir = '原传临时转存';
