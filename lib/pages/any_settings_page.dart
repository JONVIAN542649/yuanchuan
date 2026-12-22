import 'package:file_picker/file_picker.dart';
import '../services/work_tools.dart';
import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../services/any_config.dart';
import '../services/any_mcp.dart';
import '../services/any_memory.dart';
import '../theme/app_theme.dart';
import '../theme/smooth_scroll.dart';
import 'any_memory_page.dart';
import 'dart:io';

/// Any 设置页：自定义助手名、多供应商/拉取模型、快慢双模型槽位、可选搜索 API 与记忆库入口。
class AnySettingsPage extends StatefulWidget {
  const AnySettingsPage({
    required this.configStore,
    required this.memoryStore,
    this.mcpManager,
    super.key,
  });

  final AnyConfigStore configStore;
  final AnyMemoryStore memoryStore;
  final McpClientManager? mcpManager;

  @override
  State<AnySettingsPage> createState() => _AnySettingsPageState();
}

class _AnySettingsPageState extends State<AnySettingsPage> {
  late final TextEditingController _nameController;
  late final TextEditingController _searchEndpointController;
  late final TextEditingController _searchKeyController;
  // T51 修复："设置内部的设置"（Any 这个二级设置页）之前没用 SmoothScrollController。
  final _scroll = SmoothScrollController();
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
    _scroll.dispose();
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
    if (existing == null) {
      final preset = await _pickPreset();
      if (preset == null) return;
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) => _ProviderEditorDialog(
          configStore: widget.configStore,
          preset: preset,
        ),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => _ProviderEditorDialog(
        configStore: widget.configStore,
        existing: existing,
      ),
    );
  }

  /// 供应商选择页：搜索 + 按热度排序的完整清单，点一个直接进编辑。
  Future<AnyProviderPreset?> _pickPreset() {
    return showModalBottomSheet<AnyProviderPreset>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _PresetPickerSheet(presets: anyProviderPresets),
    );
  }

  Future<void> _renameProvider(AnyProvider provider) async {
    final controller =
        TextEditingController(text: displayProviderName(provider));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('供应商昵称'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 16,
          decoration: const InputDecoration(
            hintText: '例如：公司代理、我的 DeepSeek',
            counterText: '',
          ),
        ),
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
    if (ok == true) {
      await widget.configStore.renameProvider(provider.id, value);
    }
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
                  controller: _scroll,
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
                    _WorkSettings(cfg),
                    if (widget.mcpManager != null) ...[
                      const SizedBox(height: 12),
                      _McpSettingsCard(manager: widget.mcpManager!),
                    ],
                    if (!Platform.isWindows)
                      _CardSection(
                        title: '模型槽位',
                        // T15 修复：快模型/思考模型这两个槽位已经删掉了，说明文字也要跟着改，
                        // 不能继续说一个界面上根本不存在的东西。
                        help: '助理默认 / 工作默认分别决定进入这两种模式时起步用哪个模型，可以随时改。',
                        child: models.isEmpty
                            ? Text(
                                '先在下方添加供应商并拉取至少一个模型，即可分配槽位。',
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
                                    onChanged: (ref) =>
                                        unawaited(cfg.setModelSlots(
                                      assistantDefault: ref,
                                      updateAssistant: true,
                                    )),
                                  ),
                                  _ModelSlotRow(
                                    label: '工作默认',
                                    value: cfg.workDefaultModel,
                                    options: models,
                                    config: cfg,
                                    onChanged: (ref) =>
                                        unawaited(cfg.setModelSlots(
                                      workDefault: ref,
                                      updateWork: true,
                                    )),
                                  ),
                                ],
                              ),
                      ),
                    const SizedBox(height: 12),
                    _CardSection(
                      title: '供应商',
                      help: '支持任意 OpenAI 兼容接口；地址只在编辑页出现，列表只显示昵称。',
                      trailing: FilledButton.tonalIcon(
                        onPressed: () => _addOrEditProvider(),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('添加'),
                      ),
                      child: cfg.providers.isEmpty
                          ? Text(
                              '点右上角「添加」选择供应商，填入 API Key 即可。',
                              style: TextStyle(
                                fontSize: 13,
                                color: context.subtle,
                              ),
                            )
                          : Column(
                              children: [
                                for (final p in cfg.providers)
                                  _ProviderTile(
                                    provider: p,
                                    config: cfg,
                                    onEdit: () =>
                                        _addOrEditProvider(existing: p),
                                    onRename: () => _renameProvider(p),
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
                            decoration:
                                const InputDecoration(labelText: '搜索服务'),
                            items: const [
                              DropdownMenuItem(
                                  value: 'none', child: Text('不使用')),
                              DropdownMenuItem(
                                  value: 'builtin',
                                  child: Text('内置免费（必应 / DuckDuckGo）')),
                              DropdownMenuItem(
                                  value: 'tavily', child: Text('Tavily')),
                              DropdownMenuItem(
                                  value: 'exa', child: Text('Exa')),
                              DropdownMenuItem(
                                  value: 'bocha', child: Text('博查')),
                              DropdownMenuItem(
                                  value: 'searxng', child: Text('自建 SearXNG')),
                            ],
                            onChanged: (v) {
                              if (v != null) {
                                setState(() => _searchProvider = v);
                              }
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
                        leading:
                            Icon(Icons.menu_book_outlined, color: context.ink),
                        title: const Text('记忆库（CORE.md）'),
                        subtitle: Text(
                          '当前 ${widget.memoryStore.activeEntries.length} 条 · 可随时查看、编辑、删除与撤销',
                          style: TextStyle(fontSize: 12, color: context.subtle),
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
    this.help,
  });

  final String title;
  final Widget child;
  final Widget? trailing;

  /// 说明收进圆圈问号里，不再摊在卡片上。
  final String? help;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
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
              Expanded(
                  child: Row(children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: context.ink,
                    ),
                  ),
                ),
              ])),
              if (trailing != null) trailing!,
            ],
          ),
          if (help != null)
            Text(help!, style: TextStyle(color: context.subtle, fontSize: 12)),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

/// 供应商圆形字标：只用昵称首字，不出现网址。
class _ProviderAvatar extends StatelessWidget {
  const _ProviderAvatar({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final initial = label.trim().isEmpty ? '?' : label.trim().characters.first;
    return Container(
      width: 34,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: context.chip,
        shape: BoxShape.circle,
        border: Border.all(color: context.line),
      ),
      child: Text(initial,
          style: TextStyle(
              fontSize: 14, fontWeight: FontWeight.w600, color: context.ink)),
    );
  }
}

/// 供应商一行：昵称 + 模型数；地址只在编辑页出现。
class _ProviderTile extends StatelessWidget {
  const _ProviderTile({
    required this.provider,
    required this.config,
    required this.onEdit,
    required this.onRename,
  });

  final AnyProvider provider;
  final AnyConfigStore config;
  final VoidCallback onEdit;
  final VoidCallback onRename;

  @override
  Widget build(BuildContext context) {
    final name = displayProviderName(provider);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          _ProviderAvatar(label: name),
          const SizedBox(width: 12),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: onEdit,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: context.ink)),
                    const SizedBox(height: 2),
                    Text('${provider.models.length} 个模型',
                        style: TextStyle(fontSize: 12, color: context.subtle)),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '改昵称',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.drive_file_rename_outline,
                size: 18, color: context.subtle),
            onPressed: onRename,
          ),
          Switch(
            value: provider.enabled,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: (v) =>
                unawaited(config.upsertProvider(provider.copyWith(enabled: v))),
          ),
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
            width: 72,
            child: Text(label,
                style: TextStyle(fontSize: 13.5, color: context.subtle)),
          ),
          Expanded(
            child: DropdownButton<String>(
              isExpanded: true,
              isDense: true,
              value: selectedKey,
              underline: const SizedBox.shrink(),
              alignment: AlignmentDirectional.centerEnd,
              items: [
                const DropdownMenuItem(value: '', child: Text('自动')),
                for (final ref in options)
                  DropdownMenuItem(
                    value: ref.key,
                    child: Text(
                      config.labelForRef(ref),
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13.5, color: context.ink),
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
    this.preset,
  });

  final AnyConfigStore configStore;
  final AnyProvider? existing;
  final AnyProviderPreset? preset;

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
  final Map<String, String> _modelLabels = {};

  /// 给单个模型起别名：聊天界面显示别名，地址与模型 ID 不变。
  Future<void> _renameModel(String modelId) async {
    final controller = TextEditingController(
        text: _modelLabels[modelId] ??
            widget.configStore.modelDisplayName(modelId));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('模型别名'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 16,
          decoration: InputDecoration(
            hintText: modelId,
            counterText: '',
          ),
        ),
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
    if (ok != true) return;
    await widget.configStore.setModelAlias(modelId, value);
    if (!mounted) return;
    setState(() {
      if (value.isEmpty) {
        _modelLabels.remove(modelId);
      } else {
        _modelLabels[modelId] = value;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _presetId = e?.presetId ?? widget.preset?.id ?? 'custom';
    // 新建时默认名留空（用户自己填），地址默认也留空，方便直接粘贴。
    _nameController =
        TextEditingController(text: e == null ? '' : displayProviderName(e));
    // 新建时地址留空（提示里给出官方地址），方便直接粘贴自己复制的地址。
    _urlController = TextEditingController(text: e?.baseUrl ?? '');
    _keyController = TextEditingController(text: e?.apiKey ?? '');
    _manualModelController = TextEditingController();
    _selectedModels = {...?e?.models};
    for (final m in _selectedModels) {
      final alias = widget.configStore.aliasOfModel(m);
      if (alias != null && alias.isNotEmpty) _modelLabels[m] = alias;
    }
    _showAdvanced = true;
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
    setState(() {
      _presetId = presetId;
      _nameController.text = '';
      _urlController.text = '';
      _showAdvanced = true;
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
      // P2-2 修复：custom 预设默认就是裸的 "https://"，host 为空时报「必须为 HTTPS」
      // 会让用户误以为是协议不被允许——其实协议本来就对，只是地址没填完整，提示要分清楚。
      final host = Uri.tryParse(base)?.host ?? '';
      setState(() => _error = host.isEmpty
          ? '请填写完整的接口地址（例如 https://api.example.com/v1），现在地址是空的。'
          : '地址必须为 HTTPS（本机或局域网私有 IP 允许 HTTP）。');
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
                  decoration: InputDecoration(
                    labelText: 'Base URL（OpenAI 兼容）',
                    hintText: presetById(_presetId).baseUrl,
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
                        label: Text(
                          _modelLabels[m] ?? m,
                          style: const TextStyle(fontSize: 12),
                        ),
                        onPressed: () => _renameModel(m),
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
                          title:
                              Text(m, style: const TextStyle(fontSize: 12.5)),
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

/// 供应商选择页：顶部搜索框，下面按热度排列的完整清单。
class _PresetPickerSheet extends StatefulWidget {
  const _PresetPickerSheet({required this.presets});

  final List<AnyProviderPreset> presets;

  @override
  State<_PresetPickerSheet> createState() => _PresetPickerSheetState();
}

class _PresetPickerSheetState extends State<_PresetPickerSheet> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.text.trim().toLowerCase();
    final list = widget.presets.where((p) {
      if (q.isEmpty) return true;
      return p.label.toLowerCase().contains(q) ||
          p.id.toLowerCase().contains(q) ||
          p.baseUrl.toLowerCase().contains(q);
    }).toList();
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      maxChildSize: 0.95,
      builder: (ctx, controller) => Column(
        children: [
          // T17 修复：用户原话要求「内置搜索额外放到最上面」。内置免费联网搜索其实不是一个
          // AI 对话供应商，是单独的「联网搜索」区（在这个页面供应商卡片的下面），硬塞一条假
          // 供应商进这个选择器只会误导。改成在最上面提示清楚去哪里开，关掉就能直接看到。
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: context.surface,
                border: Border.all(color: context.line),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(Icons.travel_explore_rounded,
                      size: 16, color: context.subtle),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '找免费联网搜索？不在这里——关掉此页，往下滑到「联网搜索」区即可免费开启。',
                      style: TextStyle(fontSize: 11.5, color: context.subtle),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              controller: _query,
              autofocus: false,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: '搜索供应商（名字或地址）',
                prefixIcon: const Icon(Icons.search_rounded, size: 18),
                isDense: true,
                suffixIcon: q.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () {
                          _query.clear();
                          setState(() {});
                        },
                      ),
              ),
            ),
          ),
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Text('没有匹配的供应商',
                        style: TextStyle(color: context.subtle)))
                : ListView.builder(
                    controller: controller,
                    itemCount: list.length,
                    itemBuilder: (_, i) {
                      final p = list[i];
                      return ListTile(
                        dense: true,
                        leading: _ProviderAvatar(label: p.label),
                        title: Text(p.label,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing:
                            const Icon(Icons.chevron_right_rounded, size: 20),
                        onTap: () => Navigator.pop(ctx, p),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _WorkSettings extends StatelessWidget {
  const _WorkSettings(this.cfg);
  final AnyConfigStore cfg;
  Future<void> _import(BuildContext context, bool remote) async {
    try {
      String name;
      List<int> bytes;
      if (remote) {
        var url = '';
        final ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
                    title: const Text('下载技能'),
                    content: TextField(
                        onChanged: (v) => url = v,
                        decoration: const InputDecoration(
                            hintText: 'HTTPS · SKILL.md 或 ZIP 直链')),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('读取'))
                    ]));
        if (ok != true) return;
        final uri = Uri.parse(url.trim());
        name = uri.pathSegments.last;
        bytes = await downloadPublic(uri);
      } else {
        final picked = await FilePicker.platform
            .pickFiles(type: FileType.custom, allowedExtensions: ['md', 'zip']);
        if (picked == null) return;
        final file = picked.files.single;
        if (file.size > 8 * 1024 * 1024) {
          throw const FormatException('文件超过 8MB');
        }
        name = file.name;
        bytes = await File(file.path!).readAsBytes();
      }
      final (id, body) = parseSkill(name, bytes);
      if (!context.mounted) return;
      final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                  title: Text('安装 /$id？'),
                  content: SingleChildScrollView(child: Text(body)),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('取消')),
                    FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(
                            cfg.customSkills.containsKey(id) ? '覆盖' : '安装'))
                  ]));
      if (ok == true) {
        cfg.customSkills[id] = body;
        cfg.disabledSkills.remove(id);
        await cfg.updateWorkSettings();
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('导入失败 $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => _CardSection(
      title: '访问权限与技能',
      child: Column(children: [
        if (Platform.isWindows) ...[
          ListTile(
              title: const Text('访问权限'),
              trailing: DropdownButton(
                  value: cfg.access,
                  items: [
                    for (final mode in ['完全访问', '部分访问', '始终询问'])
                      DropdownMenuItem(value: mode, child: Text(mode))
                  ],
                  onChanged: (v) {
                    cfg.access = v!;
                    cfg.updateWorkSettings();
                  })),
          if (cfg.access == '部分访问')
            ExpansionTile(
                title: const Text('部分访问 · 自动放行'),
                subtitle: const Text('复杂命令、脚本和无法识别的指令仍需确认'),
                children: [
                  for (final k in cfg.rules.keys)
                    SwitchListTile(
                        title: Text(k),
                        value: cfg.rules[k]!,
                        onChanged: (v) {
                          cfg.rules[k] = v;
                          cfg.updateWorkSettings();
                        })
                ]),
          ExpansionTile(
              title: const Text('信任目录'),
              subtitle: const Text('将所选目录加入工作区，可使用绝对路径读写'),
              children: [
                for (final dir in cfg.trustedDirs)
                  ListTile(
                      title: Text(dir),
                      trailing: IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            cfg.trustedDirs.remove(dir);
                            cfg.updateWorkSettings();
                          })),
                TextButton(
                    onPressed: () async {
                      final path = await FilePicker.platform.getDirectoryPath();
                      if (path != null && !cfg.trustedDirs.contains(path)) {
                        cfg.trustedDirs.add(path);
                        await cfg.updateWorkSettings();
                      }
                    },
                    child: const Text('添加目录'))
              ])
        ] else
          const ListTile(
              title: Text('完全访问（安全受限）'), subtitle: Text('无法执行本机终端命令或删除本机文件')),
        ListTile(
            title: const Text('上下文上限'),
            trailing: DropdownButton(
                value: cfg.contextLimit,
                items: [
                  for (final n in [
                    8192,
                    16384,
                    32768,
                    65536,
                    128000,
                    200000,
                    256000,
                    1000000
                  ])
                    DropdownMenuItem(value: n, child: Text('$n'))
                ],
                onChanged: (v) {
                  cfg.contextLimit = v!;
                  cfg.updateWorkSettings();
                })),
        ExpansionTile(
            title: Text('Skills · 已启用 ${cfg.skills.length}'),
            children: [
              Wrap(children: [
                TextButton(
                    onPressed: () => _import(context, false),
                    child: const Text('本地导入')),
                TextButton(
                    onPressed: () => _import(context, true),
                    child: const Text('URL 下载'))
              ]),
              for (final k in {...bundledSkills, ...cfg.customSkills}.keys)
                SwitchListTile(
                    title: Text(k),
                    value: !cfg.disabledSkills.contains(k),
                    onChanged: (v) {
                      if (v) {
                        cfg.disabledSkills.remove(k);
                      } else {
                        cfg.disabledSkills.add(k);
                      }
                      cfg.updateWorkSettings();
                    })
            ])
      ]));
}

/// Bug 3 [3] MCP 扩展服务配置与开关面板（stdio + Streamable HTTP / SSE）。
class _McpSettingsCard extends StatelessWidget {
  const _McpSettingsCard({required this.manager});
  final McpClientManager manager;

  Future<void> _addDialog(BuildContext context) async {
    final idCtrl = TextEditingController();
    final targetCtrl = TextEditingController();
    final argsCtrl = TextEditingController();
    var transport = 'http';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('添加 MCP 服务'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: idCtrl,
                decoration: const InputDecoration(labelText: '服务标识（英文/数字）'),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: transport,
                decoration: const InputDecoration(labelText: '传输协议'),
                items: const [
                  DropdownMenuItem(
                      value: 'http', child: Text('Streamable HTTP / SSE')),
                  DropdownMenuItem(value: 'stdio', child: Text('本地 stdio')),
                ],
                onChanged: (v) => setState(() => transport = v ?? 'http'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: targetCtrl,
                decoration: InputDecoration(
                  labelText: transport == 'http' ? '服务 URL' : '可执行命令',
                  hintText: transport == 'http'
                      ? 'http://127.0.0.1:8000/mcp'
                      : 'npx',
                ),
              ),
              if (transport == 'stdio') ...[
                const SizedBox(height: 8),
                TextField(
                  controller: argsCtrl,
                  decoration: const InputDecoration(
                    labelText: '参数（空格分隔）',
                    hintText: '-y @modelcontextprotocol/server-filesystem',
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存并连接'),
            ),
          ],
        ),
      ),
    );
    final id = idCtrl.text.trim();
    final target = targetCtrl.text.trim();
    final args = argsCtrl.text
        .trim()
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .toList();
    idCtrl.dispose();
    targetCtrl.dispose();
    argsCtrl.dispose();
    if (ok == true && id.isNotEmpty && target.isNotEmpty) {
      await manager.upsertServer(McpServerConfig(
        id: id,
        transport: transport,
        enabled: true,
        url: transport == 'http' ? target : '',
        command: transport == 'stdio' ? target : '',
        args: transport == 'stdio' ? args : const [],
      ));
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: manager,
        builder: (context, _) {
          final servers = manager.servers;
          return _CardSection(
            title: 'MCP 扩展服务',
            help: '支持标准 stdio 与 Streamable HTTP / SSE；启用后自动注入工具列表。',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '刷新全部连接',
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  onPressed: () => unawaited(manager.refreshAll()),
                ),
                FilledButton.tonalIcon(
                  onPressed: () => _addDialog(context),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('添加'),
                ),
              ],
            ),
            child: servers.isEmpty
                ? Text(
                    '尚未添加 MCP 服务，配置文件：mcp_servers.json',
                    style: TextStyle(fontSize: 13, color: context.subtle),
                  )
                : Column(
                    children: [
                      for (final srv in servers)
                        Builder(builder: (context) {
                          final st = manager.stateOf(srv.id);
                          final desc = st.connected
                              ? '已连接 · ${st.tools.length} 个工具'
                              : (st.error != null
                                  ? '未连接 · ${st.error}'
                                  : '已停用');
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(srv.id),
                            subtitle: Text(
                              '${srv.transport.toUpperCase()} · $desc',
                              maxLines: 2,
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
                                  value: srv.enabled,
                                  onChanged: (v) => unawaited(
                                      manager.toggleServer(srv.id, v)),
                                ),
                                IconButton(
                                  tooltip: '删除',
                                  icon: const Icon(Icons.delete_outline,
                                      size: 18),
                                  onPressed: () =>
                                      unawaited(manager.removeServer(srv.id)),
                                ),
                              ],
                            ),
                          );
                        }),
                    ],
                  ),
          );
        },
      );
}
