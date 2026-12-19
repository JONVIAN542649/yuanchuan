import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一个可添加的插件。id 是稳定标识，持久化只存 id，不存名称与图标，
/// 以后改文案不会让用户的选择失效。
class PluginDescriptor {
  const PluginDescriptor({
    required this.id,
    required this.name,
  });

  final String id;
  final String name;
}

/// 内置插件目录。
/// 学习通 / 教务入口留给后续扩展，这里不放「假的已添加项」。
const List<PluginDescriptor> availablePlugins = [
  PluginDescriptor(id: 'schedule', name: '课表'),
  PluginDescriptor(id: 'reminders', name: '待办'),
  PluginDescriptor(id: 'downloads', name: '网盘下载'),
  PluginDescriptor(id: 'remote', name: '远程桌面'),
];

PluginDescriptor? pluginById(String id) {
  for (final plugin in availablePlugins) {
    if (plugin.id == id) return plugin;
  }
  return null;
}

/// 插件注册表：哪些插件已添加、顺序、以及是否显示在首页 / 左栏。
///
/// 「移除」只是从列表里拿掉（隐藏），不动插件自己的数据——课表还在，
/// 重新添加回来内容原样。
///
/// [catalog] 可注入：生产用 [availablePlugins]，测试用多插件目录验证排序与
/// 持久化（不把数量写死成两个）。
class PluginRegistry extends ChangeNotifier {
  PluginRegistry({List<PluginDescriptor>? catalog})
      : catalog = List.unmodifiable(catalog ?? availablePlugins);

  final List<PluginDescriptor> catalog;

  static const _key = 'local_file_drop.plugins.v1';

  /// 已添加的插件 id，按用户排定的顺序。
  final List<String> _added = [];

  /// 显示在首页（Android）或左栏（Windows）的插件 id 集合。
  final Set<String> _shown = {};

  bool _loaded = false;
  SharedPreferences? _preferences;

  PluginDescriptor? _byId(String id) {
    for (final plugin in catalog) {
      if (plugin.id == id) return plugin;
    }
    return null;
  }

  List<String> get addedIds => List.unmodifiable(_added);

  /// 已添加且显示在首页 / 左栏的插件，保持用户排定的顺序。
  List<PluginDescriptor> get visiblePlugins => [
        for (final id in _added)
          if (_shown.contains(id))
            if (_byId(id) case final plugin?) plugin,
      ];

  /// 已添加但被隐藏的插件（Windows 的「更多」里列出）。
  List<PluginDescriptor> get hiddenPlugins => [
        for (final id in _added)
          if (!_shown.contains(id))
            if (_byId(id) case final plugin?) plugin,
      ];

  /// 还没添加的插件（管理页的「可添加」）。
  List<PluginDescriptor> get addablePlugins => [
        for (final plugin in catalog)
          if (!_added.contains(plugin.id)) plugin,
      ];

  bool isAdded(String id) => _added.contains(id);
  bool isShown(String id) => _shown.contains(id);

  /// 按目录查插件描述（管理页渲染用；目录可注入，不能查全局表）。
  PluginDescriptor? descriptorOf(String id) => _byId(id);

  Future<void> load() async {
    final preferences = await SharedPreferences.getInstance();
    _preferences = preferences;
    _added.clear();
    _shown.clear();
    final raw = preferences.getString(_key);
    var migrated = false;
    if (raw != null) {
      try {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        final added = data['added'];
        final shown = data['shown'];
        String normalizeId(String id) {
          if (id == 'ai_reminders' && _byId('reminders') != null) {
            migrated = true;
            return 'reminders';
          }
          return id;
        }
        if (added is List) {
          for (final value in added) {
            if (value is String) {
              final id = normalizeId(value);
              if (_byId(id) != null && !_added.contains(id)) {
                _added.add(id);
              }
            }
          }
        }
        if (shown is List) {
          for (final value in shown) {
            if (value is String) {
              final id = normalizeId(value);
              if (_added.contains(id)) _shown.add(id);
            }
          }
        }
      } catch (_) {
        // 损坏的配置按「没装插件」处理，不影响启动。
        _added.clear();
        _shown.clear();
      }
    }
    _loaded = true;
    if (migrated) await _save();
    notifyListeners();
  }

  /// 把内置入口补进列表（电脑端升级后网盘/远控不该突然消失）。
  Future<void> ensureAdded(List<String> ids) async {
    var changed = false;
    for (final id in ids) {
      if (_byId(id) == null || _added.contains(id)) continue;
      _added.add(id);
      _shown.add(id);
      changed = true;
    }
    if (!changed) return;
    await _save();
    notifyListeners();
  }

  /// 添加插件：默认显示在首页 / 左栏。
  Future<void> add(String id) async {
    if (_byId(id) == null || _added.contains(id)) return;
    _added.add(id);
    _shown.add(id);
    await _save();
    notifyListeners();
  }

  /// 移除（隐藏）插件：只是不再出现在首页 / 左栏，插件数据保留。
  Future<void> remove(String id) async {
    if (!_added.remove(id)) return;
    _shown.remove(id);
    await _save();
    notifyListeners();
  }

  /// 显示 / 隐藏：隐藏后仍留在已添加列表里，随时可以再显示。
  Future<void> setShown(String id, bool shown) async {
    if (!_added.contains(id)) return;
    if (shown) {
      if (!_shown.add(id)) return;
    } else {
      if (!_shown.remove(id)) return;
    }
    await _save();
    notifyListeners();
  }

  /// 排序：把第 [from] 个已添加插件移到第 [to] 个。
  Future<void> reorder(int from, int to) async {
    if (from == to ||
        from < 0 ||
        to < 0 ||
        from >= _added.length ||
        to >= _added.length) {
      return;
    }
    _added.insert(to, _added.removeAt(from));
    await _save();
    notifyListeners();
  }

  Future<void> _save() async {
    if (!_loaded) return;
    await _preferences?.setString(
      _key,
      jsonEncode({'added': _added, 'shown': _shown.toList()}),
    );
  }
}
