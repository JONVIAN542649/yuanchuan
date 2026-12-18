import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'assistant.dart';
import 'store.dart';

class ReminderPage extends StatefulWidget {
  const ReminderPage({
    super.key,
    this.onBack,
    required this.completion,
    this.store,
  });
  final VoidCallback? onBack;
  final Completion completion;
  final ReminderStore? store;
  @override
  State<ReminderPage> createState() => _ReminderPageState();
}

class _ReminderPageState extends State<ReminderPage> {
  final _input = TextEditingController();
  final _messages = <(bool, String)>[];
  late ReminderAssistant _assistant;
  AiConfig? _config;
  bool _busy = true;
  String? _error;
  ReminderStore get _store => widget.store ?? reminderStore;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _assistant = ReminderAssistant(
        create: _store.create, completion: widget.completion);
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
    _input.dispose();
    super.dispose();
  }

  Future<void> _settings() async {
    final changed = await showDialog<bool>(
        context: context, builder: (_) => _Settings(_config));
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
    });
    final result = await _assistant.reply(text, _config);
    if (mounted) {
      setState(() {
        _messages.insert(0, (false, result));
        _busy = false;
      });
    }
  }

  Future<void> _list() async {
    List<Reminder>? items;
    try {
      items = await _store.pending();
      items.sort((a, b) => a.at.compareTo(b.at));
    } catch (_) {
      items = null;
    }
    if (!mounted) return;
    final pending = items;
    await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('待提醒'),
              content: SizedBox(
                  width: 380,
                  child: pending == null
                      ? const Text('无法读取待办')
                      : pending.isEmpty
                          ? const Text('暂无待提醒事项')
                          : ListView.builder(
                              shrinkWrap: true,
                              itemCount: pending.length,
                              itemBuilder: (_, i) => ListTile(
                                  title: Text(pending[i].title),
                                  subtitle: Text(pending[i].time)))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭'))
              ],
            ));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading:
            widget.onBack == null ? null : BackButton(onPressed: widget.onBack),
        title: const Text('AI 提醒'),
        actions: [
          IconButton(
              tooltip: '待提醒',
              onPressed: _list,
              icon: const Icon(Icons.checklist_rounded)),
          IconButton(
              tooltip: 'AI 设置',
              onPressed: _busy ? null : _settings,
              icon: const Icon(Icons.tune_rounded)),
        ],
      ),
      body: SafeArea(
          child: Center(
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(children: [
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
                                  margin:
                                      const EdgeInsets.symmetric(vertical: 5),
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 12, horizontal: 16),
                                  decoration: BoxDecoration(
                                      color: mine
                                          ? colors.primaryContainer
                                          : colors.surfaceContainerHigh,
                                      borderRadius: BorderRadius.circular(18)),
                                  child: SelectableText(text,
                                      style: TextStyle(
                                          color: mine
                                              ? colors.onPrimaryContainer
                                              : colors.onSurface)))),
                        Padding(
                            padding: const EdgeInsets.symmetric(vertical: 20),
                            child: Column(children: [
                              Icon(Icons.notifications_active_outlined,
                                  size: 36, color: colors.primary),
                              const SizedBox(height: 12),
                              Text('周五晚上 8 点提醒我交实验报告',
                                  style:
                                      Theme.of(context).textTheme.titleMedium,
                                  textAlign: TextAlign.center),
                              const SizedBox(height: 8),
                              Text(
                                  Platform.isWindows
                                      ? '按本机时间提醒。请保持原传运行，退出后将在下次启动时补提醒。'
                                      : '按本机时间提醒。请允许系统通知，省电策略可能延迟送达。',
                                  style: Theme.of(context).textTheme.bodySmall,
                                  textAlign: TextAlign.center),
                              if (!_busy && _config == null)
                                TextButton(
                                    onPressed: _settings,
                                    child: Text(_error ?? '尚未配置 AI，点此设置')),
                            ])),
                      ],
                    )),
                    if (_busy) const LinearProgressIndicator(),
                    Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 12, 12),
                        child: Row(children: [
                          Expanded(
                              child: TextField(
                                  controller: _input,
                                  maxLength: 1000,
                                  decoration: const InputDecoration(
                                      hintText: '对话或创建一次性提醒',
                                      counterText: '',
                                      border: OutlineInputBorder()),
                                  onSubmitted: (_) => _send(),
                                  textInputAction: TextInputAction.send)),
                          const SizedBox(width: 8),
                          IconButton.filled(
                              tooltip: '发送',
                              onPressed: _busy ? null : _send,
                              icon: const Icon(Icons.arrow_upward_rounded)),
                        ])),
                  ])))),
    );
  }
}

class _Settings extends StatefulWidget {
  const _Settings(this.config);
  final AiConfig? config;
  @override
  State<_Settings> createState() => _SettingsState();
}

class _SettingsState extends State<_Settings> {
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
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
              '请使用可信的 Chat Completions 兼容服务，模型需支持工具调用。对话内容会发送至该服务。密钥保存在本机安全存储，每次保存需重新输入。'),
          TextField(
              controller: endpoint,
              decoration: const InputDecoration(labelText: '完整 HTTPS 接口地址')),
          TextField(
              controller: model,
              decoration: const InputDecoration(labelText: '模型')),
          TextField(
              controller: key,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'API 密钥')),
          if (error != null) Text(error!),
        ])),
        actions: [
          if (widget.config != null)
            TextButton(
                onPressed: saving ? null : () => _save(clear: true),
                child: const Text('清除配置')),
          TextButton(
              onPressed: saving ? null : () => Navigator.pop(context),
              child: const Text('取消')),
          FilledButton(
              onPressed: saving ? null : () => _save(),
              child: const Text('保存')),
        ],
      ));
}
