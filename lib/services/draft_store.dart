import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 输入框草稿持久化存储：按会话 key 保存未发送文字，
/// 切换页面、切 Tab 或重启应用后草稿均完整保留。
class DraftStore {
  static const _storageKey = 'local_file_drop.drafts.v1';
  final Map<String, String> _drafts = {};
  Timer? _saveTimer;
  SharedPreferences? _prefs;
  bool _loaded = false;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _prefs = prefs;
    _drafts.clear();
    final raw = prefs.getString(_storageKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (k is String && v is String && v.isNotEmpty) {
              _drafts[k] = v;
            }
          });
        }
      } catch (_) {}
    }
    _loaded = true;
  }

  String read(String key) => _drafts[key] ?? '';

  void write(String key, String text) {
    if (text.isEmpty) {
      if (_drafts.remove(key) == null) return;
    } else {
      if (_drafts[key] == text) return;
      _drafts[key] = text;
    }
    _scheduleSave();
  }

  void clear(String key) => write(key, '');

  void _scheduleSave() {
    if (!_loaded) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 250), () {
      unawaited(flush());
    });
  }

  Future<void> flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!_loaded) return;
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    if (_drafts.isEmpty) {
      await prefs.remove(_storageKey);
    } else {
      await prefs.setString(_storageKey, jsonEncode(_drafts));
    }
  }

  void dispose() {
    _saveTimer?.cancel();
  }
}
