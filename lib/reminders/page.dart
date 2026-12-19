import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'store.dart';

/// 独立「待办」插件页：专注待办事项管理（新增、编辑、完成、删除）。
class ReminderPage extends StatefulWidget {
  const ReminderPage({
    super.key,
    this.onBack,
    this.store,
  });

  final VoidCallback? onBack;
  final ReminderStore? store;

  @override
  State<ReminderPage> createState() => _ReminderPageState();
}

class _ReminderPageState extends State<ReminderPage> {
  List<Reminder> _items = const [];
  bool _loading = true;
  String? _error;

  ReminderStore get _store => widget.store ?? reminderStore;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _store.pending();
      list.sort((a, b) {
        if (a.done != b.done) return a.done ? 1 : -1;
        return a.at.compareTo(b.at);
      });
      if (mounted) {
        setState(() {
          _items = list;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = '无法读取待办列表';
          _loading = false;
        });
      }
    }
  }

  Future<void> _editReminder({Reminder? existing}) async {
    final titleController = TextEditingController(text: existing?.title ?? '');
    var target = existing?.at ?? DateTime.now().add(const Duration(minutes: 30));
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(existing == null ? '新建待办' : '编辑待办'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: titleController,
                autofocus: true,
                maxLength: 120,
                decoration: const InputDecoration(
                  labelText: '待办内容',
                  hintText: '例如：交实验报告',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: const Icon(Icons.schedule_rounded, size: 18),
                label: Text(
                  '${target.year}-${target.month.toString().padLeft(2, '0')}-${target.day.toString().padLeft(2, '0')} '
                  '${target.hour.toString().padLeft(2, '0')}:${target.minute.toString().padLeft(2, '0')}',
                ),
                onPressed: () async {
                  final now = DateTime.now();
                  final firstDate = existing != null && existing.at.isBefore(now)
                      ? existing.at
                      : now;
                  final date = await showDatePicker(
                    context: dialogContext,
                    initialDate: target,
                    firstDate: firstDate,
                    lastDate: now.add(const Duration(days: 365 * 2)),
                  );
                  if (date == null || !dialogContext.mounted) return;
                  final time = await showTimePicker(
                    context: dialogContext,
                    initialTime: TimeOfDay.fromDateTime(target),
                  );
                  if (time == null) return;
                  setDialogState(() {
                    target = DateTime(
                      date.year,
                      date.month,
                      date.day,
                      time.hour,
                      time.minute,
                    );
                  });
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                if (titleController.text.trim().isEmpty) return;
                Navigator.pop(dialogContext, true);
              },
              child: Text(existing == null ? '添加' : '保存'),
            ),
          ],
        ),
      ),
    );
    final title = titleController.text.trim();
    titleController.dispose();
    if (ok != true || title.isEmpty) return;
    try {
      if (existing == null) {
        await _store.create(Reminder(title, target));
      } else {
        await _store.update(
          existing,
          existing.copyWith(title: title, at: target),
        );
      }
      await _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('保存待办失败，请检查系统通知/闹钟权限')),
        );
      }
    }
  }

  Future<void> _toggleDone(Reminder item, bool done) async {
    try {
      await _store.setDone(item, done);
      await _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('更新待办状态失败')),
        );
      }
    }
  }

  Future<void> _deleteReminder(Reminder item) async {
    try {
      await _store.delete(item);
      await _reload();
      // 修复：删除待办原来点了立刻生效、无法撤销，跟清空课表要先确认不一致。
      // 改成删完弹一条带"撤销"的提示，比弹确认框更顺手，也能反悔。
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已删除待办：${item.title}'),
            duration: const Duration(seconds: 4),
            action: SnackBarAction(
              label: '撤销',
              onPressed: () => unawaited(_undoDelete(item)),
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('删除待办失败')),
        );
      }
    }
  }

  Future<void> _undoDelete(Reminder item) async {
    try {
      await _store.create(item);
      await _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('撤销失败，待办恢复不了')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.canvas,
      appBar: AppBar(
        leading: widget.onBack == null
            ? null
            : BackButton(onPressed: widget.onBack),
        title: const Text('待办'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            tooltip: '新建待办',
            onPressed: () => _editReminder(),
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Text(
                          _error!,
                          style: TextStyle(color: context.subtle),
                        ),
                      )
                    : _items.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.check_circle_outline_rounded,
                                    size: 38,
                                    color: context.subtle,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    '暂无待办事项',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: context.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    Platform.isWindows
                                        ? '按本机时间通知；也可在「AI 助手」里一句话创建'
                                        : '按本机时间通知，请允许系统通知',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: context.subtle,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 16),
                                  FilledButton.icon(
                                    onPressed: () => _editReminder(),
                                    icon: const Icon(Icons.add_rounded),
                                    label: const Text('新建待办'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.all(16),
                            itemCount: _items.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, i) {
                              final item = _items[i];
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: context.surface,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: context.line),
                                ),
                                child: Row(
                                  children: [
                                    Checkbox(
                                      value: item.done,
                                      onChanged: (v) =>
                                          _toggleDone(item, v ?? false),
                                    ),
                                    Expanded(
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: () =>
                                            _editReminder(existing: item),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 4,
                                            horizontal: 4,
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                item.title,
                                                style: TextStyle(
                                                  fontSize: 14.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: item.done
                                                      ? context.subtle
                                                      : context.ink,
                                                  decoration: item.done
                                                      ? TextDecoration
                                                          .lineThrough
                                                      : null,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                item.time,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: context.subtle,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '删除待办',
                                      onPressed: () => _deleteReminder(item),
                                      icon: Icon(
                                        Icons.delete_outline_rounded,
                                        size: 20,
                                        color: context.subtle,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
          ),
        ),
      ),
    );
  }
}
