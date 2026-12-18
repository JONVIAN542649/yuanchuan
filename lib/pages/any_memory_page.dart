// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/any_memory.dart';
import '../theme/app_theme.dart';

/// Any 长期记忆（CORE.md）查看、编辑、删除与撤销页面。
class AnyMemoryPage extends StatefulWidget {
  const AnyMemoryPage({required this.memoryStore, super.key});

  final AnyMemoryStore memoryStore;

  @override
  State<AnyMemoryPage> createState() => _AnyMemoryPageState();
}

class _AnyMemoryPageState extends State<AnyMemoryPage> {
  Future<void> _editEntry({AnyMemoryEntry? existing}) async {
    final controller = TextEditingController(text: existing?.text ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(existing == null ? '新增记忆' : '编辑记忆'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 4,
          maxLength: 500,
          decoration: const InputDecoration(
            hintText: '仅记录明确事实、偏好或纠偏（如：默认周日晚上看下周课表）',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (controller.text.trim().isEmpty) return;
              Navigator.pop(dialogContext, true);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    final text = controller.text.trim();
    controller.dispose();
    if (ok != true || text.isEmpty) return;
    try {
      if (existing == null) {
        await widget.memoryStore.add(text, source: 'user_said');
      } else {
        await widget.memoryStore.update(existing.id, text);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  Future<void> _deleteEntry(AnyMemoryEntry entry) async {
    await widget.memoryStore.remove(entry.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('已删除记忆'),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () => widget.memoryStore.undoDelete(),
        ),
      ),
    );
  }

  String _sourceLabel(String source) => switch (source) {
        'user_said' => '用户陈述',
        'user_correction' => '用户纠偏',
        'schedule' => '课表',
        'exam' => '考试',
        'grade' => '成绩',
        'favorite' => '收藏',
        'web' => '联网',
        'chat' => '聊天',
        'tool' => '工具核验',
        _ => source,
      };

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.memoryStore,
      builder: (context, _) {
        final entries = widget.memoryStore.activeEntries;
        return Scaffold(
          backgroundColor: context.canvas,
          appBar: AppBar(
            title: const Text('记忆库'),
            actions: [
              if (widget.memoryStore.canUndoDelete)
                IconButton(
                  tooltip: '撤销上次删除',
                  icon: const Icon(Icons.undo_rounded),
                  onPressed: () => widget.memoryStore.undoDelete(),
                ),
              IconButton(
                tooltip: '复制 CORE.md',
                icon: const Icon(Icons.copy_rounded),
                onPressed: () async {
                  await Clipboard.setData(
                    ClipboardData(text: widget.memoryStore.coreMarkdown),
                  );
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已复制 CORE.md')),
                    );
                  }
                },
              ),
              IconButton(
                tooltip: '新增记忆',
                icon: const Icon(Icons.add_rounded),
                onPressed: () => _editEntry(),
              ),
            ],
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 740),
                child: entries.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.menu_book_outlined,
                                size: 38,
                                color: context.subtle,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                '暂无长期记忆',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: context.ink,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '只记录你明确陈述、纠偏或工具核验过的事实，拒绝写入猜测。',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: context.subtle,
                                ),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 16),
                              FilledButton.icon(
                                onPressed: () => _editEntry(),
                                icon: const Icon(Icons.add_rounded),
                                label: const Text('新增记忆'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: entries.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (_, i) {
                          final entry = entries[i];
                          final ts =
                              entry.updatedAt.toLocal().toString().substring(0, 16);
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
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: () => _editEntry(existing: entry),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          entry.text,
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            color: context.ink,
                                            height: 1.45,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          '${_sourceLabel(entry.source)} · $ts',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: context.subtle,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '删除',
                                  onPressed: () => _deleteEntry(entry),
                                  icon: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 19,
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
      },
    );
  }
}
