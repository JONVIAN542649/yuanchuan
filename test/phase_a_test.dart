import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/reminders/store.dart';
import 'package:local_file_drop/services/draft_store.dart';
import 'package:local_file_drop/services/sound_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('DraftStore 支持写入、重启恢复与发送后清除', () async {
    SharedPreferences.setMockInitialValues({});
    final store = DraftStore();
    await store.load();
    store.write('peer:pc-1', '你好草稿');
    store.write('any:assistant', '帮我查课表');
    await store.flush();
    store.dispose();

    final reloaded = DraftStore();
    await reloaded.load();
    expect(reloaded.read('peer:pc-1'), '你好草稿');
    expect(reloaded.read('any:assistant'), '帮我查课表');
    reloaded.clear('peer:pc-1');
    await reloaded.flush();
    reloaded.dispose();

    final afterClear = DraftStore();
    await afterClear.load();
    expect(afterClear.read('peer:pc-1'), isEmpty);
    expect(afterClear.read('any:assistant'), '帮我查课表');
    afterClear.dispose();
  });

  test('通知音效归一化与 Android 8+ 独立渠道映射', () {
    expect(normalizeSoundId(null), 'dew');
    expect(normalizeSoundId('unknown'), 'dew');
    expect(normalizeSoundId('chime'), 'chime');
    expect(androidMessageChannelId('breeze'), 'msg_v2_breeze');
    expect(androidMessageChannelId('bad'), 'msg_v2_dew');
    expect(androidTodoChannelId('mute'), 'todo_v2_mute');
    expect(notificationSoundLabel('tap'), '轻叩');
  });

  test('WindowsReminders 支持编辑、勾选完成（跳过弹窗）与删除', () async {
    final dir = await Directory.systemTemp.createTemp('todo_crud_');
    addTearDown(() => dir.delete(recursive: true));
    final now = DateTime(2026, 12, 19, 10);
    final alerts = <String>[];
    final store = WindowsReminders(
      directory: dir,
      now: () => now,
      alert: (body) async => alerts.add(body),
    );
    addTearDown(store.stop);

    await store.create(Reminder('写周报', now.add(const Duration(minutes: 30))));
    final initial = (await store.pending()).single;
    expect(initial.id, isNotNull);
    expect(initial.done, isFalse);

    await store.update(
      initial,
      initial.copyWith(title: '交周报', at: now.add(const Duration(minutes: 10))),
    );
    final updated = (await store.pending()).single;
    expect(updated.title, '交周报');
    expect(updated.id, initial.id);

    await store.setDone(updated, true);
    final doneItem = (await store.pending()).single;
    expect(doneItem.done, isTrue);

    final lateStore = WindowsReminders(
      directory: dir,
      now: () => now.add(const Duration(hours: 2)),
      alert: (body) async => alerts.add(body),
    );
    addTearDown(lateStore.stop);
    await lateStore.scan();
    expect(alerts, isEmpty);

    await lateStore.delete(doneItem);
    expect(await lateStore.pending(), isEmpty);
  });
}
