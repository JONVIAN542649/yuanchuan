import 'any_memory.dart';

enum MemoryTier { l0Zero, l1ShortTerm, l2LongTerm }

class MemoryRouteDecision {
  const MemoryRouteDecision(this.tier, this.dotPreempted, this.forcedTool,
      this.recalledEntries, this.museSuggestionDirective, this.reason);
  final MemoryTier tier;
  final bool dotPreempted;
  final String? forcedTool;
  final List<MemoryHit> recalledEntries;
  final String museSuggestionDirective;
  final String reason;
  int get historyLimit => switch (tier) {
        MemoryTier.l0Zero => 2,
        MemoryTier.l1ShortTerm => 6,
        MemoryTier.l2LongTerm => 16
      };
  String get directive => dotPreempted && forcedTool == null
      ? '未配置搜索 API，必须明确告知用户未配置搜索、未联网核验，严禁臆造事实或来源。'
      : forcedTool == null
          ? ''
          : '优先执行明确指令，先调用 $forcedTool，依据工具结果回答。';
  String get formattedMemory => recalledEntries
      .map((h) =>
          '- [${h.entry.source} · ${h.entry.updatedAt.toLocal().toString().substring(0, 16)} · 置信 ${h.confidence.toStringAsFixed(2)}] ${h.entry.text}')
      .join('\n');
}

String buildMuseDirective(MemoryTier tier, {bool hasOpenPlan = false}) =>
    tier == MemoryTier.l2LongTerm || hasOpenPlan
        ? '先完整回答本题。仅确有帮助时在末尾另起一行，以“可选建议：”给出最多 1 条简短、可忽略的建议，不展开、不催促。'
        : '';

String limitMuseSuggestions(String reply) {
  final markers = RegExp(
          r'^[ \t]*(?:[-*•] |\d+[.、] )?(?:\*\*)?(?:可选建议|小建议|主动建议|Muse 建议|建议)[ \t]*\d*[：:]',
          multiLine: true)
      .allMatches(reply);
  final extra = markers.skip(1).firstOrNull;
  return extra == null ? reply : reply.substring(0, extra.start).trimRight();
}

class AnyMemoryRouter {
  static final _greeting = RegExp(
      r'^(你好呀?|您好|嗨|哈喽|早上好|早安|晚安|谢谢|再见|hi|hello|在吗)[呀啊！!？?。]*$',
      caseSensitive: false);
  static final _transform = RegExp(r'^(请|帮我|请帮我)?(翻译|润色|把.+译成|把.+翻译|translate)',
      caseSensitive: false);

  static MemoryRouteDecision route(String userText,
      {required AnyMemoryStore memoryStore,
      bool searchConfigured = false,
      DateTime? now,
      String? todoTool,
      bool hasOpenPlan = false}) {
    final t = userText.replaceAll(RegExp(r'\s+'), '');
    bool matches(String pattern) =>
        RegExp(pattern, caseSensitive: false).hasMatch(t);
    final greeting = _greeting.hasMatch(t);
    final transform = _transform.hasMatch(t);
    final personal = matches(
        '我的|我之前|我上次|曾经|之前做|过去的项目|上次做|我平时|我喜欢|我习惯|我偏好|记得|记住|回忆|偏好|习惯|课表|课程|考试|成绩|待办|计划|规划|安排|原传|之前的|上次的|以前的|项目进度|提醒我');
    final follow = matches('继续|上面那个|上一个|展开说说|改短点|再说说|然后呢|刚才|上一条|详细点|接着说');
    final skip = greeting || (transform && !personal) || (!personal && follow);
    final hits =
        skip ? <MemoryHit>[] : memoryStore.searchWithScores(userText, now: now);
    final tier = personal || (hits.firstOrNull?.confidence ?? 0) >= 0.8
        ? MemoryTier.l2LongTerm
        : follow && !transform
            ? MemoryTier.l1ShortTerm
            : MemoryTier.l0Zero;
    String? tool;
    var web = false;
    if (!transform && !matches('不要|不用|别查|别搜|无需|禁止|别联网')) {
      if (matches('联网搜|联网查|上网查|搜索网页')) {
        web = true;
      } else if (matches('(查|看|列出|显示).*(课表|课程|有什么课)')) {
        tool = 'schedule_query';
      } else if (matches('(查|看|列出|显示).*考试')) {
        tool = 'exam_query';
      } else if (matches('(查|看|列出|显示).*待办')) {
        tool = 'todo_list';
      } else if (todoTool != null ||
          matches(r'^(请|帮我|请帮我)?(创建|新建|添加)(一个|一条)?待办')) {
        if (!matches('吗|？|[?]|别|不想')) tool = todoTool ?? 'todo_create';
      } else {
        web = matches('联网|搜一下|搜一搜|搜索|查一下|查一查|核实|核验|最新|实时资讯');
      }
    }
    if (web && searchConfigured) tool = 'web_search';
    return MemoryRouteDecision(
        tier,
        web || tool != null,
        tool,
        tier == MemoryTier.l2LongTerm ? hits : const [],
        buildMuseDirective(tier,
            hasOpenPlan: hasOpenPlan && !greeting && !transform),
        web
            ? '外部核验'
            : tool ??
                (personal
                    ? '个人线索'
                    : tier == MemoryTier.l2LongTerm
                        ? '高置信匹配'
                        : follow
                            ? '短期追问'
                            : '通用请求'));
  }
}
