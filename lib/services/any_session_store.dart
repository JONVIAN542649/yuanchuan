import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 每条 Any 回复的「证据与操作」胶囊明细。
class AnyEvidence {
  const AnyEvidence({
    required this.label,
    required this.source,
    this.detail = '',
  });

  final String label;
  final String source;
  final String detail;

  Map<String, dynamic> toJson() => {
        'label': label,
        'source': source,
        if (detail.isNotEmpty) 'detail': detail,
      };

  static AnyEvidence? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final label = raw['label'];
    final source = raw['source'];
    if (label is! String || source is! String) return null;
    return AnyEvidence(
      label: label,
      source: source,
      detail: raw['detail'] is String ? raw['detail'] as String : '',
    );
  }
}

/// 高风险操作的待确认卡片。
class AnyPendingAction {
  const AnyPendingAction({
    required this.id,
    required this.toolName,
    required this.summary,
    required this.args,
    this.status = 'pending',
    this.resultText = '',
  });

  final String id;
  final String toolName;
  final String summary;
  final Map<String, dynamic> args;

  /// `pending` | `done` | `cancelled` | `failed`
  final String status;
  final String resultText;

  AnyPendingAction copyWith({String? status, String? resultText}) =>
      AnyPendingAction(
        id: id,
        toolName: toolName,
        summary: summary,
        args: args,
        status: status ?? this.status,
        resultText: resultText ?? this.resultText,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'toolName': toolName,
        'summary': summary,
        'args': args,
        'status': status,
        if (resultText.isNotEmpty) 'resultText': resultText,
      };

  static AnyPendingAction? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final toolName = raw['toolName'];
    final summary = raw['summary'];
    final args = raw['args'];
    if (id is! String ||
        toolName is! String ||
        summary is! String ||
        args is! Map) {
      return null;
    }
    return AnyPendingAction(
      id: id,
      toolName: toolName,
      summary: summary,
      args: Map<String, dynamic>.from(args),
      status: raw['status'] is String ? raw['status'] as String : 'pending',
      resultText:
          raw['resultText'] is String ? raw['resultText'] as String : '',
    );
  }
}

class AnyChatMessage {
  const AnyChatMessage({
    required this.id,
    required this.role,
    required this.content,
    required this.timestamp,
    this.evidence = const [],
    this.attachments = const [],
    this.originalText,
    this.pendingActions = const [],
  });

  final String id;
  final String role; // 'user' | 'assistant'
  final String content;
  final DateTime timestamp;
  final List<AnyEvidence> evidence;
  final List<Map<String, dynamic>> attachments;
  final String? originalText;
  final List<AnyPendingAction> pendingActions;

  AnyChatMessage copyWith({
    String? content,
    List<AnyEvidence>? evidence,
    List<AnyPendingAction>? pendingActions,
  }) =>
      AnyChatMessage(
        id: id,
        role: role,
        content: content ?? this.content,
        attachments: attachments,
        originalText: originalText,
        timestamp: timestamp,
        evidence: evidence ?? this.evidence,
        pendingActions: pendingActions ?? this.pendingActions,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'role': role,
        'content': content,
        if (attachments.isNotEmpty) 'attachments': attachments,
        if (originalText != null) 'originalText': originalText,
        'timestamp': timestamp.millisecondsSinceEpoch,
        if (evidence.isNotEmpty)
          'evidence': [for (final e in evidence) e.toJson()],
        if (pendingActions.isNotEmpty)
          'pendingActions': [for (final a in pendingActions) a.toJson()],
      };

  static AnyChatMessage? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final role = raw['role'];
    final content = raw['content'];
    final ts = raw['timestamp'];
    if (id is! String || role is! String || content is! String || ts is! int) {
      return null;
    }
    return AnyChatMessage(
      id: id,
      role: role,
      content: content,
      attachments: [
        for (final a in (raw['attachments'] as List? ?? []))
          if (a is Map) Map<String, dynamic>.from(a)
      ],
      originalText: raw['originalText'] as String?,
      timestamp: DateTime.fromMillisecondsSinceEpoch(ts),
      evidence: [
        if (raw['evidence'] is List)
          for (final item in raw['evidence'] as List)
            if (AnyEvidence.fromJson(item) case final ev?) ev,
      ],
      pendingActions: [
        if (raw['pendingActions'] is List)
          for (final item in raw['pendingActions'] as List)
            if (AnyPendingAction.fromJson(item) case final ac?) ac,
      ],
    );
  }
}

class AnySession {
  const AnySession({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.messages = const [],
  });

  final String id;
  final String title;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<AnyChatMessage> messages;

  bool get isAssistant => id == AnySessionStore.assistantId;

  AnySession copyWith({
    String? title,
    DateTime? updatedAt,
    List<AnyChatMessage>? messages,
  }) =>
      AnySession(
        id: id,
        title: title ?? this.title,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        messages: messages ?? this.messages,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'createdAt': createdAt.millisecondsSinceEpoch,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
        'messages': [for (final m in messages) m.toJson()],
      };

  static AnySession? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final title = raw['title'];
    final createdAt = raw['createdAt'];
    final updatedAt = raw['updatedAt'];
    if (id is! String ||
        title is! String ||
        createdAt is! int ||
        updatedAt is! int) {
      return null;
    }
    return AnySession(
      id: id,
      title: title,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdAt),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAt),
      messages: [
        if (raw['messages'] is List)
          for (final item in raw['messages'] as List)
            if (AnyChatMessage.fromJson(item) case final m?)
              if (m.id != 'greet-$id') m,
      ],
    );
  }
}

String anyWorkGreeting(DateTime now) {
  final h = now.hour;
  final prefix = h < 5
      ? '凌晨好'
      : h < 11
          ? '早上好'
          : h < 14
              ? '中午好'
              : h < 18
                  ? '下午好'
                  : '晚上好';
  return '$prefix，这次要处理什么？';
}

/// Any 双模式会话存储：
/// - 助理模式：始终唯一一个长期会话（`id == 'assistant'`），无新建按钮。
/// - 工作模式：支持多个历史会话（新建、切换、重命名、删除、搜索）。
class AnySessionStore extends ChangeNotifier {
  static const assistantId = 'assistant';
  static const _storageKey = 'local_file_drop.any.sessions.v1';

  SharedPreferences? _prefs;
  final Map<String, AnySession> _sessions = {};
  int _seq = 0;

  AnySession get assistantSession =>
      _sessions[assistantId] ??
      (_sessions[assistantId] = AnySession(
        id: assistantId,
        title: '助理',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ));

  List<AnySession> get workSessions {
    final list = _sessions.values.where((s) => !s.isAssistant).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  AnySession? sessionById(String id) =>
      id == assistantId ? assistantSession : _sessions[id];

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    _sessions.clear();
    final raw = _prefs?.getString(_storageKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final list = jsonDecode(raw) as List<dynamic>;
        for (final item in list) {
          final session = AnySession.fromJson(item);
          if (session != null) _sessions[session.id] = session;
        }
      } catch (_) {}
    }
    assistantSession;
    notifyListeners();
  }

  Future<void> _save() async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      jsonEncode([for (final s in _sessions.values) s.toJson()]),
    );
  }

  Future<AnySession> createWorkSession({DateTime? now}) async {
    final ts = now ?? DateTime.now();
    _seq++;
    final id = 'work-${ts.microsecondsSinceEpoch}-$_seq';
    final session = AnySession(
      id: id,
      title: '新对话',
      createdAt: ts,
      updatedAt: ts,
      messages: const [],
    );
    _sessions[id] = session;
    await _save();
    notifyListeners();
    return session;
  }

  Future<void> appendMessage(String sessionId, AnyChatMessage message) async {
    final existing = sessionById(sessionId);
    if (existing == null) return;
    final nextMessages = [...existing.messages, message];
    var title = existing.title;
    if (!existing.isAssistant &&
        title == '新对话' &&
        message.role == 'user' &&
        message.content.trim().isNotEmpty) {
      final clean = message.content.trim().replaceAll('\n', ' ');
      title = clean.length <= 18 ? clean : '${clean.substring(0, 18)}…';
    }
    _sessions[sessionId] = existing.copyWith(
      title: title,
      updatedAt: message.timestamp,
      messages: nextMessages,
    );
    await _save();
    notifyListeners();
  }

  Future<void> rewind(String sessionId, String messageId) async {
    final s = sessionById(sessionId);
    if (s == null) return;
    final i =
        s.messages.indexWhere((m) => m.id == messageId && m.role == 'user');
    if (i < 0) return;
    _sessions[sessionId] = s.copyWith(
        messages: s.messages.take(i).toList(), updatedAt: DateTime.now());
    await _save();
    notifyListeners();
  }

  Future<void> updateActionState(
    String sessionId,
    String messageId,
    String actionId, {
    required String status,
    String resultText = '',
  }) async {
    final existing = sessionById(sessionId);
    if (existing == null) return;
    final nextMessages = [
      for (final m in existing.messages)
        if (m.id != messageId)
          m
        else
          m.copyWith(
            pendingActions: [
              for (final a in m.pendingActions)
                if (a.id != actionId)
                  a
                else
                  a.copyWith(status: status, resultText: resultText),
            ],
          ),
    ];
    _sessions[sessionId] = existing.copyWith(messages: nextMessages);
    await _save();
    notifyListeners();
  }

  Future<void> renameSession(String sessionId, String title) async {
    if (sessionId == assistantId) return;
    final existing = _sessions[sessionId];
    final cleaned = title.trim();
    if (existing == null || cleaned.isEmpty) return;
    _sessions[sessionId] = existing.copyWith(title: cleaned);
    await _save();
    notifyListeners();
  }

  Future<void> deleteSession(String sessionId) async {
    if (sessionId == assistantId) return;
    if (_sessions.remove(sessionId) != null) {
      await _save();
      notifyListeners();
    }
  }

  List<AnySession> searchWorkSessions(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return workSessions;
    return [
      for (final s in workSessions)
        if (s.title.toLowerCase().contains(q) ||
            s.messages.any((m) => m.content.toLowerCase().contains(q)))
          s,
    ];
  }
}
