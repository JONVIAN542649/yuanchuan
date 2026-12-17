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
import '../services/identity_service.dart';
import 'media_util.dart';

class MobileFavorites extends StatelessWidget {
  const MobileFavorites(this.store, {super.key});
  final ChatStore store;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('收藏夹')),
        body: ListenableBuilder(
            listenable: store,
            builder: (context, _) {
              final items = store.notedMessages;
              if (items.isEmpty) {
                return const Center(child: Text('长按聊天消息，添加备注后就会出现在这里'));
              }
              return ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final item = items[index];
                  final text = item.kind == ChatKind.text;
                  final folder = store.folderOf(item.id);
                  return ListTile(
                    leading: Icon(text
                        ? Icons.notes_rounded
                        : Icons.insert_drive_file_outlined),
                    title: Text(item.note!,
                        maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                        [
                          if (folder != null) folder,
                          if (text)
                            item.textContent ?? ''
                          else
                            item.fileName ?? '文件'
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis),
                    onTap: () async {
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
                    trailing: IconButton(
                      tooltip: '移出收藏夹',
                      icon: const Icon(Icons.bookmark_rounded),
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
                  );
                },
              );
            }),
      );
}

typedef RecentFile = ({String path, int size, DateTime time});

List<RecentFile> recentFiles(Iterable<RecentFile> items, DateTime now) {
  final files = <String, RecentFile>{};
  for (final item in items) {
    final age = now.difference(item.time);
    if (age.isNegative || age >= const Duration(hours: 1)) continue;
    final previous = files[item.path];
    if (previous == null || previous.time.isBefore(item.time)) {
      files[item.path] = item;
    }
  }
  return files.values.toList()..sort((a, b) => b.time.compareTo(a.time));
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
      final now = DateTime.now();
      for (final record in app.transferManager.records) {
        final path = record.savePath;
        if (path != null &&
            record.direction == TransferDirection.receiving &&
            record.status == TransferStatus.completed &&
            now.difference(record.updatedAt) < const Duration(hours: 1) &&
            await File(path).exists()) {
          all.add((path: path, size: record.size, time: record.updatedAt));
        }
      }
      for (final entry in await app.gateway.recentDownloads()) {
        all.add((
          path: entry['path'] as String,
          size: entry['size'] as int,
          time: DateTime.fromMillisecondsSinceEpoch(entry['time'] as int)
        ));
      }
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
