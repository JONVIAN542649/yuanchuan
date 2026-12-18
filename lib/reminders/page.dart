import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'assistant.dart';
import 'store.dart';

/// 独立「提醒」插件页：专注待提醒事项管理与快速创建。
class ReminderPage extends StatefulWidget {
  const ReminderPage({
    super.key,
    this.onBack,
    this.completion,
    this.store,
  });

  final VoidCallback? onBack;
  final Completion? completion;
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
      list.sort((a, b) => a.at.compareTo(b.at));
      if (mounted) {
        setState(() {
          _items = list;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = '无法读取提醒列表';
          _loading = false;
        });
      }
    }
  }

  Future<void> _addReminder() async {
    final titleController = TextEditingController();
    var target = DateTime.now().add(const Duration(minutes: 30));
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('新建提醒'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: titleController,
                autofocus: true,
                maxLength: 120,
                decoration: const InputDecoration(
                  labelText: '提醒内容',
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
                  final date = await showDatePicker(
                    context: dialogContext,
                    initialDate: target,
                    firstDate: DateTime.now(),
                    lastDate: DateTime.now().add(const Duration(days: 365 * 2)),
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
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    final title = titleController.text.trim();
    titleController.dispose();
    if (ok != true || title.isEmpty) return;
    try {
      await _store.create(Reminder(title, target));
      await _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('创建提醒失败，请检查系统通知/闹钟权限')),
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
        title: const Text('提醒'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            tooltip: '新建提醒',
            onPressed: _addReminder,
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
                                    Icons.notifications_none_rounded,
                                    size: 38,
                                    color: context.subtle,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    '暂无待提醒事项',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: context.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    Platform.isWindows
                                        ? '按本机时间提醒；也可在「AI 助手」里一句话创建'
                                        : '按本机时间提醒，请允许系统通知',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: context.subtle,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 16),
                                  FilledButton.icon(
                                    onPressed: _addReminder,
                                    icon: const Icon(Icons.add_rounded),
                                    label: const Text('新建提醒'),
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
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: context.surface,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: context.line),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.notifications_active_outlined,
                                      size: 20,
                                      color: context.ink,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            item.title,
                                            style: TextStyle(
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w600,
                                              color: context.ink,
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
