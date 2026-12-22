import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 允许写入长期记忆（CORE.md）的来源白名单；严禁把模型猜测写进长期记忆。
const Set<String> allowedMemorySources = {
  'user_said',
  'user_correction',
  'schedule',
  'exam',
  'grade',
  'favorite',
  'web',
  'chat',
  'tool',
};

const Set<String> blockedMemorySources = {
  'guess',
  'inferred',
  'model_guess',
  'assistant_guess',
  'hypothesis',
  'speculation',
};

typedef MemoryHit = ({AnyMemoryEntry entry, double score, double confidence});

class AnyMemoryEntry {
  const AnyMemoryEntry({
    required this.id,
    required this.text,
    required this.source,
    required this.updatedAt,
    required this.revision,
    this.deleted = false,
    this.supersededBy,
  });

  final String id;
  final String text;
  final String source;
  final DateTime updatedAt;
  final String revision;
  final bool deleted;
  final String? supersededBy;

  AnyMemoryEntry copyWith({
    String? text,
    String? source,
    DateTime? updatedAt,
    String? revision,
    bool? deleted,
    String? supersededBy,
  }) =>
      AnyMemoryEntry(
        id: id,
        text: text ?? this.text,
        source: source ?? this.source,
        updatedAt: updatedAt ?? this.updatedAt,
        revision: revision ?? this.revision,
        deleted: deleted ?? this.deleted,
        supersededBy: supersededBy ?? this.supersededBy,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'source': source,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
        'revision': revision,
        if (deleted) 'deleted': true,
        if (supersededBy != null) 'supersededBy': supersededBy,
      };

  static AnyMemoryEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final text = raw['text'];
    final source = raw['source'];
    final updatedAt = raw['updatedAt'];
    final revision = raw['revision'];
    if (id is! String ||
        id.isEmpty ||
        text is! String ||
        source is! String ||
        updatedAt is! int ||
        revision is! String) {
      return null;
    }
    return AnyMemoryEntry(
      id: id,
      text: text,
      source: source,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAt),
      revision: revision,
      deleted: raw['deleted'] == true,
      supersededBy: raw['supersededBy'] is String
          ? raw['supersededBy'] as String
          : null,
    );
  }
}

/// 写入准入异常（拒绝猜测/空内容/非法来源）。
class MemoryAdmissionException implements Exception {
  const MemoryAdmissionException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// OpenClaw 双层 Markdown + Claude Code 自动记忆 + 纯 Dart BM25 精确检索。
///
/// 目录结构：
/// - `entries.json`：结构化无损真源（含来源、时间戳、修订号与墓碑，用于局域网同步与撤销）。
/// - `CORE.md`：自动渲染的长期记忆 Markdown（仅含用户陈述、纠偏或已验证工具事实）。
/// - `logs/YYYY-MM-DD.md`：追加式当日事实日志。
class AnyMemoryStore extends ChangeNotifier {
  AnyMemoryStore({
    required this.localDeviceId,
    this.directory,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final String localDeviceId;
  final Directory? directory;
  final DateTime Function() _now;

  final Map<String, AnyMemoryEntry> _entries = {};
  AnyMemoryEntry? _lastDeleted;
  int _clock = 0;
  bool _loaded = false;
  Directory? _dir;

  List<AnyMemoryEntry> get activeEntries {
    final list = _entries.values.where((e) => !e.deleted).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  bool get canUndoDelete => _lastDeleted != null;

  String get coreMarkdown {
    final active = activeEntries;
    if (active.isEmpty) return '# Any 长期记忆\n\n（暂无记录）\n';
    final buf = StringBuffer('# Any 长期记忆\n\n');
    for (final e in active) {
      final date = e.updatedAt.toLocal().toString().substring(0, 16);
      buf.writeln('- [${e.source} · $date] ${e.text}');
    }
    return buf.toString();
  }

  Future<Directory> _root() async =>
      _dir ??= directory ??
          Directory(
              '${(await getApplicationSupportDirectory()).path}/any-memory-v1');

  String _stamp() {
    final micros = _now().toUtc().microsecondsSinceEpoch;
    _clock = micros > _clock ? micros : _clock + 1;
    return '${_clock.toString().padLeft(18, '0')}:$localDeviceId';
  }

  Future<void> load() async {
    final root = await _root();
    _entries.clear();
    final file = File('${root.path}/entries.json');
    if (await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is List) {
          for (final item in decoded) {
            final entry = AnyMemoryEntry.fromJson(item);
            if (entry != null) {
              _entries[entry.id] = entry;
              _observeRevision(entry.revision);
            }
          }
        }
      } catch (_) {}
    }
    _loaded = true;
    notifyListeners();
  }

  void _observeRevision(String revision) {
    final colon = revision.indexOf(':');
    if (colon <= 0) return;
    final n = int.tryParse(revision.substring(0, colon));
    if (n != null && n > _clock) _clock = n;
  }

  Future<void> _persist() async {
    if (!_loaded) return;
    final root = await _root();
    await root.create(recursive: true);
    final entriesFile = File('${root.path}/entries.json');
    final temp = File('${root.path}/entries.json.tmp');
    await temp.writeAsString(
      jsonEncode([for (final e in _entries.values) e.toJson()]),
      flush: true,
    );
    await temp.rename(entriesFile.path);
    await File('${root.path}/CORE.md').writeAsString(coreMarkdown, flush: true);
  }

  /// 写入准入校验：仅允许白名单来源，拒绝猜测与空内容。
  AnyMemoryEntry _validate(String text, String source) {
    final cleaned = text.trim();
    final normalizedSource = source.trim().toLowerCase();
    if (cleaned.isEmpty) {
      throw const MemoryAdmissionException('记忆内容不能为空');
    }
    if (cleaned.length > 500) {
      throw const MemoryAdmissionException('单条记忆不能超过 500 字');
    }
    if (blockedMemorySources.contains(normalizedSource) ||
        !allowedMemorySources.contains(normalizedSource)) {
      throw MemoryAdmissionException('拒绝写入未核验来源：$source');
    }
    final ts = _now();
    final id = sha256
        .convert(utf8.encode('${ts.microsecondsSinceEpoch}|$localDeviceId|$cleaned'))
        .toString()
        .substring(0, 12);
    return AnyMemoryEntry(
      id: id,
      text: cleaned,
      source: normalizedSource,
      updatedAt: ts,
      revision: _stamp(),
    );
  }

  Future<AnyMemoryEntry> add(
    String text, {
    String source = 'user_said',
  }) async {
    final entry = _validate(text, source);
    _entries[entry.id] = entry;
    await _persist();
    await appendDailyLog('[${entry.source}] ${entry.text}');
    notifyListeners();
    return entry;
  }

  Future<AnyMemoryEntry> update(String id, String text, {String? source}) async {
    final existing = _entries[id];
    if (existing == null || existing.deleted) {
      throw const MemoryAdmissionException('记忆条目不存在');
    }
    final checked = _validate(text, source ?? existing.source);
    final updated = existing.copyWith(
      text: checked.text,
      source: checked.source,
      updatedAt: checked.updatedAt,
      revision: checked.revision,
    );
    _entries[id] = updated;
    await _persist();
    await appendDailyLog('[edit:${updated.source}] ${updated.text}');
    notifyListeners();
    return updated;
  }

  Future<bool> remove(String id) async {
    final existing = _entries[id];
    if (existing == null || existing.deleted) return false;
    _lastDeleted = existing;
    _entries[id] = existing.copyWith(
      deleted: true,
      updatedAt: _now(),
      revision: _stamp(),
    );
    await _persist();
    await appendDailyLog('[forget] ${existing.text}');
    notifyListeners();
    return true;
  }

  Future<AnyMemoryEntry?> undoDelete() async {
    final prev = _lastDeleted;
    if (prev == null) return null;
    _lastDeleted = null;
    final restored = prev.copyWith(
      deleted: false,
      updatedAt: _now(),
      revision: _stamp(),
    );
    _entries[prev.id] = restored;
    await _persist();
    notifyListeners();
    return restored;
  }

  Future<int> clearAll() async {
    var count = 0;
    final ts = _now();
    for (final entry in _entries.values.toList()) {
      if (!entry.deleted) {
        _entries[entry.id] = entry.copyWith(
          deleted: true,
          updatedAt: ts,
          revision: _stamp(),
        );
        count++;
      }
    }
    if (count > 0) {
      await _persist();
      await appendDailyLog('[clear_all] 已清空 $count 条长期记忆');
      notifyListeners();
    }
    return count;
  }

  Future<void> appendDailyLog(String line) async {
    try {
      final root = await _root();
      final logsDir = Directory('${root.path}/logs');
      await logsDir.create(recursive: true);
      final local = _now().toLocal();
      final day =
          '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
      final clock =
          '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
      final logFile = File('${logsDir.path}/$day.md');
      await logFile.writeAsString(
        '- $clock $line\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {}
  }

  /// 纯 Dart BM25 检索（支持中文二元切分 + 英文/数字整词精确命中）。
  List<AnyMemoryEntry> search(String query, {int limit = 6}) {
    return _rank(query, limit).map((e) => e.$2).toList();
  }

  List<MemoryHit> searchWithScores(String query,
      {int limit = 6, DateTime? now}) {
    final time = now ?? _now();
    final hits = _rank(query, null).map((pair) {
      final (score, entry) = pair;
      final days = math.max(0, time.difference(entry.updatedAt).inHours) / 24;
      // Saturating BM25 relevance, with a 90-day freshness half-life.
      final confidence =
          (1 - math.exp(-score)) * (0.65 + 0.35 * math.pow(0.5, days / 90));
      return (entry: entry, score: score, confidence: confidence);
    }).toList()
      ..sort((a, b) {
        final cmp = b.confidence.compareTo(a.confidence);
        return cmp != 0 ? cmp : b.entry.updatedAt.compareTo(a.entry.updatedAt);
      });
    return hits.take(limit).toList();
  }

  List<(double, AnyMemoryEntry)> _rank(String query, int? limit) {
    final docs = activeEntries;
    if (docs.isEmpty) return const [];
    final qTokens = _tokenize(query);
    if (qTokens.isEmpty) {
      return limit == null
          ? []
          : docs.take(limit).map((e) => (0.0, e)).toList();
    }

    final tokenizedDocs = [for (final d in docs) _tokenize('${d.source} ${d.text}')];
    final avgLen = tokenizedDocs.fold<int>(0, (s, t) => s + t.length) / docs.length;
    final df = <String, int>{};
    for (final tokens in tokenizedDocs) {
      for (final tok in tokens.toSet()) {
        df[tok] = (df[tok] ?? 0) + 1;
      }
    }

    const k1 = 1.5;
    const b = 0.75;
    final scored = <(double, AnyMemoryEntry)>[];
    for (var i = 0; i < docs.length; i++) {
      final tokens = tokenizedDocs[i];
      if (tokens.isEmpty) continue;
      final tf = <String, int>{};
      for (final tok in tokens) {
        tf[tok] = (tf[tok] ?? 0) + 1;
      }
      var score = 0.0;
      for (final q in qTokens) {
        final freq = tf[q] ?? 0;
        if (freq == 0) continue;
        final docFreq = df[q] ?? 0;
        final idf = math.log(1.0 + (docs.length - docFreq + 0.5) / (docFreq + 0.5));
        final norm = freq * (k1 + 1.0) / (freq + k1 * (1.0 - b + b * tokens.length / (avgLen == 0 ? 1 : avgLen)));
        score += idf * norm;
      }
      if (score > 0) scored.add((score, docs[i]));
    }
    scored.sort((a, b) {
      final cmp = b.$1.compareTo(a.$1);
      return cmp != 0 ? cmp : b.$2.updatedAt.compareTo(a.$2.updatedAt);
    });
    return limit == null ? scored : scored.take(limit).toList();
  }

  static List<String> _tokenize(String text) {
    final lower = text.toLowerCase();
    final tokens = <String>[];
    for (final m in RegExp(r'[a-z0-9_]+').allMatches(lower)) {
      tokens.add(m.group(0)!);
    }
    final cjk = RegExp(r'[\u4e00-\u9fff]+').allMatches(lower);
    for (final m in cjk) {
      final run = m.group(0)!;
      if (run.length == 1) {
        tokens.add(run);
      } else {
        for (var i = 0; i < run.length - 1; i++) {
          tokens.add(run.substring(i, i + 2));
        }
      }
    }
    return tokens;
  }

  // ── 局域网无云端同步载荷（按修订号 + 墓碑合并） ──
  Map<String, dynamic> payload() {
    final list = _entries.values.toList()..sort((a, b) => a.id.compareTo(b.id));
    final encoded = [for (final e in list) e.toJson()];
    final digest = sha256.convert(utf8.encode(jsonEncode(encoded))).toString();
    return {
      'digest': digest,
      'entries': encoded,
    };
  }

  Future<int> merge(Map<String, dynamic> remote) async {
    final raw = remote['entries'];
    if (raw is! List) return 0;
    var changed = 0;
    for (final item in raw) {
      final entry = AnyMemoryEntry.fromJson(item);
      if (entry == null) continue;
      if (blockedMemorySources.contains(entry.source.toLowerCase()) ||
          !allowedMemorySources.contains(entry.source.toLowerCase())) {
        continue;
      }
      _observeRevision(entry.revision);
      final local = _entries[entry.id];
      if (local == null || entry.revision.compareTo(local.revision) > 0) {
        _entries[entry.id] = entry;
        changed++;
      }
    }
    if (changed > 0) {
      await _persist();
      notifyListeners();
    }
    return changed;
  }
}
