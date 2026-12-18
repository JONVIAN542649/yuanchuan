import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/reminders/store.dart';
import 'package:local_file_drop/reminders/time_parser.dart';

void main() {
  final now = DateTime(2026, 12, 17, 11);

  test('周五解析为本机下一次周五；跨周和无效时间', () {
    expect(resolveTime('周五晚上8点', DateTime(2026, 12, 18, 21)),
        DateTime(2026, 12, 25, 20));
    expect(resolveTime('今天8点', now), isNull);
    expect(resolveTime('明天25:00', now), isNull);
    expect(resolveTime('明天20:65', now), isNull);
    expect(resolveTime('明天晚上8点半', now), DateTime(2026, 12, 18, 20, 30));
    expect(resolveTime('周五晚上8点', now), DateTime(2026, 12, 18, 20));
    expect(resolveTime('晚上8点提醒我交实验报告', now), isNull);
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
