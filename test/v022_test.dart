import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/reminders/store.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'package:local_file_drop/services/any_memory.dart';
import 'package:local_file_drop/services/any_session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/theme/smooth_scroll.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  test('同一课程合并不同周次并单独传递实践注记', () async {
    final a = ScheduleStore(localDeviceId: 'one'),
        b = ScheduleStore(localDeviceId: 'two');
    await a.load();
    await b.load();
    await a.importText(jsonEncode({
      'courses': [
        for (final week in [1, 3])
          {
            'name': '合成课',
            'weekday': 2,
            'start': 510,
            'end': 605,
            'weeks': [week]
          }
      ],
      'practices': ['实践课 第4周']
    }));
    expect(a.thisWeek.single.weeks, [1, 3]);
    expect(await b.merge('one', a.payload()), isTrue);
    expect(b.practices, ['实践课 第4周']);
    expect(b.thisWeek.single.weekday, 2);
  });
  test('节次与课表、考试增删改持久化，歧义和无效输入不覆盖', () async {
    final store = ScheduleStore(localDeviceId: 'local');
    await store.load();
    expect(store.periods.first, (510, 555));
    expect(store.periods.last, (1280, 1325));
    await store.edit({
      'kind': 'periods',
      'action': 'set',
      'periods': [
        [480, 530],
        [540, 600]
      ]
    });
    await expectLater(
        store.setPeriods([(480, 540), (530, 590)]), throwsFormatException);
    await store
        .edit({'kind': 'semester', 'action': 'set', 'date': '2026-08-31'});
    for (final day in [2, 4]) {
      await store.edit({
        'kind': 'course',
        'action': 'add',
        'value': {'name': 'A', 'weekday': day, 'start': 480, 'end': 530}
      });
    }
    await expectLater(
        store.edit({
          'kind': 'course',
          'action': 'delete',
          'match': {'name': 'A'}
        }),
        throwsFormatException);
    await store.edit({
      'kind': 'course',
      'action': 'update',
      'match': {'name': 'A', 'weekday': 4},
      'value': {'room': 'B'}
    });
    await store.edit({
      'kind': 'course',
      'action': 'delete',
      'match': {'weekday': 2}
    });
    await store.edit({
      'kind': 'exam',
      'action': 'add',
      'value': {'course': 'A', 'date': '2026-12-21', 'start': 480, 'end': 530}
    });
    final reloaded = ScheduleStore(localDeviceId: 'local');
    await reloaded.load();
    expect(reloaded.periods.last, (540, 600));
    expect(reloaded.thisWeek.single.room, 'B');
    expect(reloaded.exams.single.course, 'A');
    expect(reloaded.semester!.startMonday, DateTime(2026, 8, 31));
  });
  test('回退保留选中消息前的内容，重启后仍可取回附件', () async {
    final store = AnySessionStore();
    await store.load();
    for (final id in ['1', '2', '3']) {
      await store.appendMessage(
          'assistant',
          AnyChatMessage(
              id: id,
              role: id == '3' ? 'assistant' : 'user',
              content: 'demo',
              timestamp: DateTime.now(),
              originalText: 'draft',
              attachments: const [
                {'name': 'a', 'text': 'abc'}
              ]));
    }
    final copy = AnySessionStore();
    await copy.load();
    expect(copy.assistantSession.messages[1].attachments.single['text'], 'abc');
    await copy.rewind('assistant', '2');
    await store.load();
    expect(store.assistantSession.messages.single.id, '1');
  });
  test('滚轮单次位移不超过视口 18% 和 120 像素', () {
    expect(wheelStep(500, 300), 54);
    expect(wheelStep(-600, 1250), -120);
    expect(wheelStep(3, 120), 3);
  });
  test('Windows 智能体默认确认，开启自动执行后才直接操作', () async {
    final memDir = await Directory.systemTemp.createTemp('any_file_mem_');
    final todoDir = await Directory.systemTemp.createTemp('any_file_todo_');
    final workDir = await Directory.systemTemp.createTemp('any_workspace_');
    addTearDown(() => memDir.delete(recursive: true));
    addTearDown(() => todoDir.delete(recursive: true));
    addTearDown(() => workDir.delete(recursive: true));
    final now = DateTime(2026, 12, 19, 10);
    final mem =
        AnyMemoryStore(localDeviceId: 'pc', directory: memDir, now: () => now);
    await mem.load();
    final todos = WindowsReminders(
        directory: todoDir, now: () => now, alert: (_) async {});
    addTearDown(todos.stop);
    final ctx = AnyToolContext(
      reminderStore: todos,
      memoryStore: mem,
      searchConfig: const AnySearchConfig(),
      now: () => now,
      workspaceDir: workDir.path,
    );
    const provider = AnyProvider(
      id: 'p1',
      presetId: 'openai',
      name: 'Mock',
      baseUrl: 'https://example.invalid/v1',
      apiKey: 'k',
      models: ['m'],
    );
    var automatic = false;
    Future<AnyTurnResult> call(String tool, Map<String, dynamic> args) async {
      var step = 0;
      final harness = AnyHarness(
        desktopTools: true,
        autoExecute: automatic,
        completion: (p, m, req, {onDelta}) async {
          step++;
          if (step == 1) {
            return {
              'role': 'assistant',
              'content': '',
              'tool_calls': [
                {
                  'id': 'c1',
                  'type': 'function',
                  'function': {'name': tool, 'arguments': jsonEncode(args)},
                }
              ],
            };
          }
          return {'role': 'assistant', 'content': '完成'};
        },
      );
      return harness.runTurn(
        provider: provider,
        modelId: 'm',
        assistantName: 'Any',
        workMode: true,
        history: const [],
        userText: '工作',
        ctx: ctx,
      );
    }

    final input = {'path': 'notes.txt', 'content': 'sample'};
    final confirmation = await call('file_write', input);
    final file = File('${workDir.path}/notes.txt');
    expect(file.existsSync(), isFalse);
    expect(confirmation.pendingActions.single.toolName, 'file_write');
    automatic = true;
    final done = await call('file_write', input);
    expect(done.pendingActions, isEmpty);
    expect(file.readAsStringSync(), 'sample');
    expect(
        (await call('file_read', {'path': 'notes.txt'})).evidence.single.detail,
        contains('sample'));
    mem.dispose();
  });
}
