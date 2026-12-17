import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../services/recent_files.dart';

class PhoneRecentDialog extends StatefulWidget {
  const PhoneRecentDialog(
      {required this.appState, required this.device, super.key});
  final AppState appState;
  final DiscoveredDevice device;

  @override
  State<PhoneRecentDialog> createState() => _PhoneRecentDialogState();
}

class _PhoneRecentDialogState extends State<PhoneRecentDialog> {
  List<RecentEntry>? files;
  final selected = <String>{};
  String? error;
  bool access = true;
  Completer<List<String>>? choice;
  Timer? expiry;

  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  @override
  void dispose() {
    expiry?.cancel();
    if (choice?.isCompleted == false) choice!.complete([]);
    super.dispose();
  }

  Future<void> load() async {
    setState(() {
      files = null;
      selected.clear();
      error = null;
      choice = null;
    });
    try {
      final count = await widget.appState.transferManager
          .browseRecent(widget.device.device.id, (entries, canRead) {
        if (!mounted) return Future.value(<String>[]);
        setState(() {
          files = entries;
          access = canRead;
          choice = Completer<List<String>>();
        });
        expiry = Timer(const Duration(seconds: 165), () {
          if (choice?.isCompleted == false) {
            choice!.complete([]);
            if (mounted) setState(() => error = '本次共享已结束，请重新连接');
          }
        });
        return choice!.future;
      });
      if (mounted && count > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('手机已将 $count 个文件加入发送队列，请在聊天中查看进度')));
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        setState(() =>
            error = e is StateError ? e.message : '连接中断，请确认两端都已更新并保持原传在线');
      }
    } finally {
      expiry?.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = files;
    final sending = choice?.isCompleted == true;
    final screen = MediaQuery.sizeOf(context);
    final compact = screen.width < 520 || screen.height < 480;
    return AlertDialog(
      insetPadding: compact
          ? const EdgeInsets.symmetric(horizontal: 14, vertical: 16)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      title: const Text('手机最新'),
      content: SizedBox(
        width: compact ? (screen.width - 76).clamp(200.0, 470.0) : 470,
        height: compact ? (screen.height - 190).clamp(160.0, 340.0) : 340,
        child: error != null
            ? Center(child: Text(error!))
            : list == null || sending
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text(sending ? '正在通知手机发送…' : '正在连接手机获取最新文件…（未开启“始终允许”时请在手机上确认）'),
                      ])
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                        Text(
                            '最近一小时 · ${list.length} 项${access ? '' : ' · 手机文件访问权限受限'}'),
                        const Divider(),
                        Expanded(
                            child: list.isEmpty
                                ? const Center(child: Text('没有最近下载的文件'))
                                : ListView.builder(
                                    itemCount: list.length,
                                    itemBuilder: (ctx, index) {
                                      final file = list[index];
                                      return CheckboxListTile(
                                        dense: true,
                                        title: Text(file.name,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis),
                                        subtitle: Text(
                                            '${TimeOfDay.fromDateTime(file.time).format(ctx)} · ${formatBytes(file.size)}'),
                                        value: selected.contains(file.id),
                                        onChanged: (value) => setState(() {
                                          if (value == true) {
                                            selected.add(file.id);
                                          } else {
                                            selected.remove(file.id);
                                          }
                                        }),
                                      );
                                    })),
                      ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        if (error != null)
          FilledButton(onPressed: load, child: const Text('重新连接'))
        else if (list != null && list.isNotEmpty && !sending) ...[
          TextButton(
              onPressed: () => setState(() {
                    if (selected.length == list.length) {
                      selected.clear();
                    } else {
                      selected.addAll(list.map((e) => e.id));
                    }
                  }),
              child: Text(selected.length == list.length ? '取消全选' : '全选')),
          FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () {
                      expiry?.cancel();
                      setState(() => choice!.complete(selected.toList()));
                    },
              child: Text('接收（${selected.length}）')),
        ],
      ],
    );
  }
}
