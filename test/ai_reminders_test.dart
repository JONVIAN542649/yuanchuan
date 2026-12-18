import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/reminders/assistant.dart';
import 'package:local_file_drop/reminders/store.dart';

void main() {
  final config =
      AiConfig('https://example.invalid/chat/completions', 'test', 'fake');
  const example = '周五晚上 8 点提醒我交实验报告';
  final now = DateTime(2026, 12, 17, 11);
  Map response({String name = 'create_reminder', String title = '交实验报告'}) => {
        'tool_calls': [
          {
            'type': 'function',
            'function': {
              'name': name,
              'arguments': jsonEncode({'title': title})
            }
          }
        ]
      };
  final saved = <Reminder>[];
  ReminderAssistant assistant(
          {Completion? model, Future<void> Function(Reminder)? create}) =>
      ReminderAssistant(
          now: () => now,
          create: create ?? (item) async => saved.add(item),
          completion: model ?? (_, __) async => response());
  setUp(saved.clear);
  test('仅允许可信传输，不复用其他地址的凭据', () {
    for (final url in [
      'http://example.invalid',
      'https://u@example.invalid',
      'https://example.invalid/?key=abc'
    ]) {
      expect(AiConfig(url, 'test', 'fake').valid, isFalse);
    }
    expect(config.valid, isTrue);
  });
  test('周五解析为本机下一次周五；跨周和无效时间', () async {
    expect(await assistant().reply(example, config), contains('已创建'));
    expect(saved.single.at, DateTime(2026, 12, 18, 20));
    expect(resolveTime('周五晚上8点', DateTime(2026, 12, 18, 21)),
        DateTime(2026, 12, 25, 20));
    expect(resolveTime('今天8点', now), isNull);
    expect(resolveTime('明天25:00', now), isNull);
    expect(resolveTime('明天20:65', now), isNull);
    expect(resolveTime('明天晚上8点半', now), DateTime(2026, 12, 18, 20, 30));
  });
  test('时间歧义先追问，补充后才创建', () async {
    final a = assistant();
    expect(await a.reply('周五8点提醒我交实验报告', config), contains('何时'));
    expect(saved, isEmpty);
    await a.reply('晚上8点', config);
    expect(saved.single.title, '交实验报告');
  });
  test('无凭据、无明确动作、拒绝或引用均不能写入', () async {
    final a = assistant(model: (_, req) async {
      expect(req.containsKey('tools'), isFalse);
      return response();
    });
    expect(await a.reply(example, null), contains('尚未配置'));
    for (final text in [
      '你好',
      '我想交实验报告',
      '不要$example',
      '「$example」是什么意思',
      '周五晚上8点提醒我交实验报告吗？',
      '提醒我交实验报告',
      '算了',
      '明天晚上8点'
    ]) {
      await a.reply(text, config);
    }
    expect(saved, isEmpty);
  });
  test('越权、篡改、重复、纯文本假成功不能写入', () async {
    for (final result in [
      response(name: 'send_message'),
      response(title: '其他事项'),
      {
        'tool_calls': [...response()['tool_calls'], ...response()['tool_calls']]
      },
      {'content': '已创建'}
    ]) {
      expect(
          await assistant(model: (_, __) async => result)
              .reply(example, config),
          isNot(contains('已创建')));
    }
    expect(saved, isEmpty);
  });
  test('服务、存储、调度、权限失败均不报成功', () async {
    for (final a in [
      assistant(model: (_, __) async => throw const HttpException('offline')),
      for (final e in [
        FileSystemException(),
        StateError('alarm'),
        PlatformException(code: 'disabled')
      ])
        assistant(create: (_) async => throw e)
    ]) {
      expect(await a.reply(example, config), isNot(contains('已创建')));
    }
  });
  test('Windows 独立目录持久化、重启后补发、确认前不重复', () async {
    final directory = await Directory.systemTemp.createTemp('reminders');
    addTearDown(() => directory.delete(recursive: true));
    final first = WindowsReminders(
        directory: directory,
        now: () => now,
        alert: (_) async => fail('too early'));
    addTearDown(first.stop);
    await first.create(Reminder('交实验报告', now.add(const Duration(minutes: 1))));
    first.stop();
    final gate = Completer<void>();
    final alerts = <String>[];
    final second = WindowsReminders(
        directory: directory,
        now: () => now.add(const Duration(hours: 1)),
        alert: (body) async {
          alerts.add(body);
          await gate.future;
        });
    expect((await second.pending()).single.title, '交实验报告');
    await second.scan();
    await second.scan();
    expect(alerts.single, contains('交实验报告'));
    gate.complete();
    for (var i = 0; i < 20 && (await second.pending()).isNotEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(await second.pending(), isEmpty);
  });
}
