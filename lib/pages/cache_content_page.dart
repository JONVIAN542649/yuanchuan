import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../models/chat_models.dart';
import '../services/app_state.dart';
import '../theme/app_theme.dart';
import '../theme/smooth_scroll.dart';
import 'media_util.dart';

/// T43 新功能：缓存内容——按类型分类展示手机电脑互传（手动发送 + 自动同步）落在本机磁盘上
/// 的全部文件，方便看清楚占了多少空间、按类别清理，而不用去系统文件管理器里自己找。
///
/// 设计上只删磁盘文件本身，不删聊天记录：清理后消息还在，只是再点开会提示“文件已不存在”，
/// 这样不用改 ChatStore 的数据模型，也不会把聊天历史一起清没了。
enum _CacheCategory { image, video, installer, doc, other }

extension on _CacheCategory {
  String get label => switch (this) {
        _CacheCategory.image => '图片',
        _CacheCategory.video => '视频',
        _CacheCategory.installer => '安装包',
        _CacheCategory.doc => '文档',
        _CacheCategory.other => '其他',
      };

  IconData get icon => switch (this) {
        _CacheCategory.image => Icons.image_outlined,
        _CacheCategory.video => Icons.videocam_outlined,
        _CacheCategory.installer => Icons.inventory_2_outlined,
        _CacheCategory.doc => Icons.description_outlined,
        _CacheCategory.other => Icons.insert_drive_file_outlined,
      };
}

_CacheCategory _categoryOf(ChatMessage message, String path) {
  if (message.kind == ChatKind.image) return _CacheCategory.image;
  final lower = path.toLowerCase();
  const video = {'.mp4', '.mov', '.mkv', '.avi', '.webm', '.flv', '.wmv', '.m4v'};
  const installer = {'.apk', '.apks', '.xapk', '.exe', '.msi', '.dmg'};
  const doc = {
    '.pdf', '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx',
    '.txt', '.md', '.zip', '.rar', '.7z',
  };
  final dot = lower.lastIndexOf('.');
  final ext = dot < 0 ? '' : lower.substring(dot);
  if (video.contains(ext)) return _CacheCategory.video;
  if (installer.contains(ext)) return _CacheCategory.installer;
  if (doc.contains(ext)) return _CacheCategory.doc;
  const image = {'.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.heic'};
  if (image.contains(ext)) return _CacheCategory.image;
  return _CacheCategory.other;
}

String formatCacheSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

class _CacheEntry {
  _CacheEntry(this.message, this.path, this.size, this.category);
  final ChatMessage message;
  final String path;
  final int size;
  final _CacheCategory category;
}

class CacheContentPage extends StatefulWidget {
  const CacheContentPage({required this.appState, required this.deviceId, super.key});

  final AppState appState;
  final String deviceId;

  @override
  State<CacheContentPage> createState() => _CacheContentPageState();
}

class _CacheContentPageState extends State<CacheContentPage> {
  final _scroll = SmoothScrollController();
  List<_CacheEntry>? _entries;
  _CacheCategory? _filter;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _load() {
    final messages = widget.appState.chatStore.messagesOf(widget.deviceId);
    final entries = <_CacheEntry>[];
    for (final message in messages) {
      if (message.kind == ChatKind.text) continue;
      final path = localPathOf(message);
      if (path == null) continue;
      int size;
      try {
        size = File(path).lengthSync();
      } catch (_) {
        continue;
      }
      entries.add(_CacheEntry(message, path, size, _categoryOf(message, path)));
    }
    entries.sort((a, b) => b.message.timestamp.compareTo(a.message.timestamp));
    setState(() => _entries = entries);
  }

  Future<void> _deleteOne(_CacheEntry entry) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除这个文件？'),
        content: Text('只删除本机磁盘上的文件（${entry.message.fileName ?? ''}），'
            '聊天记录里的消息还在，不会重新下载。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await File(entry.path).delete();
    } catch (_) {}
    _load();
  }

  Future<void> _deleteCategory(_CacheCategory category, List<_CacheEntry> items) async {
    final totalSize = items.fold<int>(0, (a, b) => a + b.size);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('清空「${category.label}」缓存？'),
        content: Text('共 ${items.length} 个文件，${formatCacheSize(totalSize)}。'
            '只删磁盘文件，聊天记录还在。清空后无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    for (final item in items) {
      try {
        await File(item.path).delete();
      } catch (_) {}
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    return Scaffold(
      backgroundColor: context.canvas,
      appBar: AppBar(title: const Text('缓存内容')),
      body: entries == null
          ? const Center(child: CircularProgressIndicator())
          : _body(entries),
    );
  }

  Widget _body(List<_CacheEntry> entries) {
    if (entries.isEmpty) {
      return Center(
        child: Text('还没有缓存的文件', style: TextStyle(color: context.subtle)),
      );
    }
    final byCategory = <_CacheCategory, List<_CacheEntry>>{};
    for (final entry in entries) {
      byCategory.putIfAbsent(entry.category, () => []).add(entry);
    }
    final totalSize = entries.fold<int>(0, (a, b) => a + b.size);
    final filter = _filter;
    final visibleCategories = _CacheCategory.values
        .where((c) => byCategory.containsKey(c))
        .where((c) => filter == null || filter == c)
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Text('共占用 ${formatCacheSize(totalSize)} · ${entries.length} 个文件',
                  style: TextStyle(fontSize: 13, color: context.subtle)),
            ],
          ),
        ),
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              for (final category in _CacheCategory.values)
                if (byCategory.containsKey(category))
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                      avatar: Icon(category.icon, size: 15),
                      label: Text(
                          '${category.label} (${byCategory[category]!.length})'),
                      selected: _filter == category,
                      onSelected: (selected) =>
                          setState(() => _filter = selected ? category : null),
                    ),
                  ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              for (final category in visibleCategories) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 2),
                  child: Row(
                    children: [
                      Icon(category.icon, size: 16, color: context.subtle),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${category.label} · ${formatCacheSize(byCategory[category]!.fold<int>(0, (a, b) => a + b.size))}',
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: context.ink),
                        ),
                      ),
                      TextButton(
                        onPressed: () =>
                            unawaited(_deleteCategory(category, byCategory[category]!)),
                        child: const Text('清空'),
                      ),
                    ],
                  ),
                ),
                for (final entry in byCategory[category]!)
                  ListTile(
                    dense: true,
                    leading: Icon(category.icon, color: context.subtle),
                    title: Text(entry.message.fileName ?? '未命名',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(formatCacheSize(entry.size),
                        style: TextStyle(fontSize: 11.5, color: context.subtle)),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline_rounded, size: 19),
                      onPressed: () => unawaited(_deleteOne(entry)),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
