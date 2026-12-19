import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/plugin_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 多插件目录：验证排序 / 隐藏 / 持久化不依赖「只有课表一个」。
const _catalog = [
  PluginDescriptor(id: 'schedule', name: '课表'),
  PluginDescriptor(id: 'notes', name: '笔记'),
  PluginDescriptor(id: 'timer', name: '计时'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认目录包含课表与待办，并自动迁移旧版 ai_reminders', () async {
    expect(availablePlugins.map((p) => p.id).toList(),
        ['schedule', 'reminders', 'downloads', 'remote']);
    expect(pluginById('schedule')?.name, '课表');
    expect(pluginById('reminders')?.name, '待办');
    expect(pluginById('downloads')?.name, '网盘下载');
    expect(pluginById('remote')?.name, '远程桌面');
    expect(pluginById('unknown'), isNull);
    final registry = PluginRegistry();
    expect(registry.catalog.map((p) => p.id).toList(),
        ['schedule', 'reminders', 'downloads', 'remote']);
    expect(registry.addedIds, isEmpty);
    expect(registry.visiblePlugins, isEmpty);
    expect(registry.hiddenPlugins, isEmpty);
    registry.dispose();

    SharedPreferences.setMockInitialValues({
      'local_file_drop.plugins.v1': jsonEncode({
        'added': ['ai_reminders', 'schedule'],
        'shown': ['ai_reminders'],
      }),
    });
    final migrated = PluginRegistry();
    await migrated.load();
    expect(migrated.addedIds, ['reminders', 'schedule']);
    expect(migrated.isShown('reminders'), isTrue);
    expect(migrated.isShown('schedule'), isFalse);
    // 电脑端内置入口由 AppState 在 Windows 上补，注册表本身不偷偷加。
    await migrated.ensureAdded(const ['downloads', 'remote']);
    expect(migrated.isShown('downloads'), isTrue);
    expect(migrated.isShown('remote'), isTrue);
    migrated.dispose();
  });

  test('添加的插件默认显示；排序与隐藏写入后重启仍保留', () async {
    SharedPreferences.setMockInitialValues({});
    final first = PluginRegistry(catalog: _catalog);
    await first.load();
    expect(first.addedIds, isEmpty);
    for (final id in ['schedule', 'notes', 'timer']) {
      await first.add(id);
    }
    expect(first.addedIds, ['schedule', 'notes', 'timer']);
    // 新添加的默认显示。
    expect(first.visiblePlugins.map((p) => p.id).toList(),
        ['schedule', 'notes', 'timer']);
    // 排序：把最后一个移到最前。
    await first.reorder(2, 0);
    expect(first.addedIds, ['timer', 'schedule', 'notes']);
    // 排序后可见列表跟着用户顺序走，不是写死的前两个。
    expect(first.visiblePlugins.map((p) => p.id).toList(),
        ['timer', 'schedule', 'notes']);
    // 隐藏课表：仍在已添加列表里，只是不在可见列表。
    await first.setShown('schedule', false);
    expect(first.visiblePlugins.map((p) => p.id).toList(), ['timer', 'notes']);
    expect(first.hiddenPlugins.map((p) => p.id).toList(), ['schedule']);
    expect(first.isAdded('schedule'), isTrue);
    expect(first.isShown('schedule'), isFalse);
    first.dispose();

    // 「重启」：同一份持久化存储上新建实例。
    final restarted = PluginRegistry(catalog: _catalog);
    await restarted.load();
    expect(restarted.addedIds, ['timer', 'schedule', 'notes']);
    expect(
        restarted.visiblePlugins.map((p) => p.id).toList(), ['timer', 'notes']);
    expect(restarted.hiddenPlugins.map((p) => p.id).toList(), ['schedule']);
    // 重新显示回到原来的排序位置。
    await restarted.setShown('schedule', true);
    expect(restarted.visiblePlugins.map((p) => p.id).toList(),
        ['timer', 'schedule', 'notes']);
    restarted.dispose();
  });

  test('移除只作用于入口列表，重新添加恢复默认显示', () async {
    SharedPreferences.setMockInitialValues({});
    final registry = PluginRegistry(catalog: _catalog);
    await registry.load();
    await registry.add('timer');
    await registry.add('schedule');
    await registry.setShown('timer', false);
    await registry.remove('timer');
    expect(registry.addedIds, ['schedule']);
    expect(registry.isAdded('timer'), isFalse);
    expect(
        registry.addablePlugins.map((p) => p.id).toList(), ['notes', 'timer']);
    await registry.add('timer');
    expect(registry.addedIds, ['schedule', 'timer']);
    expect(registry.isShown('timer'), isTrue);
    registry.dispose();

    final reloaded = PluginRegistry(catalog: _catalog);
    await reloaded.load();
    expect(reloaded.addedIds, ['schedule', 'timer']);
    expect(reloaded.visiblePlugins.map((p) => p.id).toList(),
        ['schedule', 'timer']);
    reloaded.dispose();
  });

  test('越界排序与未知插件是空操作，损坏数据回到空状态', () async {
    SharedPreferences.setMockInitialValues({});
    final registry = PluginRegistry(catalog: _catalog);
    await registry.load();
    await registry.add('schedule');
    await registry.add('notes');
    await registry.reorder(0, 9);
    await registry.reorder(-1, 0);
    await registry.reorder(0, 0);
    expect(registry.addedIds, ['schedule', 'notes']);
    await registry.add('not-a-plugin');
    expect(registry.addedIds, ['schedule', 'notes']);
    registry.dispose();

    SharedPreferences.setMockInitialValues({
      'local_file_drop.plugins.v1': '{not json',
    });
    final corrupted = PluginRegistry(catalog: _catalog);
    await corrupted.load();
    expect(corrupted.addedIds, isEmpty);
    expect(corrupted.visiblePlugins, isEmpty);
    corrupted.dispose();
  });

  test('持久化只存稳定 id，未知 id 不复活', () async {
    SharedPreferences.setMockInitialValues({
      'local_file_drop.plugins.v1': jsonEncode({
        'added': ['schedule', 'ghost'],
        'shown': ['schedule', 'ghost'],
      }),
    });
    final registry = PluginRegistry(catalog: _catalog);
    await registry.load();
    expect(registry.addedIds, ['schedule']);
    expect(registry.visiblePlugins.map((p) => p.id).toList(), ['schedule']);
    registry.dispose();
  });
}
