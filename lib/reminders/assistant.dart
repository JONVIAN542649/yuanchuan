import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'store.dart';

class AiConfig {
  AiConfig(this.endpoint, this.model, this.key);
  final String endpoint, model, key;
  static const _storage = FlutterSecureStorage();
  static const _name = 'ai_reminders.config.v1';

  bool get valid {
    final uri = Uri.tryParse(endpoint);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment &&
        !uri.hasQuery &&
        model.trim().isNotEmpty &&
        key.trim().isNotEmpty &&
        !key.contains(RegExp(r'\s'));
  }

  static Future<AiConfig?> load() async {
    final raw = await _storage.read(key: _name);
    if (raw == null) return null;
    final data = jsonDecode(raw) as List;
    return AiConfig(data[0], data[1], data[2]);
  }

  Future<void> save() async {
    if (!valid) throw const FormatException();
    await _storage.write(key: _name, value: jsonEncode([endpoint, model, key]));
  }

  static Future<void> clear() => _storage.delete(key: _name);
}

typedef Completion = Future<Map> Function(AiConfig config, Map request);

Future<Map> complete(AiConfig config, Map request) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  Future<Map> send() async {
    final post = await client.postUrl(Uri.parse(config.endpoint));
    post.followRedirects = false;
    post.headers.contentType = ContentType.json;
    post.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${config.key}');
    post.add(utf8.encode(jsonEncode(request)));
    final response = await post.close();
    if (response.statusCode != 200) throw const HttpException('AI');
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 512 * 1024) {
        throw const FormatException();
      }
      bytes.addAll(chunk);
    }
    final choice = jsonDecode(utf8.decode(bytes))['choices'].single;
    if (!['stop', 'tool_calls'].contains(choice['finish_reason'])) {
      throw const FormatException();
    }
    return choice['message'] as Map;
  }

  try {
    return await send().timeout(const Duration(seconds: 40));
  } finally {
    client.close(force: true);
  }
}

const _tool = {
  'type': 'function',
  'function': {
    'name': 'create_reminder',
    'description': '为用户明确要求的事项创建一次性提醒。时间已经由客户端核实。',
    'parameters': {
      'type': 'object',
      'additionalProperties': false,
      'properties': {
        'title': {'type': 'string', 'description': '逐字沿用指定事项'}
      },
      'required': ['title']
    }
  }
};

// Intentionally narrow grammar. Never infer AM/PM or accept a date supplied by the model.
final _clock = RegExp(
    r'^(今天|明天|后天|(?:下|本)?周[一二三四五六日天])(早上|上午|下午|晚上|中午)?(\d{1,2})(?:[:：](\d{2})|点(?:(半)|(\d{1,2})分?)?)$');
DateTime? resolveTime(String raw, DateTime now) {
  final match = _clock.firstMatch(raw);
  if (match == null) return null;
  final day = match[1]!;
  final period = match[2];
  var hour = int.parse(match[3]!);
  final minute = match[5] != null ? 30 : int.parse(match[4] ?? match[6] ?? '0');
  if (minute > 59 || hour > 23) return null;
  if (period == null) {
    if (hour >= 1 && hour <= 12 && match[4] == null) return null;
  } else {
    if (hour < 1 || hour > 12) return null;
    if (period == '中午') {
      if (hour != 12) return null;
    } else if (hour == 12) {
      return null;
    } else if (period == '下午' || period == '晚上') {
      hour += 12;
    }
  }
  var offset = ['今天', '明天', '后天'].indexOf(day);
  if (offset < 0) {
    offset = '一二三四五六日'.indexOf(day.replaceAll('天', '日').split('').last) +
        1 -
        now.weekday;
    if (day.startsWith('下')) offset += 7;
    if (day.startsWith('周') && offset < 0) offset += 7;
  }
  DateTime date(int days) =>
      DateTime(now.year, now.month, now.day + days, hour, minute);
  var at = date(offset);
  if (day.startsWith('周') && !at.isAfter(now)) at = date(offset + 7);
  return at.isAfter(now) && at.hour == hour && at.minute == minute ? at : null;
}

class ReminderAssistant {
  ReminderAssistant(
      {required this.create,
      this.completion = complete,
      this.now = DateTime.now});
  final Future<void> Function(Reminder) create;
  final Completion completion;
  final DateTime Function() now;
  ({String title, String day})? _pending;
  final _history = <Map<String, String>>[];

  Future<String> reply(String input, AiConfig? config) async {
    if (config == null || !config.valid) return '尚未配置 AI。请在右上角设置服务、模型和密钥。';
    final text = input.trim();
    final compact =
        text.replaceAll(RegExp(r'\s+'), '').replaceFirst(RegExp(r'[。！!]$'), '');
    final previous = _pending;
    _pending = null;
    final command = RegExp(
            r'^(?:请|请帮我|帮我)?([今天明后下本周一二三四五六日早上中午晚点分半0-9:：]*)(?:提醒我|创建提醒|添加提醒|添加待办|创建待办)(.+)$')
        .firstMatch(compact);
    final followUp =
        _clock.hasMatch(compact) ? compact : (previous?.day ?? '') + compact;
    Reminder? item;
    if (command != null || (previous != null && _clock.hasMatch(followUp))) {
      var when = command?[1] ?? followUp;
      var title = command?[2] ?? previous!.title;
      if (when.isEmpty) {
        final prefix = RegExp(
                r'^((?:今天|明天|后天|(?:本|下)?周[一二三四五六日天])(?:早上|上午|下午|晚上|中午)?\d{1,2}(?:[:：]\d{2}|点(?:半|\d{1,2}分?)?))(.+)$')
            .firstMatch(title);
        if (prefix != null) {
          when = prefix[1]!;
          title = prefix[2]!;
        }
      }
      // Keep spaces inside the task even though time parsing ignores spaces.
      if (command != null) {
        final original = text.replaceFirst(RegExp(r'[。！!]$'), '').trimRight();
        final chars = RegExp(r'\S').allMatches(original).toList();
        title = original.substring(chars[chars.length - title.length].start);
      }
      if (title.length > 120 ||
          RegExp(r'[\x00-\x1f?？吗么呢或，,。；;“”「」]|不要|取消|如果|每天|每周|(?:周[一二三四五六日天]|明天|后天|今天)|\d+[:：点]')
              .hasMatch(title.replaceAll(' ', ''))) {
        return '未创建。请一次说一个明确的时间和事项，例如「周五晚上 8 点提醒我交实验报告」。';
      }
      final at = resolveTime(when, now());
      if (at == null) {
        final day =
            RegExp(r'^(今天|明天|后天|(?:下|本)?周[一二三四五六日天])').firstMatch(when)?[1];
        _pending = (title: title, day: day ?? '');
        return '要在何时提醒你「$title」？请说明哪天和几点，例如「${day ?? '明天'}晚上 8 点」。';
      }
      item = Reminder(title, at);
    } else if (compact.contains('提醒') || compact.contains('待办')) {
      return '未创建。需要提醒的话，请说明日期、具体时间和事项，例如「周五晚上 8 点提醒我交实验报告」。';
    }

    final user = {'role': 'user', 'content': text};
    Map answer;
    try {
      answer = await completion(config, {
        'model': config.model,
        'messages': [
          {
            'role': 'system',
            'content': item == null
                ? '你是原传 AI，可对话，没有执行操作的权限。不得声称已执行操作。'
                : '仅在用户明确要求创建提醒时调用 create_reminder，禁止其他操作。'
          },
          if (item == null) ..._history,
          user,
          if (item != null)
            {
              'role': 'user',
              'content':
                  '本地解析时间 ${item.time}，事项「${item.title}」。如符合意图，请调用工具，逐字使用该事项。'
            }
        ],
        if (item != null) 'tools': [_tool],
      });
      final calls = answer['tool_calls'];
      if (item == null) {
        if (calls != null) return '没有执行任何操作。';
        final content = (answer['content'] as String).trim();
        if (content.isEmpty) throw const FormatException();
        _history.addAll([
          user,
          {'role': 'assistant', 'content': content}
        ]);
        if (_history.length > 8) _history.removeRange(0, 2);
        return 'AI 回复（未执行操作）\n$content';
      }
      if (calls is! List ||
          calls.length != 1 ||
          calls.single['type'] != 'function') {
        return 'AI 未确认创建请求，未写入提醒。';
      }
      final function = calls.single['function'];
      if (function['name'] != 'create_reminder') return '已拒绝未授权操作。';
      final args = jsonDecode(function['arguments']);
      if (args is! Map || args.length != 1 || args['title'] != item.title) {
        return '事项不一致，未创建提醒。';
      }
    } catch (_) {
      return 'AI 请求失败或返回格式异常，请检查服务配置和网络。未创建提醒。';
    }
    if (!item.at.isAfter(now())) return '时间已过，请重新指定。';
    try {
      await create(item);
      return '已创建提醒 · ${item.time}\n${item.title}';
    } catch (error) {
      if (error is PlatformException && error.code == 'disabled') {
        return '未创建，请先在系统设置中允许原传的待办通知。';
      }
      return '保存或调度失败，请检查待办列表和通知权限。';
    }
  }
}
