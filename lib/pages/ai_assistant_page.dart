import 'dart:async';
import 'dart:io';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../reminders/assistant.dart';
import '../reminders/store.dart';
import '../services/app_state.dart';
import '../theme/app_theme.dart';

/// 独立「AI 助手」页面：手机底栏中间入口 / 桌面左栏独立入口。
///
/// 复用 [AiConfig] 与 [ReminderAssistant]，既能日常问答，也能直接通过自然语言
/// 创建待办；待办事项列表归属「待办」插件页。
class AiAssistantPage extends StatefulWidget {
  const AiAssistantPage({
    required this.appState,
    this.embedded = false,
    this.onBack,
    super.key,
  });

  final AppState appState;
  final bool embedded;
  final VoidCallback? onBack;

  @override
  State<AiAssistantPage> createState() => _AiAssistantPageState();
}

class _AiAssistantPageState extends State<AiAssistantPage> {
  static const _draftKey = 'any:assistant';
  final _input = TextEditingController();
  List<(bool, String)> get _messages => widget.appState.aiMessages;
  late ReminderAssistant _assistant;
  AiConfig? _config;
  bool _busy = true;
  String? _error;

  ReminderStore get _store => widget.appState.aiReminderStore ?? reminderStore;

  @override
  void initState() {
    super.initState();
    final draft = widget.appState.draftStore.read(_draftKey);
    _input.value = TextEditingValue(
      text: draft,
      selection: TextSelection.collapsed(offset: draft.length),
    );
    _load();
  }

  Future<void> _load() async {
    _assistant = ReminderAssistant(
      create: _store.create,
      completion: widget.appState.aiCompletion,
    );
    _config = null;
    _error = null;
    try {
      _config = await AiConfig.load();
    } catch (_) {
      _error = '无法读取安全存储，请检查 AI 设置。';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  void dispose() {
    unawaited(widget.appState.draftStore.flush());
    _input.dispose();
    super.dispose();
  }

  Future<void> _settings() async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _AiSettingsDialog(_config),
    );
    if (changed == true && mounted) {
      setState(() {
        _busy = true;
        _messages.clear();
      });
      await _load();
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (_busy || text.isEmpty) return;
    setState(() {
      _busy = true;
      _messages.insert(0, (true, text));
      _input.clear();
      widget.appState.draftStore.clear(_draftKey);
    });
    final result = await _assistant.reply(text, _config);
    if (mounted) {
      setState(() {
        _messages.insert(0, (false, result));
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = SafeArea(
      top: !widget.embedded,
      bottom: !widget.embedded,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            children: [
              if (widget.embedded)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
                  child: Row(
                    children: [
                      Text(
                        'AI 助手',
                        style: TextStyle(
                          fontFamily: context.titleFont,
                          fontSize: 24,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.3,
                          color: context.ink,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'AI 设置',
                        onPressed: _busy ? null : _settings,
                        icon: Icon(Icons.tune_rounded, color: context.ink),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: ListView(
                  reverse: true,
                  padding: const EdgeInsets.all(16),
                  children: [
                    for (final (mine, text) in _messages)
                      Align(
                        alignment: mine
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 5),
                          padding: const EdgeInsets.symmetric(
                            vertical: 11,
                            horizontal: 15,
                          ),
                          decoration: BoxDecoration(
                            color: mine ? context.ink : context.surface,
                            border: mine
                                ? null
                                : Border.all(color: context.line),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: SelectableText(
                            text,
                            style: TextStyle(
                              color: mine ? context.canvas : context.ink,
                            ),
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Column(
                        children: [
                          Icon(
                            Icons.auto_awesome_outlined,
                            size: 32,
                            color: context.ink,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'AI 助手',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: context.ink,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            Platform.isWindows
                                ? '直接提问或下达指令（例如“周五晚上 8 点提醒我交报告”）'
                                : '直接提问或下达指令，也可随时在右上角切换模型接口',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: context.subtle,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          if (!_busy && _config == null) ...[
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: _settings,
                              child: Text(_error ?? '尚未配置 AI，点此设置'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (_busy) const LinearProgressIndicator(minHeight: 2),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 12, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        maxLength: 1000,
                        onChanged: (value) =>
                            widget.appState.draftStore.write(_draftKey, value),
                        decoration: InputDecoration(
                          hintText: '向 AI 助手提问',
                          counterText: '',
                          filled: true,
                          fillColor: context.surface,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 11,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(color: context.line),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(color: context.line),
                          ),
                        ),
                        onSubmitted: (_) => _send(),
                        textInputAction: TextInputAction.send,
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: '发送',
                      onPressed: _busy ? null : _send,
                      icon: const Icon(Icons.arrow_upward_rounded),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (widget.embedded) return body;
    return Scaffold(
      backgroundColor: context.canvas,
      appBar: AppBar(
        leading: widget.onBack == null
            ? null
            : BackButton(onPressed: widget.onBack),
        title: const Text('AI 助手'),
        actions: [
          IconButton(
            tooltip: 'AI 设置',
            onPressed: _busy ? null : _settings,
            icon: const Icon(Icons.tune_rounded),
          ),
        ],
      ),
      body: body,
    );
  }
}

class _AiSettingsDialog extends StatefulWidget {
  const _AiSettingsDialog(this.config);
  final AiConfig? config;

  @override
  State<_AiSettingsDialog> createState() => _AiSettingsDialogState();
}

class _AiSettingsDialogState extends State<_AiSettingsDialog> {
  late final endpoint = TextEditingController(text: widget.config?.endpoint);
  late final model = TextEditingController(text: widget.config?.model);
  final key = TextEditingController();
  String? error;
  bool saving = false;

  @override
  void dispose() {
    endpoint.dispose();
    model.dispose();
    key.dispose();
    super.dispose();
  }

  Future<void> _save({bool clear = false}) async {
    final config =
        AiConfig(endpoint.text.trim(), model.text.trim(), key.text.trim());
    if (!clear && !config.valid) {
      setState(() => error = '请填写完整 HTTPS 地址、模型和密钥。地址不能含账号、查询参数或片段。');
      return;
    }
    setState(() => saving = true);
    try {
      if (clear) {
        await AiConfig.clear();
      } else {
        await config.save();
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          error = '无法更新安全存储';
          saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !saving,
        child: AlertDialog(
          title: const Text('AI 设置'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '请使用可信的 Chat Completions 兼容服务。对话内容会发送至该服务。密钥保存在本机安全存储，每次保存需重新输入。',
                ),
                TextField(
                  controller: endpoint,
                  decoration:
                      const InputDecoration(labelText: '完整 HTTPS 接口地址'),
                ),
                TextField(
                  controller: model,
                  decoration: const InputDecoration(labelText: '模型'),
                ),
                TextField(
                  controller: key,
                  obscureText: true,
                  enableSuggestions: false,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'API 密钥'),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(error!, style: const TextStyle(color: Colors.red)),
                ],
              ],
            ),
          ),
          actions: [
            if (widget.config != null)
              TextButton(
                onPressed: saving ? null : () => _save(clear: true),
                child: const Text('清除配置'),
              ),
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: saving ? null : () => _save(),
              child: const Text('保存'),
            ),
          ],
        ),
      );
}
