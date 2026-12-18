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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AnyConfigStore 预设 11 项、地址校验并自动迁移旧配置', () async {
    expect(anyProviderPresets.length, 11);
    expect(isAllowedAiEndpoint('https://api.deepseek.com/v1'), isTrue);
    expect(isAllowedAiEndpoint('http://localhost:11434/v1'), isTrue);
    expect(isAllowedAiEndpoint('http://192.168.1.5:1234/v1'), isTrue);
    expect(isAllowedAiEndpoint('http://example.com/v1'), isFalse);
    expect(
      normalizeAnyBaseUrl('https://api.openai.com/v1/chat/completions/'),
      'https://api.openai.com/v1',
    );

    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      'ai_reminders.config.v1': jsonEncode([
        'https://example.invalid/v1/chat/completions',
        'gpt-4o-mini',
        'sk-legacy',
      ]),
    });
    final store = AnyConfigStore();
    await store.load();
    expect(store.providers.single.models, ['gpt-4o-mini']);
    expect(store.providers.single.baseUrl, 'https://example.invalid/v1');
    expect(store.providers.single.apiKey, 'sk-legacy');
    expect(store.assistantName, 'Any');
    store.dispose();
  });

  test('AnyMemoryStore 写入准入拒绝猜测、BM25 命中中文、撤销与局域网合并', () async {
    final dirA = await Directory.systemTemp.createTemp('any_mem_a_');
    final dirB = await Directory.systemTemp.createTemp('any_mem_b_');
    addTearDown(() => dirA.delete(recursive: true));
    addTearDown(() => dirB.delete(recursive: true));

    var t = DateTime(2026, 12, 19, 8);
    DateTime tick() => t = t.add(const Duration(seconds: 1));

    final a = AnyMemoryStore(localDeviceId: 'pc', directory: dirA, now: tick);
    await a.load();
    expect(() => a.add('我猜他喜欢咖啡', source: 'guess'),
        throwsA(isA<MemoryAdmissionException>()));
    final e1 = await a.add('河南工业大学教务系统使用正方新版 V-9.0', source: 'user_said');
    await a.add('周日晚上八点自动展开下周课表', source: 'user_correction');

    final hits = a.search('正方新版');
    expect(hits.first.id, e1.id);
    expect(await File('${dirA.path}/CORE.md').exists(), isTrue);

    await a.remove(e1.id);
    expect(a.activeEntries.length, 1);
    await a.undoDelete();
    expect(a.activeEntries.length, 2);

    final b = AnyMemoryStore(localDeviceId: 'phone', directory: dirB, now: tick);
    await b.load();
    await b.merge(a.payload());
    expect(b.activeEntries.length, 2);
    a.dispose();
    b.dispose();
  });

  test('AnySessionStore 助理单会话不可删，工作模式自动招呼语与检索', () async {
    SharedPreferences.setMockInitialValues({});
    final store = AnySessionStore();
    await store.load();
    expect(store.assistantSession.isAssistant, isTrue);
    await store.deleteSession(AnySessionStore.assistantId);
    expect(store.sessionById(AnySessionStore.assistantId), isNotNull);

    final work = await store.createWorkSession(now: DateTime(2026, 12, 19, 9));
    expect(work.messages.single.content, contains('早上好'));
    await store.renameSession(work.id, '复习计划');
    expect(store.searchWorkSessions('复习').single.id, work.id);
    await store.deleteSession(work.id);
    expect(store.workSessions, isEmpty);
    store.dispose();
  });

  test('AnyHarness 多轮工具调用：未配置搜索显式告警、拒绝猜测写记忆、发送生成确认卡',
      () async {
    final memDir = await Directory.systemTemp.createTemp('any_harness_mem_');
    final todoDir = await Directory.systemTemp.createTemp('any_harness_todo_');
    addTearDown(() => memDir.delete(recursive: true));
    addTearDown(() => todoDir.delete(recursive: true));
    final now = DateTime(2026, 12, 19, 10);
    final mem = AnyMemoryStore(
      localDeviceId: 'pc',
      directory: memDir,
      now: () => now,
    );
    await mem.load();
    final todos = WindowsReminders(
      directory: todoDir,
      now: () => now,
      alert: (_) async {},
    );
    addTearDown(todos.stop);
    var sent = '';
    final ctx = AnyToolContext(
      reminderStore: todos,
      memoryStore: mem,
      searchConfig: const AnySearchConfig(),
      now: () => now,
      sendToPeer: (peer, text) async {
        sent = '$peer:$text';
        return 'ok';
      },
    );
    var callNo = 0;
    final harness = AnyHarness(
      completion: (p, m, req, {onDelta}) async {
        callNo++;
        if (callNo == 1) {
          return {
            'role': 'assistant',
            'content': '',
            'tool_calls': [
              {
                'id': '1',
                'type': 'function',
                'function': {
                  'name': 'web_search',
                  'arguments': jsonEncode({'query': '最新消息'}),
                },
              },
              {
                'id': '2',
                'type': 'function',
                'function': {
                  'name': 'memory_write',
                  'arguments':
                      jsonEncode({'text': '猜测内容', 'source': 'guess'}),
                },
              },
              {
                'id': '3',
                'type': 'function',
                'function': {
                  'name': 'send_to_peer',
                  'arguments':
                      jsonEncode({'peer': '手机', 'text': '晚上好'}),
                },
              },
            ],
          };
        }
        return {'role': 'assistant', 'content': '已处理。'};
      },
    );
    const provider = AnyProvider(
      id: 'p1',
      presetId: 'openai',
      name: 'Mock',
      baseUrl: 'https://example.invalid/v1',
      apiKey: 'k',
      models: ['m'],
    );
    final res = await harness.runTurn(
      provider: provider,
      modelId: 'm',
      assistantName: 'Any',
      workMode: false,
      history: const [],
      userText: '帮我查并发送',
      ctx: ctx,
    );
    expect(res.evidence.any((e) => e.label.contains('未联网核验')), isTrue);
    expect(mem.activeEntries, isEmpty);
    expect(sent, isEmpty);
    expect(res.pendingActions.single.toolName, 'send_to_peer');
    expect(res.content, isNot(contains('未执行操作')));

    await harness.executePendingAction(res.pendingActions.single, ctx);
    expect(sent, '手机:晚上好');
    mem.dispose();
  });

  test('AnyHarness 待办改/完成/删除与记忆检索端到端', () async {
    final memDir = await Directory.systemTemp.createTemp('any_tool_mem_');
    final todoDir = await Directory.systemTemp.createTemp('any_tool_todo_');
    addTearDown(() => memDir.delete(recursive: true));
    addTearDown(() => todoDir.delete(recursive: true));
    final now = DateTime(2026, 12, 19, 10);
    final mem = AnyMemoryStore(
      localDeviceId: 'pc',
      directory: memDir,
      now: () => now,
    );
    await mem.load();
    await mem.add('我习惯晚上八点去图书馆学习');
    final todos = WindowsReminders(
      directory: todoDir,
      now: () => now,
      alert: (_) async {},
    );
    addTearDown(todos.stop);
    await todos.create(Reminder('交实验报告', now.add(const Duration(hours: 2))));

    final ctx = AnyToolContext(
      reminderStore: todos,
      memoryStore: mem,
      searchConfig: const AnySearchConfig(),
      now: () => now,
    );
    const provider = AnyProvider(
      id: 'p1',
      presetId: 'openai',
      name: 'Mock',
      baseUrl: 'https://example.invalid/v1',
      apiKey: 'k',
      models: ['m'],
    );

    Future<AnyTurnResult> run(String tool, Map<String, dynamic> args) async {
      var step = 0;
      final harness = AnyHarness(
        completion: (p, m, req, {onDelta}) async {
          step++;
          if (step == 1) {
            return {
              'role': 'assistant',
              'content': '',
              'tool_calls': [
                {
                  'id': 'call-1',
                  'type': 'function',
                  'function': {'name': tool, 'arguments': jsonEncode(args)},
                }
              ],
            };
          }
          return {'role': 'assistant', 'content': '好的。'};
        },
      );
      return harness.runTurn(
        provider: provider,
        modelId: 'm',
        assistantName: 'Any',
        workMode: false,
        history: const [],
        userText: '帮我处理一下',
        ctx: ctx,
      );
    }

    final updated = await run('todo_update', {
      'match': '交实验报告',
      'title': '交周报',
    });
    expect(updated.evidence.single.label, contains('已更新待办'));
    expect((await todos.pending()).single.title, '交周报');

    final completed = await run('todo_complete', {'match': '交周报'});
    expect(completed.evidence.single.label, contains('已完成待办'));
    expect((await todos.pending()).single.done, isTrue);

    final removed = await run('todo_delete', {'match': '交周报'});
    expect(removed.evidence.single.label, contains('已删除待办'));
    expect(await todos.pending(), isEmpty);

    final found = await run('memory_search', {'query': '图书馆学习'});
    expect(found.evidence.single.label, contains('记忆'));
    expect(found.evidence.single.detail, contains('图书馆'));

    final missing = await run('todo_delete', {'match': '不存在的待办'});
    expect(missing.evidence.single.label, contains('未找到待办'));
    mem.dispose();
  });
}
