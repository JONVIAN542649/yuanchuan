import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../services/chat_store.dart';
import '../services/recent_files.dart';
import '../services/identity_service.dart';
import 'media_util.dart';

class MobileFavorites extends StatefulWidget {
  const MobileFavorites(this.store, {super.key});
  final ChatStore store;

  @override
  State<MobileFavorites> createState() => _MobileFavoritesState();
}

class _MobileFavoritesState extends State<MobileFavorites> {
  ChatStore get store => widget.store;
  String? selected;
  final _picked = <String>{};

  void _toggle(String id) => setState(() {
        if (!_picked.remove(id)) _picked.add(id);
      });

  Future<void> _copyTexts(List<ChatMessage> items) async {
    final texts = items
        .where((m) => _picked.contains(m.id) && m.kind == ChatKind.text)
        .map((m) => m.textContent ?? '')
        .where((text) => text.isNotEmpty);
    if (texts.isEmpty) {
      _toast('所选收藏没有可复制的文字');
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: texts.join('\n')));
      if (mounted) setState(_picked.clear);
      _toast('已复制文字');
    } catch (error) {
      _toast('复制失败：$error');
    }
  }

  Future<String?> _askText({required String title, String initial = ''}) async {
    final controller = TextEditingController(text: initial);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content:
            TextField(controller: controller, autofocus: true, maxLength: 20),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存')),
        ],
      ),
    );
    final value = controller.text.trim();
    controller.dispose();
    return ok == true && value.isNotEmpty ? value : null;
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _createFolder() async {
    final name = await _askText(title: '新建收藏夹文件夹');
    if (name == null) return;
    if (!store.createFolder(name)) {
      _toast('文件夹已存在或名称无效');
      return;
    }
    if (mounted) setState(() => selected = name);
  }

  Future<void> _manageFolder(String folder) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text('管理文件夹「$folder」'),
              dense: true,
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('重命名'),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('删除文件夹（里面的收藏回到未分类）'),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'rename') {
      final name = await _askText(title: '重命名文件夹', initial: folder);
      if (name == null) return;
      if (!store.renameFolder(folder, name)) {
        _toast('文件夹已存在或名称无效');
        return;
      }
      if (mounted) setState(() => selected = name);
    } else if (action == 'delete') {
      store.deleteFolder(folder);
      if (mounted) setState(() => selected = null);
    }
  }

  Future<void> _moveToFolder(List<String> ids) async {
    final choices = store.favoriteFolders.toList();
    final choice = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('移动到收藏夹')),
            ListTile(
                title: const Text('未分类'), onTap: () => Navigator.pop(ctx, -1)),
            for (final (index, name) in choices.indexed)
              ListTile(
                  title: Text(name), onTap: () => Navigator.pop(ctx, index)),
            ListTile(
                leading: const Icon(Icons.add_rounded),
                title: const Text('新建文件夹并移入'),
                onTap: () => Navigator.pop(ctx, -2)),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    String? destination;
    if (choice == -2) {
      final name = await _askText(title: '新建收藏夹文件夹');
      if (name == null) return;
      if (!store.createFolder(name)) {
        _toast('文件夹已存在或名称无效');
        return;
      }
      destination = name;
    } else if (choice >= 0) {
      destination = choices[choice];
      if (!store.favoriteFolders.contains(destination)) {
        _toast('文件夹已不存在');
        return;
      }
    }
    for (final id in ids) {
      store.moveToFolder(id, destination);
    }
    if (mounted) setState(_picked.clear);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final folders = store.favoriteFolders;
          final current = folders.contains(selected) ? selected : null;
          final items = store.notedMessages
              .where((m) => current == null || store.folderOf(m.id) == current)
              .toList();
          _picked.retainAll(items.map((m) => m.id));
          final selecting = _picked.isNotEmpty;
          return PopScope(
            canPop: !selecting,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && selecting) setState(_picked.clear);
            },
            child: Scaffold(
              appBar: AppBar(
                leading: selecting
                    ? IconButton(
                        tooltip: '取消选择',
                        onPressed: () => setState(_picked.clear),
                        icon: const Icon(Icons.close_rounded),
                      )
                    : null,
                title: Text(selecting ? '已选 ${_picked.length} 条' : '收藏夹'),
                actions: [
                  if (selecting) ...[
                    IconButton(
                        tooltip: '复制文本',
                        icon: const Icon(Icons.copy_rounded),
                        onPressed: () => _copyTexts(items)),
                    IconButton(
                        tooltip: '批量移入文件夹',
                        icon: const Icon(Icons.drive_file_move_outlined),
                        onPressed: () => _moveToFolder(_picked.toList())),
                  ] else
                    IconButton(
                        tooltip: '新建文件夹',
                        onPressed: _createFolder,
                        icon: const Icon(Icons.create_new_folder_outlined)),
                ],
              ),
              body: Column(children: [
                if (folders.isNotEmpty && !selecting)
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: [
                      for (final name in <String?>[null, ...folders])
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: GestureDetector(
                            onLongPress:
                                name == null ? null : () => _manageFolder(name),
                            child: ChoiceChip(
                              label: Text(name ?? '全部'),
                              selected: name == current,
                              onSelected: (_) =>
                                  setState(() => selected = name),
                            ),
                          ),
                        ),
                    ]),
                  ),
                Expanded(child: _list(items)),
              ]),
            ),
          );
        },
      );

  Widget _list(List<ChatMessage> items) {
    if (items.isEmpty) {
      return const Center(child: Text('长按聊天消息，添加备注后就会出现在这里'));
    }
    return ListView.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        final text = item.kind == ChatKind.text;
        final folder = store.folderOf(item.id);
        final pending = favoritePending(item);
        return ListTile(
          leading: _picked.isNotEmpty
              ? Icon(_picked.contains(item.id)
                  ? Icons.check_circle
                  : Icons.circle_outlined)
              : Icon(text
                  ? Icons.notes_rounded
                  : Icons.insert_drive_file_outlined),
          title: Text(item.note!, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(
              [
                if (pending) '待同步',
                if (folder != null) folder,
                if (text) item.textContent ?? '' else item.fileName ?? '文件'
              ].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis),
          onLongPress: () {
            HapticFeedback.mediumImpact();
            setState(() => _picked.add(item.id));
          },
          onTap: _picked.isNotEmpty
              ? () => _toggle(item.id)
              : pending
                  ? null
                  : () async {
                      if (!text) {
                        await openMessageFile(context, item);
                        return;
                      }
                      await showDialog<void>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                                title: Text(item.note!),
                                content: SingleChildScrollView(
                                    child:
                                        SelectableText(item.textContent ?? '')),
                                actions: [
                                  TextButton(
                                      onPressed: () => Navigator.pop(ctx),
                                      child: const Text('关闭')),
                                  FilledButton(
                                      onPressed: () {
                                        Clipboard.setData(ClipboardData(
                                            text: item.textContent ?? ''));
                                        Navigator.pop(ctx);
                                      },
                                      child: const Text('复制')),
                                ],
                              ));
                    },
          trailing: _picked.isNotEmpty
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '分类到文件夹',
                      icon: const Icon(Icons.drive_file_move_outlined),
                      onPressed: () => _moveToFolder([item.id]),
                    ),
                    IconButton(
                      tooltip: '移出收藏夹',
                      icon: const Icon(Icons.bookmark_border_rounded),
                      onPressed: () async {
                        final remove = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                                  title: const Text('移出收藏夹？'),
                                  content: const Text('会清空这条备注，保留聊天消息和原文件。'),
                                  actions: [
                                    TextButton(
                                        onPressed: () => Navigator.pop(ctx),
                                        child: const Text('取消')),
                                    TextButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, true),
                                        child: const Text('移出')),
                                  ],
                                ));
                        if (remove == true && context.mounted) {
                          store.setNote(item.id, null);
                        }
                      },
                    ),
                  ],
                ),
        );
      },
    );
  }
}

class RecentDownloads extends StatefulWidget {
  const RecentDownloads(
      {required this.appState, required this.target, super.key});
  final AppState appState;
  final DiscoveredDevice? target;

  @override
  State<RecentDownloads> createState() => _RecentDownloadsState();
}

class _RecentDownloadsState extends State<RecentDownloads> {
  List<RecentFile>? files;
  final selected = <String>{};
  bool loading = false, sending = false;
  String? warning;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    unawaited(refresh());
    timer = Timer.periodic(const Duration(seconds: 30), (_) => refresh());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> refresh() async {
    if (loading || sending) return;
    loading = true;
    final all = <RecentFile>[];
    String? error;
    try {
      final app = widget.appState;
      all.addAll(
          await loadRecentFiles(app.gateway, app.transferManager.records));
      if (!await app.gateway.hasStorageAccess()) error = '未开启文件访问权限，仅显示可读取的文件';
    } catch (_) {
      error = '部分文件无法读取，请检查文件访问权限';
    } finally {
      loading = false;
    }
    if (!mounted) return;
    setState(() {
      warning = error;
      files = recentFiles(all, DateTime.now());
      selected.retainAll(files!.map((f) => f.path));
    });
  }

  Future<void> send() async {
    final target = widget.target;
    if (target == null || selected.isEmpty) return;
    setState(() => sending = true);
    try {
      final items = <TransferItem>[];
      for (final file in recentFiles(files!, DateTime.now())) {
        if (!selected.contains(file.path)) continue;
        final name = p.basename(file.path);
        if (await File(file.path).length() != file.size) {
          throw StateError('文件已变化');
        }
        items.add(TransferItem(
            id: randomId(),
            name: name,
            relativePath: name,
            size: file.size,
            path: file.path));
      }
      if (items.length != selected.length) throw StateError('文件已过期');
      await widget.appState.chatStore.sendFiles(target, items);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已加入发送队列，共 ${items.length} 项')));
        Navigator.pop(context);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('发送失败，请刷新后重新选择文件')));
      }
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = files;
    final target = widget.target;
    return Scaffold(
      appBar: AppBar(title: const Text('最新'), actions: [
        IconButton(
            onPressed: refresh, tooltip: '刷新', icon: const Icon(Icons.refresh)),
      ]),
      body: Column(children: [
        const Padding(
            padding: EdgeInsets.all(12), child: Text('最近一小时 · 到期仅从列表移除')),
        if (warning != null)
          TextButton(
              onPressed: () async {
                await widget.appState.gateway.requestStorageAccess();
                if (mounted) await refresh();
              },
              child: Text(warning!)),
        Expanded(
            child: list == null
                ? const Center(child: CircularProgressIndicator())
                : list.isEmpty
                    ? const Center(child: Text('最近一小时没有可用的下载'))
                    : ListView.builder(
                        itemCount: list.length,
                        itemBuilder: (context, i) {
                          final file = list[i];
                          final name = p.basename(file.path);
                          final image = chatKindIsImage(name);
                          void preview() {
                            unawaited(openMessageFile(
                                context,
                                ChatMessage(
                                  id: file.path,
                                  deviceId: '',
                                  direction: ChatDirection.receive,
                                  kind: image ? ChatKind.image : ChatKind.file,
                                  timestamp: file.time,
                                  fileName: name,
                                  filePath: file.path,
                                  size: file.size,
                                  status: ChatStatus.received,
                                )));
                          }

                          if (target == null) {
                            return ListTile(
                                title: Text(name),
                                subtitle: Text(formatBytes(file.size)),
                                leading: const Icon(
                                    Icons.insert_drive_file_outlined),
                                onTap: preview);
                          }
                          return CheckboxListTile(
                            value: selected.contains(file.path),
                            secondary: IconButton(
                                tooltip: "打开",
                                onPressed: preview,
                                icon: image
                                    ? ClipRRect(
                                        borderRadius: BorderRadius.circular(6),
                                        child: Image.file(File(file.path),
                                            width: 42,
                                            height: 42,
                                            cacheWidth: 128,
                                            fit: BoxFit.cover,
                                            errorBuilder: (_, __, ___) =>
                                                const Icon(
                                                    Icons.image_outlined)))
                                    : const Icon(
                                        Icons.insert_drive_file_outlined)),
                            title: Text(name,
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                                '${TimeOfDay.fromDateTime(file.time).format(context)} · ${formatBytes(file.size)}'),
                            onChanged: sending
                                ? null
                                : (on) => setState(() {
                                      if (on == true) {
                                        selected.add(file.path);
                                      } else {
                                        selected.remove(file.path);
                                      }
                                    }),
                          );
                        })),
      ]),
      bottomNavigationBar: target == null
          ? null
          : SafeArea(
              child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: FilledButton(
                      onPressed: sending || selected.isEmpty ? null : send,
                      child: Text(
                          '发送到 ${target.device.name}（${selected.length}）',
                          overflow: TextOverflow.ellipsis)))),
    );
  }
}
