import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../services/any_config.dart';
import '../services/any_memory.dart';
import '../theme/app_theme.dart';
import 'any_memory_page.dart';

/// Any 设置页：自定义助手名、多供应商/拉取模型、快慢双模型槽位、可选搜索 API 与记忆库入口。
class AnySettingsPage extends StatefulWidget {
  const AnySettingsPage({
    required this.configStore,
    required this.memoryStore,
    super.key,
  });

  final AnyConfigStore configStore;
  final AnyMemoryStore memoryStore;

  @override
  State<AnySettingsPage> createState() => _AnySettingsPageState();
}

class _AnySettingsPageState extends State<AnySettingsPage> {
  late final TextEditingController _nameController;
  late final TextEditingController _searchEndpointController;
  late final TextEditingController _searchKeyController;
  late String _searchProvider;

  @override
  void initState() {
    super.initState();
    _nameController =
        TextEditingController(text: widget.configStore.assistantName);
    _searchProvider = widget.configStore.search.provider;
    _searchEndpointController =
        TextEditingController(text: widget.configStore.search.endpoint);
    _searchKeyController =
        TextEditingController(text: widget.configStore.search.apiKey);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _searchEndpointController.dispose();
    _searchKeyController.dispose();
    super.dispose();
  }

  Future<void> _saveName() async {
    await widget.configStore.setAssistantName(_nameController.text);
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已保存助手名称')));
    }
  }

  Future<void> _saveSearch() async {
    await widget.configStore.setSearchConfig(AnySearchConfig(
      provider: _searchProvider,
      endpoint: _searchEndpointController.text.trim(),
      apiKey: _searchKeyController.text.trim(),
    ));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已保存搜索设置')));
    }
  }

  Future<void> _addOrEditProvider({AnyProvider? existing}) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _ProviderEditorDialog(
        configStore: widget.configStore,
        existing: existing,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([widget.configStore, widget.memoryStore]),
      builder: (context, _) {
        final cfg = widget.configStore;
        final models = cfg.allModels;
        return Scaffold(
          backgroundColor: context.canvas,
          appBar: AppBar(title: Text('${cfg.assistantName} 设置')),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    _CardSection(
                      title: '助手名称',
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _nameController,
                              maxLength: 20,
                              decoration: const InputDecoration(
                                labelText: '显示名称（默认 Any）',
                                counterText: '',
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          FilledButton(
                            onPressed: _saveName,
                            child: const Text('保存'),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    _CardSection(
                      title: '模型槽位',
                      child: models.isEmpty
                          ? Text(
                              '先在下方添加供应商并收藏至少一个模型，即可分配快模型/思考模型。',
                              style: TextStyle(
                                fontSize: 13,
                                color: context.subtle,
                              ),
                            )
                          : Column(
                              children: [
                                _ModelSlotRow(
                                  label: '助理默认',
                                  value: cfg.assistantDefaultModel,
                                  options: models,
                                  config: cfg,
                                  onChanged: (ref) => unawaited(cfg.setModelSlots(
                                    assistantDefault: ref,
                                    updateAssistant: true,
                                  )),
                                ),
                                _ModelSlotRow(
                                  label: '工作默认',
                                  value: cfg.workDefaultModel,
                                  options: models,
                                  config: cfg,
                                  onChanged: (ref) => unawaited(cfg.setModelSlots(
                                    workDefault: ref,
                                    updateWork: true,
                                  )),
                                ),
                                _ModelSlotRow(
                                  label: '快模型',
                                  value: cfg.fastModel,
                                  options: models,
                                  config: cfg,
                                  onChanged: (ref) => unawaited(cfg.setModelSlots(
                                    fast: ref,
                                    updateFast: true,
                                  )),
                                ),
                                _ModelSlotRow(
                                  label: '思考模型',
                                  value: cfg.thinkingModel,
                                  options: models,
                                  config: cfg,
                                  onChanged: (ref) => unawaited(cfg.setModelSlots(
                                    thinking: ref,
                                    updateThinking: true,
                                  )),
                                ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 12),
                    _CardSection(
                      title: '思考强度',
                      child: DropdownButtonFormField<String>(
                        key: ValueKey('reasoning-${cfg.reasoningEffort}'),
                        initialValue: cfg.reasoningEffort,
                        decoration: const InputDecoration(
                          labelText: '推理强度（真实随请求发送 reasoning_effort）',
                        ),
                        items: [
                          for (final option in anyReasoningEffortOptions)
                            DropdownMenuItem(
                              value: option.$1,
                              child: Text(option.$2),
                            ),
                        ],
                        onChanged: (value) => unawaited(
                            cfg.setReasoningEffort(value ?? 'auto')),
                      ),
                    ),
                    const SizedBox(height: 12),
                    _CardSection(
                      title: '供应商（OpenAI 兼容）',
                      trailing: FilledButton.tonalIcon(
                        onPressed: () => _addOrEditProvider(),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('添加'),
                      ),
                      child: cfg.providers.isEmpty
                          ? Text(
                              '预置 OpenAI、DeepSeek、硅基流动、OpenRouter、Gemini、Kimi、智谱 GLM、通义千问、Ollama、LM Studio 等 11 种接口。',
                              style: TextStyle(
                                fontSize: 13,
                                color: context.subtle,
                              ),
                            )
                          : Column(
                              children: [
                                for (final p in cfg.providers)
                                  ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(
                                      displayProviderName(p),
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        color: context.ink,
                                      ),
                                    ),
                                    subtitle: Text(
                                      '${p.models.length} 个模型 · ${p.baseUrl}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: context.subtle,
                                      ),
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Switch(
                                          value: p.enabled,
                                          onChanged: (v) => unawaited(
                                            cfg.upsertProvider(
                                                p.copyWith(enabled: v)),
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: '编辑',
                                          icon: const Icon(Icons.edit_outlined,
                                              size: 19),
                                          onPressed: () =>
                                              _addOrEditProvider(existing: p),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 12),
                    _CardSection(
                      title: '联网搜索（可选）',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DropdownButtonFormField<String>(
                            initialValue: _searchProvider,
                            decoration: const InputDecoration(labelText: '搜索服务'),
                            items: const [
                              DropdownMenuItem(value: 'none', child: Text('不使用')),
                              DropdownMenuItem(
                                  value: 'builtin',
                                  child: Text('内置免费（必应 / DuckDuckGo）')),
                              DropdownMenuItem(
                                  value: 'tavily', child: Text('Tavily')),
                              DropdownMenuItem(value: 'exa', child: Text('Exa')),
                              DropdownMenuItem(
                                  value: 'bocha', child: Text('博查')),
                              DropdownMenuItem(
                                  value: 'searxng', child: Text('自建 SearXNG')),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => _searchProvider = v);
                            },
                          ),
                          if (_searchProvider == 'searxng') ...[
                            const SizedBox(height: 10),
                            TextField(
                              controller: _searchEndpointController,
                              decoration: const InputDecoration(
                                labelText: 'SearXNG 地址',
                                hintText: 'http://192.168.1.10:8080',
                              ),
                            ),
                          ],
                          if (_searchProvider != 'none' &&
                              _searchProvider != 'builtin' &&
                              _searchProvider != 'searxng') ...[
                            const SizedBox(height: 10),
                            TextField(
                              controller: _searchKeyController,
                              obscureText: true,
                              enableSuggestions: false,
                              autocorrect: false,
                              decoration:
                                  const InputDecoration(labelText: 'API Key'),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  _searchProvider == 'builtin'
                                      ? '免费，无需 API Key；先必应后 DuckDuckGo 自动回退。'
                                      : '未配置时，查外部资料会明确告知“未联网核验”。',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: context.subtle,
                                  ),
                                ),
                              ),
                              FilledButton(
                                onPressed: _saveSearch,
                                child: const Text('保存'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    _CardSection(
                      title: '长期记忆',
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.menu_book_outlined,
                            color: context.ink),
                        title: const Text('记忆库（CORE.md）'),
                        subtitle: Text(
                          '当前 ${widget.memoryStore.activeEntries.length} 条 · 可随时查看、编辑、删除与撤销',
                          style:
                              TextStyle(fontSize: 12, color: context.subtle),
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                AnyMemoryPage(memoryStore: widget.memoryStore),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CardSection extends StatelessWidget {
  const _CardSection({
    required this.title,
    required this.child,
    this.trailing,
  });

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: context.ink,
                ),
              ),
              const Spacer(),
              if (trailing != null) trailing!,
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _ModelSlotRow extends StatelessWidget {
  const _ModelSlotRow({
    required this.label,
    required this.value,
    required this.options,
    required this.config,
    required this.onChanged,
  });

  final String label;
  final AnyModelRef? value;
  final List<AnyModelRef> options;
  final AnyConfigStore config;
  final ValueChanged<AnyModelRef?> onChanged;

  @override
  Widget build(BuildContext context) {
    final selectedKey =
        value != null && options.contains(value) ? value!.key : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 78,
            child: Text(label, style: TextStyle(color: context.ink)),
          ),
          Expanded(
            child: DropdownButton<String>(
              isExpanded: true,
              value: selectedKey,
              underline: const SizedBox.shrink(),
              items: [
                const DropdownMenuItem(value: '', child: Text('自动')),
                for (final ref in options)
                  DropdownMenuItem(
                    value: ref.key,
                    child: Text(
                      config.labelForRef(ref),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (k) {
                if (k == null || k.isEmpty) {
                  onChanged(null);
                  return;
                }
                final hit = options.firstWhere((r) => r.key == k);
                onChanged(hit);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _ProviderEditorDialog extends StatefulWidget {
  const _ProviderEditorDialog({
    required this.configStore,
    this.existing,
  });

  final AnyConfigStore configStore;
  final AnyProvider? existing;

  @override
  State<_ProviderEditorDialog> createState() => _ProviderEditorDialogState();
}

class _ProviderEditorDialogState extends State<_ProviderEditorDialog> {
  late String _presetId;
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;
  late final TextEditingController _keyController;
  late final TextEditingController _manualModelController;
  final TextEditingController _filterController = TextEditingController();
  late final Set<String> _selectedModels;
  List<String> _fetchedModels = [];
  bool _fetching = false;
  bool _showAdvanced = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _presetId = e?.presetId ?? 'deepseek';
    final preset = presetById(_presetId);
    _nameController =
        TextEditingController(text: e == null ? preset.label : displayProviderName(e));
    _urlController = TextEditingController(text: e?.baseUrl ?? preset.baseUrl);
    _keyController = TextEditingController(text: e?.apiKey ?? '');
    _manualModelController = TextEditingController();
    _selectedModels = {...?e?.models};
    _showAdvanced = e != null || _presetId == 'custom';
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    _keyController.dispose();
    _manualModelController.dispose();
    _filterController.dispose();
    super.dispose();
  }

  void _selectPreset(String presetId) {
    final preset = presetById(presetId);
    setState(() {
      _presetId = presetId;
      _nameController.text = preset.label;
      _urlController.text = preset.baseUrl;
      _showAdvanced = presetId == 'custom' ||
          presetId == 'ollama' ||
          presetId == 'lmstudio';
      _error = null;
    });
  }

  Future<void> _fetchModels() async {
    setState(() {
      _fetching = true;
      _error = null;
    });
    try {
      final probe = AnyProvider(
        id: widget.existing?.id ?? 'probe',
        presetId: _presetId,
        name: _nameController.text.trim(),
        baseUrl: _urlController.text.trim(),
        apiKey: _keyController.text.trim(),
      );
      final list = await AnyConfigStore.fetchModels(probe);
      if (mounted) {
        setState(() {
          _fetchedModels = list;
          if (list.isEmpty) _error = '未返回可用模型，可手动填写模型 ID。';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  void _addManualModel() {
    final id = _manualModelController.text.trim();
    if (id.isEmpty) return;
    setState(() {
      _selectedModels.add(id);
      _manualModelController.clear();
    });
  }

  Future<void> _save() async {
    final base = normalizeAnyBaseUrl(_urlController.text);
    final preset = presetById(_presetId);
    final key = _keyController.text.trim();
    if (!isAllowedAiEndpoint(base)) {
      setState(() => _error = '地址必须为 HTTPS（本机或局域网私有 IP 允许 HTTP）。');
      return;
    }
    if (preset.requiresKey && (key.isEmpty || key.contains(RegExp(r'\s')))) {
      setState(() => _error = '请填写有效的 API Key。');
      return;
    }
    if (_manualModelController.text.trim().isNotEmpty) {
      _selectedModels.add(_manualModelController.text.trim());
    }
    final id = widget.existing?.id ??
        '${_presetId}_${DateTime.now().microsecondsSinceEpoch}';
    final provider = AnyProvider(
      id: id,
      presetId: _presetId,
      name: _nameController.text.trim().isEmpty
          ? friendlyProviderNameForUrl(base)
          : _nameController.text.trim(),
      baseUrl: base,
      apiKey: key,
      models: _selectedModels.toList()..sort(),
      enabled: widget.existing?.enabled ?? true,
    );
    await widget.configStore.upsertProvider(provider);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final filter = _filterController.text.trim().toLowerCase();
    final visibleFetched = _fetchedModels
        .where((m) => filter.isEmpty || m.toLowerCase().contains(filter))
        .take(60)
        .toList();
    return AlertDialog(
      title: Text(widget.existing == null ? '添加供应商' : '编辑供应商'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.existing == null)
                DropdownButtonFormField<String>(
                  initialValue: _presetId,
                  decoration: const InputDecoration(labelText: '预设供应商'),
                  items: [
                    for (final p in anyProviderPresets)
                      DropdownMenuItem(value: p.id, child: Text(p.label)),
                  ],
                  onChanged: (v) {
                    if (v != null) _selectPreset(v);
                  },
                ),
              const SizedBox(height: 8),
              TextField(
                controller: _nameController,
                decoration: const InputDecoration(labelText: '显示名称'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _keyController,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: presetById(_presetId).requiresKey
                      ? 'API Key'
                      : 'API Key（本地可留空）',
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () =>
                      setState(() => _showAdvanced = !_showAdvanced),
                  child: Text(_showAdvanced ? '隐藏高级地址' : '展开高级地址'),
                ),
              ),
              if (_showAdvanced)
                TextField(
                  controller: _urlController,
                  decoration: const InputDecoration(
                    labelText: 'Base URL（OpenAI 兼容）',
                    hintText: 'https://api.openai.com/v1',
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _manualModelController,
                      decoration: const InputDecoration(
                        labelText: '手动添加模型 ID',
                      ),
                      onSubmitted: (_) => _addManualModel(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: '添加模型',
                    onPressed: _addManualModel,
                    icon: const Icon(Icons.add_rounded),
                  ),
                  FilledButton.tonal(
                    onPressed: _fetching ? null : _fetchModels,
                    child: Text(_fetching ? '拉取中…' : '拉取模型'),
                  ),
                ],
              ),
              if (_selectedModels.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final m in _selectedModels)
                      InputChip(
                        label: Text(m, style: const TextStyle(fontSize: 12)),
                        onDeleted: () =>
                            setState(() => _selectedModels.remove(m)),
                      ),
                  ],
                ),
              ],
              if (_fetchedModels.isNotEmpty) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _filterController,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded, size: 18),
                    hintText: '筛选拉取到的模型',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 160),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final m in visibleFetched)
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: _selectedModels.contains(m),
                          title: Text(m, style: const TextStyle(fontSize: 12.5)),
                          onChanged: (checked) {
                            setState(() {
                              if (checked == true) {
                                _selectedModels.add(m);
                              } else {
                                _selectedModels.remove(m);
                              }
                            });
                          },
                        ),
                    ],
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: const TextStyle(color: Colors.red)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (widget.existing != null)
          TextButton(
            onPressed: () async {
              await widget.configStore.removeProvider(widget.existing!.id);
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('删除'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
