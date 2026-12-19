import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../models/chat_models.dart';
import '../services/app_state.dart';
import '../theme/app_theme.dart';
import '../theme/smooth_scroll.dart';
import '../services/received_cleanup.dart';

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
  const video = {
    '.mp4',
    '.mov',
    '.mkv',
    '.avi',
    '.webm',
    '.flv',
    '.wmv',
    '.m4v'
  };
  const installer = {'.apk', '.apks', '.xapk', '.exe', '.msi', '.dmg'};
  const doc = {
    '.pdf',
    '.doc',
    '.docx',
    '.xls',
    '.xlsx',
    '.ppt',
    '.pptx',
    '.txt',
    '.md',
    '.zip',
    '.rar',
    '.7z',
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
  const CacheContentPage(
      {required this.appState, required this.deviceId, super.key});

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

  final _selected = <String>{};
  bool _busy = false;
  ReceivedCleanup? _guard;
  Future<void> _load() async {
    final app = widget.appState;
    final store = app.chatStore;
    try {
      _guard = ReceivedCleanup(await app.gateway.receiveDirectory(),
          () => store.allMessages, () => store.transferManager.records);
    } on FileSystemException {
      if (mounted) setState(() => _entries = []);
      return;
    }
    if (!mounted) return;
    _selected.clear();
    final entries = <_CacheEntry>[];
    for (final message in store.messagesOf(widget.deviceId)) {
      if (_guard!.receipt(message) == null) continue;
      final path = message.filePath!;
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

  Future<void> _deleteSelected() async {
    final items = _entries!.where((e) => _selected.contains(e.path)).toList();
    if (_busy || items.isEmpty) return;
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text('删除选中的 ${items.length} 个收件？'),
                content: SingleChildScrollView(
                    child: Text(
                        '本机文件将永久删除，聊天记录保留。\n\n${items.map((e) => e.path).join("\n")}')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('确认删除')),
                ]));
    if (!mounted || ok != true) return;
    setState(() => _busy = true);
    var removed = 0;
    for (final item in items) {
      if (await _guard!.remove(item.message)) removed++;
    }
    if (!mounted) return;
    await _load();
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('已删除 $removed 个，跳过 ${items.length - removed} 个')));
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    return Scaffold(
      backgroundColor: context.canvas,
      appBar: AppBar(title: const Text('清理收到的文件'), actions: [
        TextButton(
            onPressed: _busy || _selected.isEmpty ? null : _deleteSelected,
            child: Text(_busy ? '核验中…' : '删除 (${_selected.length})')),
      ]),
      body: entries == null
          ? const Center(child: CircularProgressIndicator())
          : _body(entries),
    );
  }

  Widget _body(List<_CacheEntry> entries) {
    if (entries.isEmpty) {
      return Center(
        child: Text('没有可安全清理的收件', style: TextStyle(color: context.subtle)),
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
                    ],
                  ),
                ),
                for (final entry in byCategory[category]!)
                  ListTile(
                    dense: true,
                    leading: Checkbox(
                        value: _selected.contains(entry.path),
                        onChanged: _busy
                            ? null
                            : (checked) => setState(() {
                                  if (checked == true) {
                                    _selected.add(entry.path);
                                  } else {
                                    _selected.remove(entry.path);
                                  }
                                })),
                    title: Text(entry.message.fileName ?? '未命名',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(formatCacheSize(entry.size),
                        style:
                            TextStyle(fontSize: 11.5, color: context.subtle)),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
