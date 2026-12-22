import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/any_memory.dart';
import 'package:local_file_drop/services/any_memory_router.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'package:local_file_drop/services/any_session_store.dart';
import 'package:local_file_drop/reminders/store.dart';

class _Todos extends Fake implements ReminderStore {
  @override
  Future<List<Reminder>> pending() async => [Reminder('不可注入', DateTime(2027))];
}

void main() {
  late AnyMemoryStore store;
  final now = DateTime(2026, 12, 22, 10, 5);
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('m3_');
    addTearDown(() => dir.delete(recursive: true));
    var clock = now.subtract(const Duration(days: 180));
    store =
        AnyMemoryStore(localDeviceId: 'test', directory: dir, now: () => clock);
    await store.load();
    await store.add('原传项目使用蓝色');
    clock = now;
    await store.add('原传项目使用绿色');
  });
  MemoryRouteDecision route(String text, {bool web = false}) =>
      AnyMemoryRouter.route(text, memoryStore: store, searchConfigured: web);
  test('L0/L1 exclude long-term context', () {
    for (final t in ['你好', '翻译这句话', '润色文章', '写 Python 代码', '1+2', '地球有多大']) {
      expect(route(t).historyLimit, 2);
      expect(route(t).recalledEntries, isEmpty);
    }
    for (final t in ['继续', '上面那个', '展开说说', '改短点']) {
      expect(route(t).historyLimit, 6);
      expect(route(t).recalledEntries, isEmpty);
    }
  });
  test('L2 freshness, confidence and source', () {
    final r = route('我的原传项目');
    expect(r.historyLimit, 16);
    expect(r.formattedMemory,
        contains(RegExp(r'\[user_said · 2026-12-22 10:05 · 置信 0\.\d{2}\]')));
    final hits = store.searchWithScores('原传', now: now);
    expect(hits.first.score, hits.last.score);
    expect(hits.first.confidence, greaterThan(hits.last.confidence));
    expect(hits.first.confidence, inInclusiveRange(0, 1));
    expect(store.search(''), hasLength(2));
    expect(store.searchWithScores(''), isEmpty);
    expect(route('我之前说过什么').tier, MemoryTier.l2LongTerm);
  });
  test('High confidence BM25 and Top-K', () async {
    await store.add('星河数据管理系统');
    expect(route('星河数据管理系统').tier, MemoryTier.l2LongTerm);
    for (var i = 0; i < 8; i++) {
      await store.add('原传项目记录$i');
    }
    expect(route('原传项目').recalledEntries, hasLength(6));
    expect(
        AnyMemoryRouter.route('你好', memoryStore: store, hasOpenPlan: true)
            .museSuggestionDirective,
        isEmpty);
  });
  test('Dot tools and Muse limits', () {
    expect(route('联网搜一下最新资讯', web: true).forcedTool, 'web_search');
    final offline = route('核实这个事实');
    expect(offline.dotPreempted, isTrue);
    expect(offline.forcedTool, isNull);
    expect(offline.directive, contains('严禁臆造'));
    expect(offline.directive, contains('未配置搜索'));
    expect(route('查课表').forcedTool, 'schedule_query');
    expect(route('查待办').forcedTool, 'todo_list');
    expect(route('创建待办').forcedTool, 'todo_create');
    expect(route('不要联网搜').dotPreempted, isFalse);
    expect(route('你好').museSuggestionDirective, isEmpty);
    expect(route('我的安排').museSuggestionDirective, contains('最多 1 条'));
    expect(limitMuseSuggestions('正文\n可选建议：甲\n可选建议：乙'), '正文\n可选建议：甲');
  });
  test('L1 checks for an open todo without disclosing it', () async {
    final harness = AnyHarness(completion: (p, m, req, {onDelta}) async {
      final prompt = req['messages'].first['content'];
      expect(prompt, contains('最多 1 条'));
      expect(prompt, isNot(contains('不可注入')));
      return {'role': 'assistant', 'content': '好'};
    });
    await harness.runTurn(
        provider: const AnyProvider(
            id: 'a', presetId: 'a', name: 'a', baseUrl: 'https://example.org'),
        modelId: 'm',
        assistantName: 'any',
        workMode: false,
        history: [],
        userText: '展开说说',
        ctx: AnyToolContext(
            memoryStore: store,
            reminderStore: _Todos(),
            searchConfig: const AnySearchConfig()));
  });
  test('Harness passes tool_choice and gates history', () async {
    final harness = AnyHarness(completion: (p, m, req, {onDelta}) async {
      expect(req['tool_choice']['function']['name'], 'web_search');
      final messages = req['messages'] as List;
      expect(messages.length, 4);
      expect(messages.first['content'], isNot(contains('使用绿色')));
      expect(messages.first['content'], contains('quick_replies'));
      expect(messages.first['content'], isNot(contains('最多 1 条')));
      expect(messages.first['content'], isNot(contains('不可注入')));
      return {'role': 'assistant', 'content': '答复'};
    });
    await harness.runTurn(
        provider: const AnyProvider(
            id: 'a', presetId: 'a', name: 'a', baseUrl: 'https://example.org'),
        modelId: 'm',
        assistantName: 'any',
        workMode: false,
        history: [
          for (var i = 0; i < 20; i++)
            AnyChatMessage(
                id: '$i', role: 'user', content: 'test', timestamp: now)
        ],
        userText: '联网搜索最新资讯',
        ctx: AnyToolContext(
            memoryStore: store,
            reminderStore: _Todos(),
            searchConfig: const AnySearchConfig(provider: 'builtin')));
  });
}
