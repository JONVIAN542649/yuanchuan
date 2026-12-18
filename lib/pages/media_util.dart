import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/chat_models.dart';

/// 聊天里的图片 / 文件：两端共用的显示与打开逻辑。
///
/// 手机发出去的文件只有 content:// 地址（没有本地路径），以前显示时只认
/// 本地路径，于是手机自己发的图片不显示、点开说“不存在”。这里两种都支持：
/// - 本地路径：直接读文件；
/// - content:// 地址：交给系统读取（缩略图走原生，打开走系统 VIEW）。

const _system = MethodChannel('local_file_drop/system');

/// 消息对应的本地文件（存在才返回）。
String? localPathOf(ChatMessage message) {
  final path = message.filePath;
  if (path == null || path.isEmpty || path.startsWith('content://')) return null;
  return File(path).existsSync() ? path : null;
}

/// 消息对应的 content:// 地址（手机发出的文件）。
String? contentUriOf(ChatMessage message) {
  final path = message.filePath;
  if (path != null && path.startsWith('content://')) return path;
  return null;
}

bool canOpenMessage(ChatMessage message) =>
    localPathOf(message) != null || contentUriOf(message) != null;

bool favoritePending(ChatMessage message) {
  if (message.kind == ChatKind.text) {
    return message.textContent == null ||
        message.textContent!.endsWith('\n…（超长已截断）');
  }
  if (contentUriOf(message) != null) return false;
  final path = localPathOf(message);
  return path == null || File(path).statSync().size != message.size;
}

/// 打开文件：电脑在资源管理器里选中它；手机用系统应用打开。
Future<bool> openMessageFile(BuildContext context, ChatMessage message) async {
  final local = localPathOf(message);
  final uri = contentUriOf(message);
  if (local == null && uri == null) {
    _toast(context, '文件已不存在或已被移动');
    return false;
  }
  try {
    if (Platform.isWindows && local != null) {
      // 双击就是打开：用默认程序打开；按住 Shift 点是在文件夹里显示。
      if (HardwareKeyboard.instance.isShiftPressed) {
        await Process.run('explorer.exe', ['/select,$local']);
      } else {
        await Process.run('cmd', ['/c', 'start', '', local], runInShell: false);
      }
      return true;
    }
    if (Platform.isAndroid) {
      final ok = await _system.invokeMethod<bool>(
              uri != null ? 'openUri' : 'openPath',
              uri != null
                  ? {'uri': uri, 'name': message.fileName ?? ''}
                  : {'path': local}) ??
          false;
      if (!ok && context.mounted) _toast(context, '没有可以打开这个文件的应用');
      return ok;
    }
    if (local != null) {
      await Process.run(Platform.isMacOS ? 'open' : 'xdg-open', [local]);
      return true;
    }
  } catch (error) {
    if (context.mounted) _toast(context, '打开失败：$error');
  }
  return false;
}

/// 在文件夹中显示（电脑端）。
Future<void> revealMessageFile(BuildContext context, ChatMessage message) async {
  final local = localPathOf(message);
  if (local == null) {
    _toast(context, '文件已不存在或已被移动');
    return;
  }
  if (Platform.isWindows) {
    await Process.run('explorer.exe', ['/select,$local']);
  }
}

void _toast(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(text)));
}

/// content:// 图片的缩略图缓存（原生解码成 JPEG 字节）。
final Map<String, Future<Uint8List?>> _thumbCache = {};

Future<Uint8List?> _thumbnail(String uri) => _thumbCache.putIfAbsent(uri,
    () => _system.invokeMethod<Uint8List>('thumbnail', {'uri': uri, 'size': 720})
        .catchError((Object _) => null));

/// 消息里的图片。没有可显示的图时返回 null，由调用方退回文件卡片。
Widget? messageImage(
  ChatMessage message, {
  double maxWidth = 320,
  double maxHeight = 260,
  BorderRadius radius = const BorderRadius.all(Radius.circular(16)),
  Widget Function()? onError,
}) {
  if (message.kind != ChatKind.image) return null;
  final local = localPathOf(message);
  final uri = contentUriOf(message);
  Widget? image;
  if (local != null) {
    image = Image.file(
      File(local),
      fit: BoxFit.cover,
      cacheWidth: (maxWidth * 2).round(),
      gaplessPlayback: true,
      errorBuilder: (context, error, stack) =>
          onError?.call() ?? const SizedBox.shrink(),
    );
  } else if (uri != null && !kIsWeb && Platform.isAndroid) {
    image = FutureBuilder<Uint8List?>(
      future: _thumbnail(uri),
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes != null) {
          return Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true);
        }
        if (snapshot.connectionState == ConnectionState.done) {
          return onError?.call() ?? const SizedBox.shrink();
        }
        return const SizedBox(width: 160, height: 120);
      },
    );
  }
  if (image == null) return null;
  return ClipRRect(
    borderRadius: radius,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
      child: image,
    ),
  );
}
