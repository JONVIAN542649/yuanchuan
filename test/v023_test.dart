import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/edu_import.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/models/schedule_models.dart';

void main() {
  test('V9 第17周按整周七列核对，排除其它周、合并同课连节', () {
    expect(parseWeeks('5-7周(单),8周'), [5, 7, 8]);
    expect(parseWeeks('1-7周,9-16周'),
        [1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15, 16]);
    final periods = ScheduleStore.defaultPeriods;
    expect(periods[2], (625, 670));
    final week =
        defaultDisplayWeek(DateTime(2026, 12, 21), DateTime(2026, 8, 31), 20);
    expect(week, 17);
    final rows = [
      for (final day in [1, 2, 3, 4, 5, 6, 7])
        {
          'name': '非本周',
          'weekday': day,
          'start': 1170,
          'end': 1270,
          'zcd': '1-7周,9-16周'
        },
      for (final item in [
        (3, 3, '马克思主义基本原理', '文科组团110'),
        (4, 3, '马克思主义基本原理', '莲4教140'),
        (5, 1, '大学物理 A（二）', '莲4教112'),
        (5, 5, '匹克球', '莲花操场')
      ])
        for (final period in [item.$2 - 1, item.$2])
          {
            'name': item.$3,
            'room': item.$4,
            'weekday': item.$1,
            'start': periods[period].$1,
            'end': periods[period].$2,
            'zcd': '15-19周(单)'
          }
    ];
    final bundle = parseScheduleJson(jsonEncode({'courses': rows}));
    final cells = coursesForWeek(bundle.courses, week, periods);
    expect(cells.map((c) => (c.weekday, c.start, c.end)),
        [(3, 625, 720), (4, 625, 720), (5, 510, 605), (5, 870, 965)]);
    expect(cells.map((c) => c.room), ['文科组团110', '莲4教140', '莲4教112', '莲花操场']);
  });
  test('SSE 处理跨包思考块，供应商拒绝推理参数时移除并只重试一次', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final efforts = <String?>[];
    server.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join());
      efforts.add(body['reasoning_effort']);
      final r = req.response;
      if (efforts.length == 1) {
        r.statusCode = 400;
        r.write('unsupported reasoning_effort');
      } else {
        r.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        for (final delta in [
          {'reasoning_content': 'A'},
          {'content': '<thi'},
          {'content': 'nk>B</th'},
          {'content': 'ink>正文'}
        ]) {
          final chunk = jsonEncode({
            'choices': [
              {'delta': delta}
            ]
          });
          r.write('data: $chunk\n\n');
        }
      }
      await r.close();
    });
    final thought = StringBuffer(), visible = StringBuffer();
    final res = await defaultAnyCompletion(
        AnyProvider(
            id: 'sample',
            presetId: 'custom',
            name: '模拟',
            baseUrl: 'http://127.0.0.1:${server.port}/v1'),
        'model',
        {'reasoning_effort': 'minimal'},
        onDelta: visible.write,
        cancellation: AnyCancellation()..onThought = thought.write);
    expect(efforts, ['minimal', null]);
    expect(visible.toString(), '正文');
    expect(thought.toString(), 'AB');
    expect(res['content'], '正文');
  });
}
