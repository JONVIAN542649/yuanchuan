import 'dart:convert';

import 'package:path/path.dart' as p;

/// Bug 3 [8] 安全边界：子进程最小白名单环境变量与输出流密钥脱敏拦截器。
class AnySecurity {
  AnySecurity._();

  static const warning = '[删除/卸载需明确确认]';

  static bool isDestructiveDeleteOrUninstall(
          String toolName, Map<String, dynamic> args) =>
      destructiveReason(toolName, args) != null;

  // Scan every command segment, including quoted nested commands and scripts.
  static final _deleteCommand = RegExp(
    r'(?<![\w.-])(?:rm|del|erase|rd|rmdir|rimraf|remove-item(?:property)?|ri|unlink|clear-content|remove-appxpackage|uninstall-package|format)(?:\.exe|\.com|\.cmd)?(?![\w-])'
    r'|\bmsiexec(?:\.exe)?\b[^;&|\n]*?/(?:x(?=\W|$)|uninstall\b)'
    r'|\b(?:winget|choco|scoop|pip[0-9.]*|npm|wmic)(?:\.exe|\.cmd)?\b[^;&|\n]*?\buninstall\b'
    r'|\b(?:reg|sc)(?:\.exe)?\s+delete\b|\bschtasks(?:\.exe)?\b[^;&|\n]*/delete\b'
    r'|\b(?:file|directory|shutil|os|fs)\s*(?:\.|::)\s*(?:delete|rmtree|remove|removedirs|rmdir|unlink|rmSync|unlinkSync|rmdirSync|rm)\b'
    r'|\.\s*(?:unlink|rmdir|unlinkSync|rmdirSync)\s*\(',
    caseSensitive: false,
  );

  static final _encodedCommandAnyPrefix = RegExp(
    r'''-(?:enc|encodedcommand)\b\s+['"]?([A-Za-z0-9+/=_-]{16,})''',
    caseSensitive: false,
  );
  static final _encodedCommandShortFlag = RegExp(
    r'''\b(?:powershell|pwsh)(?:\.exe)?\b[^\r\n;&|]*?-(?:en|e)\b\s+['"]?([A-Za-z0-9+/=_-]{16,})''',
    caseSensitive: false,
  );
  static final _quotedConcat = RegExp(
    r"""('([^']*)'|"([^"]*)")\s*\+\s*('([^']*)'|"([^"]*)")""",
  );
  static final _commandDecorators = RegExp(r'''[`^"']''');

  static String _collapseQuotedConcat(String text) {
    var out = text;
    for (var i = 0; i < 12; i++) {
      final next = out.replaceAllMapped(_quotedConcat, (m) {
        final quote = m[2] != null ? "'" : '"';
        return '$quote${m[2] ?? m[3] ?? ''}${m[5] ?? m[6] ?? ''}$quote';
      });
      if (next == out) break;
      out = next;
    }
    return out;
  }

  static List<String> _decodeEncodedCommand(String token) {
    try {
      var normalized = token.replaceAll('-', '+').replaceAll('_', '/');
      final eq = normalized.indexOf('=');
      if (eq >= 0) normalized = normalized.substring(0, eq);
      if (normalized.length < 16 || normalized.length % 4 == 1) {
        return const [];
      }
      final padded =
          normalized.padRight(((normalized.length + 3) ~/ 4) * 4, '=');
      final bytes = base64Decode(padded);
      if (bytes.isEmpty || bytes.length > 65536) return const [];
      final candidates = <String>[
        utf8.decode(bytes, allowMalformed: true),
      ];
      if (bytes.length.isEven) {
        final units = <int>[
          for (var i = 0; i < bytes.length; i += 2)
            bytes[i] | (bytes[i + 1] << 8),
        ];
        while (units.isNotEmpty && units.last == 0) {
          units.removeLast();
        }
        if (units.isNotEmpty) candidates.add(String.fromCharCodes(units));
      }
      return candidates;
    } catch (_) {
      return const [];
    }
  }

  static String? _scanCommandText(String raw, int depth) {
    final legacy = raw.replaceAll(_commandDecorators, '');
    final direct = _deleteCommand.firstMatch(legacy);
    if (direct != null) return '检测到删除或卸载指令 ${direct[0]}';

    final collapsed = _collapseQuotedConcat(raw);
    final normalized = collapsed.replaceAll(_commandDecorators, '');
    if (normalized != legacy) {
      final match = _deleteCommand.firstMatch(normalized);
      if (match != null) return '检测到删除或卸载指令 ${match[0]}';
    }
    if (depth >= 3) return null;

    final sources = collapsed != raw ? [raw, collapsed] : [raw];
    for (final source in sources) {
      final matches = <Match>[
        ..._encodedCommandAnyPrefix.allMatches(source),
        ..._encodedCommandShortFlag.allMatches(source),
      ].take(16);
      for (final match in matches) {
        final token = match[1];
        if (token == null) continue;
        for (final decoded in _decodeEncodedCommand(token)) {
          final inner = _scanCommandText(decoded, depth + 1);
          if (inner != null) return inner;
        }
      }
    }
    return null;
  }

  static String? destructiveReason(String toolName, Map<String, dynamic> args) {
    final name = toolName.toLowerCase();
    final action = (args['action'] ?? '').toString().trim().toLowerCase();
    if (const {
          'todo_delete',
          'todo_clear_batch',
          'memory_clear_batch',
          'memory_forget',
          'file_delete'
        }.contains(name) ||
        (name == 'schedule_edit' && action == 'delete')) {
      return '删除或清空数据（$toolName）';
    }
    if (name.startsWith('mcp__') &&
        RegExp(r'delete|remove|uninstall|clear|erase|purge|destroy|drop|unlink|truncate|wipe|(?:^|_)(rm|del|rmdir)(?:_|$)|删除|卸载|清空',
                caseSensitive: false)
            .hasMatch(
                [name, action, args['operation'], args['method']].join('_'))) {
      return '外部工具可能删除数据或卸载软件';
    }
    if (name == 'pc_run_command' ||
        name == 'code_sandbox_run' ||
        name.startsWith('mcp__')) {
      for (final key in ['command', 'code', 'script', 'cmd']) {
        final raw = (args[key] ?? '').toString();
        if (raw.isEmpty) continue;
        final reason = _scanCommandText(raw, 0);
        if (reason != null) return reason;
      }
    }
    return null;
  }

  static bool isPathWithinSandbox(
      String rawPath, String workspaceDir, List<String> trustedDirs) {
    final path = rawPath.trim().replaceAll('/', '\\');
    if (path.split('\\').any((part) =>
            part == '..' ||
            (part != '.' && (part.endsWith('.') || part.endsWith(' ')))) ||
        path.startsWith(r'\\?\') ||
        path.startsWith(r'\\.\') ||
        RegExp(r'^[a-zA-Z]:($|[^\\])').hasMatch(path) ||
        path.replaceFirst(RegExp(r'^[a-zA-Z]:'), '').contains(':')) {
      return false;
    }
    if (path.startsWith('~')) return false;
    if (!p.windows.isAbsolute(path)) return !path.startsWith('\\');
    final target = p.windows.normalize(path.toLowerCase());
    for (final dir in [workspaceDir, ...trustedDirs]) {
      if (!p.windows.isAbsolute(dir)) continue;
      final root = p.windows.normalize(dir.toLowerCase());
      if (p.windows.equals(root, target) || p.windows.isWithin(root, target)) {
        return true;
      }
    }
    return false;
  }

  static const Set<String> _safeEnvKeys = {
    'SYSTEMROOT',
    'WINDIR',
    'COMSPEC',
    'PATH',
    'PATHEXT',
    'TEMP',
    'TMP',
    'USERPROFILE',
    'HOMEDRIVE',
    'HOMEPATH',
    'APPDATA',
    'LOCALAPPDATA',
    'PROGRAMFILES',
    'PROGRAMFILES(X86)',
    'COMMONPROGRAMFILES',
    'OS',
    'NUMBER_OF_PROCESSORS',
    'PROCESSOR_ARCHITECTURE',
    'LANG',
    'LC_ALL',
    'HOME',
    'TERM',
    'USERNAME',
    'PYTHONIOENCODING',
  };

  static final RegExp _secretKeyPattern = RegExp(
    r'(KEY|TOKEN|SECRET|PASSWORD|PASSWD|CREDENTIAL|AUTH|COOKIE|BEARER|PRIVATE|^OPENAI_|^ANTHROPIC_|^DEEPSEEK_|^DASHSCOPE_|^GEMINI_|^SPARK_|^AWS_|^AZURE_|^GITHUB_|^GH_)',
    caseSensitive: false,
  );

  static final List<RegExp> _secretValuePatterns = [
    RegExp(r'\bsk-[A-Za-z0-9_-]{16,}\b'),
    RegExp(r'\bAIza[0-9A-Za-z_-]{30,}\b'),
    RegExp(r'\bgh[pou]_[A-Za-z0-9]{20,}\b'),
    RegExp(r'\bgithub_pat_[A-Za-z0-9_]{20,}\b'),
    RegExp(r'\bxox[baprs]-[A-Za-z0-9-]{12,}\b'),
    RegExp(r'\bAKIA[0-9A-Z]{16}\b'),
    RegExp(r'Bearer\s+[A-Za-z0-9._-]{20,}', caseSensitive: false),
    RegExp(
      r'''(api[_-]?key|access[_-]?token|secret[_-]?key|password)\s*[:=]\s*['"]?[A-Za-z0-9._/+=-]{12,}['"]?''',
      caseSensitive: false,
    ),
  ];

  static bool isSecretKeyName(String key) => _secretKeyPattern.hasMatch(key);

  /// 生成子进程最小白名单环境变量，剥离一切密钥/令牌/凭据变量。
  static Map<String, String> sanitizeChildEnvironment(
    Map<String, String> parentEnv, {
    Map<String, String>? extra,
  }) {
    final result = <String, String>{};
    for (final entry in parentEnv.entries) {
      final upper = entry.key.toUpperCase();
      if (!_safeEnvKeys.contains(upper)) continue;
      if (_secretKeyPattern.hasMatch(entry.key)) continue;
      result[entry.key] = entry.value;
    }
    if (extra != null) {
      for (final entry in extra.entries) {
        if (_secretKeyPattern.hasMatch(entry.key)) continue;
        result[entry.key] = entry.value;
      }
    }
    return result;
  }

  /// 对输出流文本执行密钥脱敏：同时拦截已知明文密钥与常见密钥格式。
  static String redactSecrets(
    String text, {
    Iterable<String> knownSecrets = const [],
  }) {
    if (text.isEmpty) return text;
    var out = text;
    for (final raw in knownSecrets) {
      final secret = raw.trim();
      if (secret.length < 8) continue;
      if (out.contains(secret)) {
        out = out.replaceAll(secret, '[REDACTED_SECRET]');
      }
    }
    for (final pattern in _secretValuePatterns) {
      out = out.replaceAll(pattern, '[REDACTED_SECRET]');
    }
    return out;
  }
}
