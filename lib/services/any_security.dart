/// Bug 3 [8] 安全边界：子进程最小白名单环境变量与输出流密钥脱敏拦截器。
class AnySecurity {
  AnySecurity._();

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
