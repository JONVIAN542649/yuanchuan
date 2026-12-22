import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'any_security.dart';

/// Bug 3 [4] 手机访问能力：可撤销的细粒度 RPC 授权表，默认全部关闭。
class PhoneRpcPermissions {
  const PhoneRpcPermissions({
    this.clipboardRead = false,
    this.clipboardWrite = false,
    this.fileRead = false,
    this.locationQuery = false,
    this.accessibilityHook = false,
  });

  final bool clipboardRead;
  final bool clipboardWrite;
  final bool fileRead;
  final bool locationQuery;
  final bool accessibilityHook;

  PhoneRpcPermissions copyWith({
    bool? clipboardRead,
    bool? clipboardWrite,
    bool? fileRead,
    bool? locationQuery,
    bool? accessibilityHook,
  }) =>
      PhoneRpcPermissions(
        clipboardRead: clipboardRead ?? this.clipboardRead,
        clipboardWrite: clipboardWrite ?? this.clipboardWrite,
        fileRead: fileRead ?? this.fileRead,
        locationQuery: locationQuery ?? this.locationQuery,
        accessibilityHook: accessibilityHook ?? this.accessibilityHook,
      );

  Map<String, dynamic> toJson() => {
        'clipboardRead': clipboardRead,
        'clipboardWrite': clipboardWrite,
        'fileRead': fileRead,
        'locationQuery': locationQuery,
        'accessibilityHook': accessibilityHook,
      };

  static PhoneRpcPermissions fromJson(Object? raw) {
    if (raw is! Map) return const PhoneRpcPermissions();
    return PhoneRpcPermissions(
      clipboardRead: raw['clipboardRead'] == true,
      clipboardWrite: raw['clipboardWrite'] == true,
      fileRead: raw['fileRead'] == true,
      locationQuery: raw['locationQuery'] == true,
      accessibilityHook: raw['accessibilityHook'] == true,
    );
  }
}

/// 手机端双向鉴权 RPC 处理器（仅限已配对且局域网直连的电脑调用）。
class PhoneRpcService extends ChangeNotifier {
  static const _prefsKey = 'local_file_drop.phone_rpc.permissions.v1';

  PhoneRpcPermissions _permissions = const PhoneRpcPermissions();
  PhoneRpcPermissions get permissions => _permissions;

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        _permissions = PhoneRpcPermissions.fromJson(jsonDecode(raw));
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> update(PhoneRpcPermissions next) async {
    _permissions = next;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(next.toJson()));
    } catch (_) {}
  }

  bool _allowed(String method) => switch (method) {
        'clipboard_read' => _permissions.clipboardRead,
        'clipboard_write' => _permissions.clipboardWrite,
        'file_list' || 'file_read' => _permissions.fileRead,
        'location_query' => _permissions.locationQuery,
        'accessibility_hook_status' => true,
        _ => false,
      };

  Future<Map<String, dynamic>> handleRequest(
    Map<String, dynamic> req, {
    required String sharedDir,
    Future<String?> Function()? readClipboard,
    Future<void> Function(String text)? writeClipboard,
    Iterable<String> secrets = const [],
  }) async {
    final method = '${req['method'] ?? ''}'.trim();
    final params = req['params'] is Map
        ? Map<String, dynamic>.from(req['params'] as Map)
        : const <String, dynamic>{};

    if (method == 'accessibility_hook_status') {
      return {
        'ok': true,
        'data': {
          'hookAvailable': false,
          'enabled': _permissions.accessibilityHook,
          'protocol': 'mobile-mcp-reserved-v1',
          'note': '已预留 Android 无障碍 / Mobile MCP 扩展接口',
        },
      };
    }

    if (!_allowed(method)) {
      return {
        'ok': false,
        'code': 'PERMISSION_DENIED',
        'message': '手机端未开启该项访问权限（$method）',
      };
    }

    try {
      switch (method) {
        case 'clipboard_read':
          final text = readClipboard != null
              ? await readClipboard()
              : (await Clipboard.getData(Clipboard.kTextPlain))?.text;
          return {
            'ok': true,
            'data': {
              'text': AnySecurity.redactSecrets(
                text ?? '',
                knownSecrets: secrets,
              ),
            },
          };
        case 'clipboard_write':
          final text = '${params['text'] ?? ''}';
          if (text.length > 64000) {
            return {
              'ok': false,
              'code': 'PAYLOAD_TOO_LARGE',
              'message': '剪贴板文本超过 64KB 上限',
            };
          }
          if (writeClipboard != null) {
            await writeClipboard(text);
          } else {
            await Clipboard.setData(ClipboardData(text: text));
          }
          return {'ok': true, 'data': {'written': text.length}};
        case 'file_list':
          final target = _resolveJailedPath(sharedDir, '${params['path'] ?? ''}');
          final dir = Directory(target);
          if (!dir.existsSync()) {
            return {'ok': false, 'code': 'NOT_FOUND', 'message': '目录不存在'};
          }
          final entries = <String>[];
          for (final item in dir.listSync(followLinks: false).take(200)) {
            final name = p.basename(item.path);
            entries.add(item is Directory ? '$name/' : name);
          }
          entries.sort();
          return {'ok': true, 'data': {'entries': entries}};
        case 'file_read':
          final rel = '${params['path'] ?? ''}'.trim();
          if (rel.isEmpty) {
            return {'ok': false, 'code': 'BAD_REQUEST', 'message': '缺少文件路径'};
          }
          final target = _resolveJailedPath(sharedDir, rel);
          final file = File(target);
          if (!file.existsSync()) {
            return {'ok': false, 'code': 'NOT_FOUND', 'message': '文件不存在'};
          }
          if (file.lengthSync() > 512 * 1024) {
            return {
              'ok': false,
              'code': 'PAYLOAD_TOO_LARGE',
              'message': '文件超过 512KB 读取限制',
            };
          }
          final raw = utf8.decode(await file.readAsBytes(), allowMalformed: true);
          return {
            'ok': true,
            'data': {
              'text': AnySecurity.redactSecrets(raw, knownSecrets: secrets),
            },
          };
        case 'location_query':
          return {
            'ok': false,
            'code': 'LOCATION_UNAVAILABLE',
            'message': '当前未启用定位插件，暂无法获取实时位置',
          };
        default:
          return {
            'ok': false,
            'code': 'UNKNOWN_METHOD',
            'message': '未知 RPC 方法：$method',
          };
      }
    } on FormatException catch (e) {
      return {
        'ok': false,
        'code': 'PATH_REJECTED',
        'message': e.message,
      };
    } catch (e) {
      return {
        'ok': false,
        'code': 'INTERNAL_ERROR',
        'message': '$e',
      };
    }
  }

  static String _resolveJailedPath(String root, String raw) {
    final cleaned = raw.trim().replaceAll('\\', '/');
    if (cleaned.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(cleaned)) {
      throw const FormatException('禁止使用绝对路径');
    }
    final segments =
        cleaned.split('/').where((s) => s.isNotEmpty && s != '.').toList();
    if (segments.any((s) => s == '..' || s.contains(':'))) {
      throw const FormatException('禁止路径穿越');
    }
    var resolved = p.normalize(root);
    for (final part in segments) {
      resolved = p.join(resolved, part);
      if (FileSystemEntity.typeSync(resolved, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const FormatException('禁止跟随符号链接');
      }
    }
    if (!p.equals(resolved, root) && !p.isWithin(root, resolved)) {
      throw const FormatException('路径越界');
    }
    return resolved;
  }
}
