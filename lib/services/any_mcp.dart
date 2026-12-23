import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'any_config.dart';
import 'any_security.dart';

class McpServerConfig {
  McpServerConfig({
    required this.id,
    required this.transport,
    this.enabled = true,
    this.command = '',
    this.args = const [],
    this.env = const {},
    this.url = '',
    this.headers = const {},
  });

  final String id;
  final String transport; // 'stdio' | 'http'
  final bool enabled;
  final String command;
  final List<String> args;
  final Map<String, String> env;
  final String url;
  final Map<String, String> headers;

  McpServerConfig copyWith({
    String? transport,
    bool? enabled,
    String? command,
    List<String>? args,
    Map<String, String>? env,
    String? url,
    Map<String, String>? headers,
  }) =>
      McpServerConfig(
        id: id,
        transport: transport ?? this.transport,
        enabled: enabled ?? this.enabled,
        command: command ?? this.command,
        args: args ?? this.args,
        env: env ?? this.env,
        url: url ?? this.url,
        headers: headers ?? this.headers,
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'transport': transport,
        if (command.isNotEmpty) 'command': command,
        if (args.isNotEmpty) 'args': args,
        if (env.isNotEmpty) 'env': env,
        if (url.isNotEmpty) 'url': url,
        if (headers.isNotEmpty) 'headers': headers,
      };

  static McpServerConfig? fromJson(String id, Object? raw) {
    if (raw is! Map) return null;
    final cleanId = id.trim();
    if (cleanId.isEmpty) return null;
    final url = '${raw['url'] ?? ''}'.trim();
    final command = '${raw['command'] ?? ''}'.trim();
    final rawTransport = '${raw['transport'] ?? ''}'.trim().toLowerCase();
    final transport = rawTransport == 'stdio' || rawTransport == 'http'
        ? rawTransport
        : (url.isNotEmpty ? 'http' : 'stdio');
    return McpServerConfig(
      id: cleanId,
      transport: transport,
      enabled: raw['enabled'] != false,
      command: command,
      args: raw['args'] is List
          ? [for (final a in raw['args'] as List) '$a']
          : const [],
      env: raw['env'] is Map
          ? {
              for (final e in (raw['env'] as Map).entries)
                '${e.key}': '${e.value}'
            }
          : const {},
      url: url,
      headers: raw['headers'] is Map
          ? {
              for (final e in (raw['headers'] as Map).entries)
                '${e.key}': '${e.value}'
            }
          : const {},
    );
  }
}

class McpToolInfo {
  const McpToolInfo({
    required this.serverId,
    required this.name,
    required this.description,
    required this.inputSchema,
  });

  final String serverId;
  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;

  String get namespacedName =>
      'mcp__${_sanitizeId(serverId)}__${_sanitizeId(name)}';

  Map<String, dynamic> toOpenAiSchema() => {
        'type': 'function',
        'function': {
          'name': namespacedName,
          'description': '[MCP:$serverId] $description',
          'parameters': inputSchema.isEmpty
              ? const {'type': 'object', 'properties': {}}
              : inputSchema,
        },
      };

  static String _sanitizeId(String raw) =>
      raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
}

class McpServerState {
  const McpServerState({
    required this.connected,
    this.tools = const [],
    this.error,
  });

  final bool connected;
  final List<McpToolInfo> tools;
  final String? error;
}

/// Bug 3 [3] 原传内置标准 MCP 客户端（stdio + Streamable HTTP / SSE）。
class McpClientManager extends ChangeNotifier {
  McpClientManager({
    String? configFilePath,
    FlutterSecureStorage? secureStorage,
  })  : _explicitConfigPath = configFilePath,
        _secure = secureStorage ?? const FlutterSecureStorage();

  static const _secretsKey = 'local_file_drop.mcp.secrets.v1';
  static const _securePlaceholder = '__SECURE__';

  final String? _explicitConfigPath;
  final FlutterSecureStorage _secure;
  final Map<String, McpServerConfig> _servers = {};
  final Map<String, McpServerState> _states = {};
  final Map<String, _McpSession> _sessions = {};
  String? _resolvedPath;

  /// 供输出流脱敏使用的 MCP 敏感请求头明文列表（仅内存只读）。
  List<String> get activeSecretValues => [
        for (final srv in _servers.values)
          for (final entry in srv.headers.entries)
            if (AnySecurity.isSecretKeyName(entry.key) &&
                entry.value.trim().length >= 8 &&
                entry.value != _securePlaceholder)
              entry.value.trim(),
      ];

  List<McpServerConfig> get servers =>
      _servers.values.toList()..sort((a, b) => a.id.compareTo(b.id));

  McpServerState stateOf(String id) =>
      _states[id] ?? const McpServerState(connected: false);

  String get configPath => _resolvedPath ?? _explicitConfigPath ?? '';

  Future<String> _ensureConfigPath() async {
    if (_resolvedPath != null) return _resolvedPath!;
    if (_explicitConfigPath != null) {
      _resolvedPath = _explicitConfigPath;
      return _resolvedPath!;
    }
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    _resolvedPath = p.join(dir.path, 'mcp_servers.json');
    return _resolvedPath!;
  }

  Future<void> load({bool autoConnect = false}) async {
    final path = await _ensureConfigPath();
    final file = File(path);
    _servers.clear();
    Map<String, String> secretMap = {};
    try {
      final rawSecrets = await _secure.read(key: _secretsKey);
      if (rawSecrets != null && rawSecrets.isNotEmpty) {
        final decodedSecrets = jsonDecode(rawSecrets);
        if (decodedSecrets is Map) {
          secretMap = {
            for (final e in decodedSecrets.entries) '${e.key}': '${e.value}'
          };
        }
      }
    } catch (_) {}
    if (file.existsSync()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map && decoded['mcpServers'] is Map) {
          final rawMap = decoded['mcpServers'] as Map;
          for (final entry in rawMap.entries) {
            final cfg = McpServerConfig.fromJson('${entry.key}', entry.value);
            if (cfg == null) continue;
            final hydratedHeaders = <String, String>{};
            for (final h in cfg.headers.entries) {
              if (h.value == _securePlaceholder) {
                hydratedHeaders[h.key] = secretMap['${cfg.id}:${h.key}'] ?? '';
              } else {
                hydratedHeaders[h.key] = h.value;
              }
            }
            _servers[cfg.id] = cfg.copyWith(headers: hydratedHeaders);
          }
        }
      } catch (_) {}
    }
    notifyListeners();
    if (autoConnect) {
      await refreshAll();
    }
  }

  Future<void> save() async {
    final path = await _ensureConfigPath();
    final file = File(path);
    await file.parent.create(recursive: true);
    final secretMap = <String, String>{};
    final publicServers = <String, Map<String, dynamic>>{};
    for (final entry in _servers.entries) {
      final cfg = entry.value;
      final publicHeaders = <String, String>{};
      for (final h in cfg.headers.entries) {
        if (AnySecurity.isSecretKeyName(h.key) && h.value.isNotEmpty) {
          secretMap['${cfg.id}:${h.key}'] = h.value;
          publicHeaders[h.key] = _securePlaceholder;
        } else {
          publicHeaders[h.key] = h.value;
        }
      }
      publicServers[entry.key] =
          cfg.copyWith(headers: publicHeaders).toJson();
    }
    try {
      if (secretMap.isEmpty) {
        await _secure.delete(key: _secretsKey);
      } else {
        await _secure.write(key: _secretsKey, value: jsonEncode(secretMap));
      }
    } catch (_) {}
    final doc = {'mcpServers': publicServers};
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(doc),
        flush: true);
  }

  Future<void> upsertServer(McpServerConfig config) async {
    _servers[config.id] = config;
    await save();
    await _disconnect(config.id);
    if (config.enabled) {
      await connectServer(config.id);
    } else {
      _states[config.id] = const McpServerState(connected: false);
      notifyListeners();
    }
  }

  Future<void> toggleServer(String id, bool enabled) async {
    final existing = _servers[id];
    if (existing == null) return;
    await upsertServer(existing.copyWith(enabled: enabled));
  }

  Future<void> removeServer(String id) async {
    await _disconnect(id);
    _servers.remove(id);
    _states.remove(id);
    await save();
    notifyListeners();
  }

  Future<void> refreshAll() async {
    for (final cfg in _servers.values) {
      if (cfg.enabled) {
        await connectServer(cfg.id);
      } else {
        await _disconnect(cfg.id);
        _states[cfg.id] = const McpServerState(connected: false);
      }
    }
    notifyListeners();
  }

  Future<void> connectServer(String id) async {
    final cfg = _servers[id];
    if (cfg == null) return;
    await _disconnect(id);
    try {
      final session = cfg.transport == 'http'
          ? _HttpMcpSession(cfg)
          : _StdioMcpSession(cfg);
      await session.initialize();
      final tools = await session.listTools();
      _sessions[id] = session;
      _states[id] = McpServerState(connected: true, tools: tools);
    } catch (e) {
      _states[id] = McpServerState(connected: false, error: '$e');
    }
    notifyListeners();
  }

  Future<void> _disconnect(String id) async {
    final session = _sessions.remove(id);
    await session?.close();
  }

  @override
  void dispose() {
    for (final s in _sessions.values) {
      unawaited(s.close());
    }
    _sessions.clear();
    super.dispose();
  }

  bool hasTool(String namespacedName) {
    for (final s in _states.values) {
      if (s.connected && s.tools.any((t) => t.namespacedName == namespacedName)) {
        return true;
      }
    }
    return false;
  }

  List<Map<String, dynamic>> openaiToolSchemas() {
    final out = <Map<String, dynamic>>[];
    for (final entry in _states.entries) {
      final cfg = _servers[entry.key];
      if (cfg == null || !cfg.enabled || !entry.value.connected) continue;
      for (final tool in entry.value.tools) {
        out.add(tool.toOpenAiSchema());
      }
    }
    return out;
  }

  Future<String> callNamespacedTool(
    String namespacedName,
    Map<String, dynamic> args, {
    Iterable<String> secrets = const [],
  }) async {
    for (final entry in _states.entries) {
      if (!entry.value.connected) continue;
      for (final tool in entry.value.tools) {
        if (tool.namespacedName == namespacedName) {
          final session = _sessions[entry.key];
          if (session == null) throw StateError('MCP 服务未连接：${entry.key}');
          final raw = await session.callTool(tool.name, args);
          return AnySecurity.redactSecrets(raw, knownSecrets: secrets);
        }
      }
    }
    throw StateError('未找到已启用的 MCP 工具：$namespacedName');
  }
}

abstract class _McpSession {
  Future<void> initialize();
  Future<List<McpToolInfo>> listTools();
  Future<String> callTool(String name, Map<String, dynamic> args);
  Future<void> close();
}

String _formatMcpCallResult(Map<String, dynamic> result) {
  final content = result['content'];
  if (content is List) {
    final parts = <String>[];
    for (final item in content) {
      if (item is Map && item['type'] == 'text' && item['text'] is String) {
        parts.add(item['text'] as String);
      } else {
        parts.add(jsonEncode(item));
      }
    }
    return parts.join('\n');
  }
  return jsonEncode(result);
}

class _StdioMcpSession extends _McpSession {
  _StdioMcpSession(this.config);
  final McpServerConfig config;
  Process? _proc;
  int _seq = 0;
  final _pending = <int, Completer<Map<String, dynamic>>>{};

  @override
  Future<void> initialize() async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      throw UnsupportedError('stdio MCP 仅支持桌面端');
    }
    if (config.command.trim().isEmpty) {
      throw const FormatException('stdio MCP 缺少 command');
    }
    final proc = _proc = await Process.start(
      config.command,
      config.args,
      includeParentEnvironment: false,
      environment: AnySecurity.sanitizeChildEnvironment(
        Platform.environment,
        extra: config.env,
      ),
    );
    unawaited(proc.stderr.drain<void>());
    proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (line.trim().isEmpty) return;
      try {
        final msg = Map<String, dynamic>.from(jsonDecode(line) as Map);
        final id = msg['id'];
        if (id is int) {
          final c = _pending.remove(id);
          if (msg['error'] != null) {
            c?.completeError(StateError('${msg['error']}'));
          } else {
            c?.complete(Map<String, dynamic>.from(msg['result'] ?? {}));
          }
        }
      } catch (_) {}
    }, onDone: () {
      for (final c in _pending.values) {
        if (!c.isCompleted) c.completeError(StateError('MCP stdio 进程已退出'));
      }
      _pending.clear();
    });
    await _request('initialize', {
      'protocolVersion': '2024-11-05',
      'capabilities': {},
      'clientInfo': {'name': 'yuanchuan-any', 'version': '0.28.1'},
    });
    _proc?.stdin.writeln(jsonEncode({
      'jsonrpc': '2.0',
      'method': 'notifications/initialized',
    }));
  }

  Future<Map<String, dynamic>> _request(
      String method, Map<String, dynamic> params) {
    final id = ++_seq;
    final c = _pending[id] = Completer<Map<String, dynamic>>();
    _proc?.stdin.writeln(jsonEncode({
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    }));
    return c.future.timeout(const Duration(seconds: 20));
  }

  @override
  Future<List<McpToolInfo>> listTools() async {
    final res = await _request('tools/list', const {});
    final list = res['tools'] as List? ?? const [];
    return [
      for (final raw in list)
        if (raw is Map && raw['name'] is String)
          McpToolInfo(
            serverId: config.id,
            name: raw['name'] as String,
            description: '${raw['description'] ?? ''}',
            inputSchema: raw['inputSchema'] is Map
                ? Map<String, dynamic>.from(raw['inputSchema'] as Map)
                : const {},
          ),
    ];
  }

  @override
  Future<String> callTool(String name, Map<String, dynamic> args) async {
    final res = await _request('tools/call', {'name': name, 'arguments': args});
    return _formatMcpCallResult(res);
  }

  @override
  Future<void> close() async {
    final proc = _proc;
    _proc = null;
    if (proc != null) {
      try {
        await proc.stdin.close();
        proc.kill();
      } catch (_) {}
    }
  }
}

class _HttpMcpSession extends _McpSession {
  _HttpMcpSession(this.config);
  final McpServerConfig config;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);
  int _seq = 0;
  String? _sessionId;

  @override
  Future<void> initialize() async {
    if (!isAllowedAiEndpoint(config.url)) {
      throw const FormatException('MCP HTTP 地址仅允许 HTTPS 或本机/局域网私有 IP');
    }
    await _request('initialize', {
      'protocolVersion': '2025-03-26',
      'capabilities': {},
      'clientInfo': {'name': 'yuanchuan-any', 'version': '0.28.1'},
    });
  }

  Future<Map<String, dynamic>> _request(
      String method, Map<String, dynamic> params) async {
    final id = ++_seq;
    final req = await _client.postUrl(Uri.parse(config.url));
    req.followRedirects = false;
    req.headers.contentType = ContentType.json;
    req.headers.set(
        HttpHeaders.acceptHeader, 'application/json, text/event-stream');
    if (_sessionId != null && _sessionId!.isNotEmpty) {
      req.headers.set('Mcp-Session-Id', _sessionId!);
    }
    for (final entry in config.headers.entries) {
      req.headers.set(entry.key, entry.value);
    }
    req.add(utf8.encode(jsonEncode({
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    })));
    final resp = await req.close().timeout(const Duration(seconds: 25));
    final sid = resp.headers.value('mcp-session-id');
    if (sid != null && sid.isNotEmpty) _sessionId = sid;
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw HttpException('MCP HTTP ${resp.statusCode}');
    }
    final contentType = resp.headers.contentType?.mimeType.toLowerCase() ?? '';
    if (contentType.contains('event-stream')) {
      await for (final line
          in resp.transform(utf8.decoder).transform(const LineSplitter())) {
        if (!line.startsWith('data:')) continue;
        final raw = line.substring(5).trim();
        if (raw.isEmpty || raw == '[DONE]') continue;
        final msg = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        if (msg['id'] == id) {
          if (msg['error'] != null) throw StateError('${msg['error']}');
          return Map<String, dynamic>.from(msg['result'] ?? {});
        }
      }
      throw StateError('MCP SSE 流未返回响应');
    }
    final body = await utf8.decoder.bind(resp).join();
    final msg = Map<String, dynamic>.from(jsonDecode(body) as Map);
    if (msg['error'] != null) throw StateError('${msg['error']}');
    return Map<String, dynamic>.from(msg['result'] ?? {});
  }

  @override
  Future<List<McpToolInfo>> listTools() async {
    final res = await _request('tools/list', const {});
    final list = res['tools'] as List? ?? const [];
    return [
      for (final raw in list)
        if (raw is Map && raw['name'] is String)
          McpToolInfo(
            serverId: config.id,
            name: raw['name'] as String,
            description: '${raw['description'] ?? ''}',
            inputSchema: raw['inputSchema'] is Map
                ? Map<String, dynamic>.from(raw['inputSchema'] as Map)
                : const {},
          ),
    ];
  }

  @override
  Future<String> callTool(String name, Map<String, dynamic> args) async {
    final res = await _request('tools/call', {'name': name, 'arguments': args});
    return _formatMcpCallResult(res);
  }

  @override
  Future<void> close() async {
    _client.close(force: true);
  }
}
