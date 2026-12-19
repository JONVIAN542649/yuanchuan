import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 预置 OpenAI Chat Completions 兼容供应商。
class AnyProviderPreset {
  const AnyProviderPreset({
    required this.id,
    required this.label,
    required this.baseUrl,
    this.requiresKey = true,
    this.allowLocalHttp = false,
  });

  final String id;
  final String label;
  final String baseUrl;
  final bool requiresKey;
  final bool allowLocalHttp;
}

const List<AnyProviderPreset> anyProviderPresets = [
  AnyProviderPreset(id: 'openai', label: 'OpenAI', baseUrl: 'https://api.openai.com/v1'),
  AnyProviderPreset(id: 'deepseek', label: 'DeepSeek', baseUrl: 'https://api.deepseek.com/v1'),
  AnyProviderPreset(id: 'siliconflow', label: '硅基流动', baseUrl: 'https://api.siliconflow.cn/v1'),
  AnyProviderPreset(id: 'openrouter', label: 'OpenRouter', baseUrl: 'https://openrouter.ai/api/v1'),
  AnyProviderPreset(id: 'gemini', label: 'Gemini', baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai'),
  AnyProviderPreset(id: 'moonshot', label: 'Kimi 月之暗面', baseUrl: 'https://api.moonshot.cn/v1'),
  AnyProviderPreset(id: 'zhipu', label: '智谱 GLM', baseUrl: 'https://open.bigmodel.cn/api/paas/v4'),
  AnyProviderPreset(id: 'dashscope', label: '通义千问', baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1'),
  AnyProviderPreset(id: 'volcengine', label: '火山方舟 豆包', baseUrl: 'https://ark.cn-beijing.volces.com/api/v3'),
  AnyProviderPreset(id: 'hunyuan', label: '腾讯混元', baseUrl: 'https://api.hunyuan.cloud.tencent.com/v1'),
  AnyProviderPreset(id: 'baichuan', label: '百川智能', baseUrl: 'https://api.baichuan-ai.com/v1'),
  AnyProviderPreset(id: 'minimax', label: 'MiniMax', baseUrl: 'https://api.minimax.chat/v1'),
  AnyProviderPreset(id: 'stepfun', label: '阶跃星辰', baseUrl: 'https://api.stepfun.com/v1'),
  AnyProviderPreset(id: 'xinghuo', label: '讯飞星火', baseUrl: 'https://spark-api-open.xf-yun.com/v1'),
  AnyProviderPreset(id: 'groq', label: 'Groq', baseUrl: 'https://api.groq.com/openai/v1'),
  AnyProviderPreset(id: 'mistral', label: 'Mistral', baseUrl: 'https://api.mistral.ai/v1'),
  AnyProviderPreset(id: 'xai', label: 'xAI Grok', baseUrl: 'https://api.x.ai/v1'),
  AnyProviderPreset(id: 'together', label: 'Together AI', baseUrl: 'https://api.together.xyz/v1'),
  AnyProviderPreset(id: 'ollama', label: 'Ollama（本机）', baseUrl: 'http://localhost:11434/v1', requiresKey: false, allowLocalHttp: true),
  AnyProviderPreset(id: 'lmstudio', label: 'LM Studio（本机）', baseUrl: 'http://localhost:1234/v1', requiresKey: false, allowLocalHttp: true),
  AnyProviderPreset(id: 'custom', label: '自定义接口', baseUrl: 'https://', allowLocalHttp: true),
];

AnyProviderPreset presetById(String id) {
  for (final p in anyProviderPresets) {
    if (p.id == id) return p;
  }
  return anyProviderPresets.last;
}

/// 按接口地址给出人类看得懂的供应商名：已知预设用其名称，未知地址取域名。
String friendlyProviderNameForUrl(String baseUrl) {
  final uri = Uri.tryParse(normalizeAnyBaseUrl(baseUrl));
  final host = (uri?.host ?? '').toLowerCase();
  if (host.isEmpty) return '自定义接口';
  for (final preset in anyProviderPresets) {
    final pu = Uri.tryParse(preset.baseUrl);
    if (pu != null && pu.host.toLowerCase() == host) return preset.label;
  }
  return host.replaceFirst(RegExp(r'^www\.'), '');
}

/// 展示名：历史遗留的占位名「已迁移接口」不再展示，按实际地址推导。
String displayProviderName(AnyProvider provider) {
  final name = provider.name.trim();
  if (name.isEmpty || name == '已迁移接口') {
    return friendlyProviderNameForUrl(provider.baseUrl);
  }
  return name;
}

/// 模型短名：去掉供应商前缀与路径噪声，只留模型本身（如 spark-x2.6）。
String shortModelName(String modelId) {
  var value = modelId.trim();
  final slash = value.lastIndexOf('/');
  if (slash >= 0 && slash < value.length - 1) value = value.substring(slash + 1);
  return value;
}

/// 思考强度档位（真实随请求发送 reasoning_effort 参数；auto 表示不传、由模型决定）。
const List<(String, String)> anyReasoningEffortOptions = [
  ('auto', '跟随模型（不传参数）'),
  ('low', '低'),
  ('medium', '中'),
  ('high', '高'),
];

/// 标准化 Base URL：允许用户粘贴完整 `/chat/completions`，统一归一为无尾斜杠的 API 前缀。
String normalizeAnyBaseUrl(String raw) {
  var value = raw.trim();
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  for (final suffix in ['/chat/completions', '/completions', '/models']) {
    if (value.toLowerCase().endsWith(suffix)) {
      value = value.substring(0, value.length - suffix.length);
      while (value.endsWith('/')) {
        value = value.substring(0, value.length - 1);
      }
    }
  }
  return value;
}

/// 校验 AI / 搜索端点：远程强制 HTTPS；仅 localhost / 127.0.0.1 / ::1 / 局域网私有 IP 允许 HTTP。
bool isAllowedAiEndpoint(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.hasQuery) {
    return false;
  }
  if (uri.scheme == 'https') return true;
  if (uri.scheme != 'http') return false;
  final host = uri.host.toLowerCase();
  if (host == 'localhost' || host == '127.0.0.1' || host == '::1') {
    return true;
  }
  final parts = host.split('.');
  if (parts.length == 4) {
    final nums = parts.map(int.tryParse).toList();
    if (nums.every((n) => n != null && n >= 0 && n <= 255)) {
      final a = nums[0]!;
      final b = nums[1]!;
      if (a == 10) return true;
      if (a == 192 && b == 168) return true;
      if (a == 172 && b >= 16 && b <= 31) return true;
    }
  }
  return false;
}

class AnyModelRef {
  const AnyModelRef({required this.providerId, required this.modelId});
  final String providerId;
  final String modelId;

  String get key => '$providerId::$modelId';

  Map<String, dynamic> toJson() => {
        'providerId': providerId,
        'modelId': modelId,
      };

  static AnyModelRef? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final pid = raw['providerId'];
    final mid = raw['modelId'];
    if (pid is String && pid.isNotEmpty && mid is String && mid.isNotEmpty) {
      return AnyModelRef(providerId: pid, modelId: mid);
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is AnyModelRef &&
      other.providerId == providerId &&
      other.modelId == modelId;

  @override
  int get hashCode => Object.hash(providerId, modelId);
}

class AnyProvider {
  const AnyProvider({
    required this.id,
    required this.presetId,
    required this.name,
    required this.baseUrl,
    this.apiKey = '',
    this.models = const [],
    this.enabled = true,
  });

  final String id;
  final String presetId;
  final String name;
  final String baseUrl;
  final String apiKey;
  final List<String> models;
  final bool enabled;

  bool get validUrl => isAllowedAiEndpoint(normalizeAnyBaseUrl(baseUrl));
  bool get hasCredential {
    final preset = presetById(presetId);
    if (!preset.requiresKey) return true;
    return apiKey.trim().isNotEmpty && !apiKey.contains(RegExp(r'\s'));
  }

  bool get ready => enabled && validUrl && hasCredential && models.isNotEmpty;

  String get chatCompletionsUrl =>
      '${normalizeAnyBaseUrl(baseUrl)}/chat/completions';

  String get modelsUrl => '${normalizeAnyBaseUrl(baseUrl)}/models';

  AnyProvider copyWith({
    String? name,
    String? baseUrl,
    String? apiKey,
    List<String>? models,
    bool? enabled,
  }) =>
      AnyProvider(
        id: id,
        presetId: presetId,
        name: name ?? this.name,
        baseUrl: baseUrl ?? this.baseUrl,
        apiKey: apiKey ?? this.apiKey,
        models: models ?? this.models,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toPublicJson() => {
        'id': id,
        'presetId': presetId,
        'name': name,
        'baseUrl': normalizeAnyBaseUrl(baseUrl),
        'models': models,
        'enabled': enabled,
      };

  static AnyProvider? fromPublicJson(Object? raw, String apiKey) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final presetId = raw['presetId'];
    final name = raw['name'];
    final baseUrl = raw['baseUrl'];
    if (id is! String ||
        id.isEmpty ||
        baseUrl is! String ||
        name is! String) {
      return null;
    }
    final models = <String>[
      if (raw['models'] is List)
        for (final m in raw['models'] as List)
          if (m is String && m.trim().isNotEmpty) m.trim(),
    ];
    return AnyProvider(
      id: id,
      presetId: presetId is String ? presetId : 'custom',
      name: name,
      baseUrl: normalizeAnyBaseUrl(baseUrl),
      apiKey: apiKey,
      models: models,
      enabled: raw['enabled'] != false,
    );
  }
}

/// 可选联网搜索 API 配置；未配置时工具会明确报告“未配置搜索，未联网核验”。
class AnySearchConfig {
  const AnySearchConfig({
    this.provider = 'none',
    this.endpoint = '',
    this.apiKey = '',
  });

  /// `none` | `builtin`（免费网页搜索，无需 Key） | `tavily` | `exa` | `bocha` | `searxng`
  final String provider;
  final String endpoint;
  final String apiKey;

  bool get configured {
    if (provider == 'none') return false;
    if (provider == 'builtin') return true;
    if (provider == 'searxng') return isAllowedAiEndpoint(endpoint);
    return apiKey.trim().isNotEmpty;
  }

  AnySearchConfig copyWith({
    String? provider,
    String? endpoint,
    String? apiKey,
  }) =>
      AnySearchConfig(
        provider: provider ?? this.provider,
        endpoint: endpoint ?? this.endpoint,
        apiKey: apiKey ?? this.apiKey,
      );

  Map<String, dynamic> toPublicJson() => {
        'provider': provider,
        'endpoint': endpoint.trim(),
      };
}

/// Any 多供应商/多模型/搜索配置存储（密钥写入 FlutterSecureStorage，并自动迁移旧版单接口配置）。
class AnyConfigStore extends ChangeNotifier {
  AnyConfigStore({FlutterSecureStorage? secureStorage})
      : _secure = secureStorage ?? const FlutterSecureStorage();

  static const _prefsKey = 'local_file_drop.any.config.v1';
  static const _secretsKey = 'local_file_drop.any.keys.v1';
  static const _legacyKey = 'ai_reminders.config.v1';
  static const defaultAssistantName = 'Any';

  final FlutterSecureStorage _secure;
  SharedPreferences? _prefs;

  String _assistantName = defaultAssistantName;
  final List<AnyProvider> _providers = [];
  AnyModelRef? _fastModel;
  AnyModelRef? _thinkingModel;
  AnyModelRef? _assistantDefaultModel;
  AnyModelRef? _workDefaultModel;
  AnySearchConfig _search = const AnySearchConfig();
  String _reasoningEffort = 'auto';

  String get assistantName =>
      _assistantName.trim().isEmpty ? defaultAssistantName : _assistantName;
  List<AnyProvider> get providers => List.unmodifiable(_providers);
  AnyModelRef? get fastModel => _fastModel;
  AnyModelRef? get thinkingModel => _thinkingModel;
  AnyModelRef? get assistantDefaultModel => _assistantDefaultModel;
  AnyModelRef? get workDefaultModel => _workDefaultModel;
  AnySearchConfig get search => _search;

  /// 思考强度：auto / low / medium / high；不是外壳，会随聊天请求真实发送。
  String get reasoningEffort => _reasoningEffort;

  List<AnyModelRef> get allModels => [
        for (final p in _providers)
          if (p.enabled && p.validUrl && p.hasCredential)
            for (final m in p.models) AnyModelRef(providerId: p.id, modelId: m),
      ];

  bool get hasAnyReadyModel => allModels.isNotEmpty;

  AnyProvider? providerById(String? id) {
    if (id == null) return null;
    for (final p in _providers) {
      if (p.id == id) return p;
    }
    return null;
  }

  (AnyProvider, String)? resolveModel({
    required bool workMode,
    bool preferThinking = false,
  }) {
    final candidates = <AnyModelRef?>[
      if (preferThinking) _thinkingModel,
      if (workMode) _workDefaultModel else _assistantDefaultModel,
      if (!workMode) _fastModel else _thinkingModel,
      _fastModel,
      _thinkingModel,
      if (allModels.isNotEmpty) allModels.first,
    ];
    for (final ref in candidates) {
      if (ref == null) continue;
      final provider = providerById(ref.providerId);
      if (provider != null &&
          provider.enabled &&
          provider.validUrl &&
          provider.hasCredential &&
          provider.models.contains(ref.modelId)) {
        return (provider, ref.modelId);
      }
    }
    return null;
  }

  /// 模型标签：默认只显示模型短名（不塞网址），下拉里可再用 [fullLabelForRef]。
  String labelForRef(AnyModelRef? ref) {
    if (ref == null) return '自动';
    return shortModelName(ref.modelId);
  }

  /// 完整标签：供应商昵称 + 模型短名。
  String fullLabelForRef(AnyModelRef? ref) {
    if (ref == null) return '自动';
    final p = providerById(ref.providerId);
    final model = shortModelName(ref.modelId);
    return p == null ? model : '${displayProviderName(p)} · $model';
  }

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    final secrets = await _readSecrets();
    final raw = _prefs?.getString(_prefsKey);
    _providers.clear();
    if (raw != null && raw.isNotEmpty) {
      try {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        final name = data['assistantName'];
        _assistantName =
            (name is String && name.trim().isNotEmpty) ? name.trim() : 'Any';
        final list = data['providers'];
        if (list is List) {
          for (final item in list) {
            if (item is Map && item['id'] is String) {
              final id = item['id'] as String;
              final parsed = AnyProvider.fromPublicJson(item, secrets[id] ?? '');
              if (parsed == null) continue;
              final name = parsed.name.trim();
              _providers.add(name.isEmpty || name == '已迁移接口'
                  ? parsed.copyWith(
                      name: friendlyProviderNameForUrl(parsed.baseUrl))
                  : parsed);
            }
          }
        }
        final effort = data['reasoningEffort'];
        if (effort is String && anyReasoningEffortOptions.any((e) => e.$1 == effort)) {
          _reasoningEffort = effort;
        }
        _fastModel = AnyModelRef.fromJson(data['fastModel']);
        _thinkingModel = AnyModelRef.fromJson(data['thinkingModel']);
        _assistantDefaultModel =
            AnyModelRef.fromJson(data['assistantDefaultModel']);
        _workDefaultModel = AnyModelRef.fromJson(data['workDefaultModel']);
        final searchRaw = data['search'];
        if (searchRaw is Map) {
          _search = AnySearchConfig(
            provider: searchRaw['provider'] is String
                ? searchRaw['provider'] as String
                : 'none',
            endpoint: searchRaw['endpoint'] is String
                ? searchRaw['endpoint'] as String
                : '',
            apiKey: secrets['__search__'] ?? '',
          );
        }
      } catch (_) {}
    } else {
      await _migrateLegacy();
    }
    notifyListeners();
  }

  Future<Map<String, String>> _readSecrets() async {
    try {
      final raw = await _secure.read(key: _secretsKey);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {
          for (final entry in decoded.entries)
            if (entry.key is String && entry.value is String)
              entry.key as String: entry.value as String,
        };
      }
    } catch (_) {}
    return {};
  }

  Future<void> _migrateLegacy() async {
    try {
      final legacyRaw = await _secure.read(key: _legacyKey);
      if (legacyRaw == null || legacyRaw.isEmpty) return;
      final data = jsonDecode(legacyRaw) as List;
      if (data.length < 3) return;
      final endpoint = normalizeAnyBaseUrl('${data[0]}');
      final model = '${data[1]}'.trim();
      final key = '${data[2]}'.trim();
      if (!isAllowedAiEndpoint(endpoint) || model.isEmpty || key.isEmpty) return;
      const id = 'migrated-legacy';
      _providers.add(AnyProvider(
        id: id,
        presetId: 'custom',
        name: friendlyProviderNameForUrl(endpoint),
        baseUrl: endpoint,
        apiKey: key,
        models: [model],
      ));
      final ref = AnyModelRef(providerId: id, modelId: model);
      _fastModel = ref;
      _assistantDefaultModel = ref;
      await _save();
    } catch (_) {}
  }

  Future<void> _save() async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsKey,
      jsonEncode({
        'assistantName': assistantName,
        'providers': [for (final p in _providers) p.toPublicJson()],
        'fastModel': _fastModel?.toJson(),
        'thinkingModel': _thinkingModel?.toJson(),
        'assistantDefaultModel': _assistantDefaultModel?.toJson(),
        'workDefaultModel': _workDefaultModel?.toJson(),
        'search': _search.toPublicJson(),
        'reasoningEffort': _reasoningEffort,
      }),
    );
    final secrets = <String, String>{
      for (final p in _providers)
        if (p.apiKey.isNotEmpty) p.id: p.apiKey,
      if (_search.apiKey.isNotEmpty) '__search__': _search.apiKey,
    };
    try {
      if (secrets.isEmpty) {
        await _secure.delete(key: _secretsKey);
      } else {
        await _secure.write(key: _secretsKey, value: jsonEncode(secrets));
      }
    } catch (_) {
      // 安全存储不可用时仍保持内存态可用，避免页面崩掉。
    }
  }

  Future<void> setAssistantName(String name) async {
    final cleaned = name.trim();
    _assistantName = cleaned.isEmpty
        ? defaultAssistantName
        : cleaned.substring(0, cleaned.length.clamp(0, 20));
    await _save();
    notifyListeners();
  }

  Future<void> upsertProvider(AnyProvider provider) async {
    final normalized = provider.copyWith(
      baseUrl: normalizeAnyBaseUrl(provider.baseUrl),
      models: [
        for (final m in provider.models.toSet())
          if (m.trim().isNotEmpty) m.trim(),
      ],
    );
    final index = _providers.indexWhere((p) => p.id == normalized.id);
    if (index >= 0) {
      _providers[index] = normalized;
    } else {
      _providers.add(normalized);
    }
    if (_fastModel == null && normalized.models.isNotEmpty && normalized.ready) {
      _fastModel = AnyModelRef(
          providerId: normalized.id, modelId: normalized.models.first);
    }
    await _save();
    notifyListeners();
  }

  /// 只改昵称：保持地址、密钥、模型不变。
  Future<void> renameProvider(String id, String nickname) async {
    final index = _providers.indexWhere((p) => p.id == id);
    if (index < 0) return;
    final trimmed = nickname.trim();
    final current = _providers[index];
    _providers[index] = current.copyWith(
      name: trimmed.isEmpty
          ? friendlyProviderNameForUrl(current.baseUrl)
          : trimmed,
    );
    await _save();
    notifyListeners();
  }

  Future<void> removeProvider(String id) async {
    _providers.removeWhere((p) => p.id == id);
    if (_fastModel?.providerId == id) _fastModel = null;
    if (_thinkingModel?.providerId == id) _thinkingModel = null;
    if (_assistantDefaultModel?.providerId == id) _assistantDefaultModel = null;
    if (_workDefaultModel?.providerId == id) _workDefaultModel = null;
    await _save();
    notifyListeners();
  }

  Future<void> setModelSlots({
    AnyModelRef? fast,
    AnyModelRef? thinking,
    AnyModelRef? assistantDefault,
    AnyModelRef? workDefault,
    bool updateFast = false,
    bool updateThinking = false,
    bool updateAssistant = false,
    bool updateWork = false,
  }) async {
    if (updateFast) _fastModel = fast;
    if (updateThinking) _thinkingModel = thinking;
    if (updateAssistant) _assistantDefaultModel = assistantDefault;
    if (updateWork) _workDefaultModel = workDefault;
    await _save();
    notifyListeners();
  }

  Future<void> setSearchConfig(AnySearchConfig config) async {
    _search = config;
    await _save();
    notifyListeners();
  }

  /// 设置思考强度并落盘；会随下一次聊天请求生效。
  Future<void> setReasoningEffort(String effort) async {
    _reasoningEffort = anyReasoningEffortOptions.any((e) => e.$1 == effort)
        ? effort
        : 'auto';
    await _save();
    notifyListeners();
  }

  /// 通过 `GET {baseUrl}/models` 拉取可用模型列表。
  static Future<List<String>> fetchModels(AnyProvider provider) async {
    final base = normalizeAnyBaseUrl(provider.baseUrl);
    if (!isAllowedAiEndpoint(base)) {
      throw const FormatException('接口地址必须为 HTTPS（本机或局域网私有 IP 允许 HTTP）');
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse('$base/models'));
      req.followRedirects = false;
      if (provider.apiKey.trim().isNotEmpty) {
        req.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${provider.apiKey.trim()}',
        );
      }
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) {
        throw HttpException('拉取模型失败（HTTP ${resp.statusCode}）');
      }
      final bytes = await resp.fold<List<int>>([], (acc, chunk) {
        if (acc.length + chunk.length > 2 * 1024 * 1024) {
          throw const FormatException('模型列表过大');
        }
        acc.addAll(chunk);
        return acc;
      });
      final decoded = jsonDecode(utf8.decode(bytes));
      final list = decoded is Map ? decoded['data'] : decoded;
      if (list is! List) return const [];
      final ids = <String>{
        for (final item in list)
          if (item is Map && item['id'] is String)
            (item['id'] as String).trim()
          else if (item is String && item.trim().isNotEmpty)
            item.trim(),
      }..removeWhere((id) => id.isEmpty);
      return ids.toList()..sort();
    } finally {
      client.close(force: true);
    }
  }
}
