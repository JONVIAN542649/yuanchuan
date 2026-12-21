import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/reminders/store.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'package:local_file_drop/services/any_memory.dart';
import 'package:local_file_drop/services/goose_acp.dart';

void main() {
  test('Goose ACP uses Any provider and MCP with explicit approval', () async {
    final dir = await Directory.systemTemp.createTemp('yc-test-');
    final model = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final exe = '${dir.path}/goose-acp.exe';
    final extracted = await Process.run('tar', [
      '-xf',
      'third_party/goose/goose-acp-x86_64-pc-windows-msvc.zip',
      '-C',
      dir.path
    ]);
    expect(extracted.exitCode, 0);
    final goose = GooseAcp(executable: exe);
    addTearDown(() async {
      await goose.close();
      await model.close(force: true);
      await dir.delete(recursive: true);
    });
    var calls = 0, asks = 0;
    final seen = <String>[];
    model.listen((req) async {
      final data = jsonDecode(await utf8.decoder.bind(req).join());
      final tools = data['tools'] as List? ?? [];
      final interactive = tools.isNotEmpty;
      if (interactive) {
        calls++;
        seen.addAll([for (final tool in tools) tool['function']['name']]);
      }
      final write = interactive && calls == 1;
      final msg = {
        'role': 'assistant',
        'content': write ? '' : '校验通过',
        if (write)
          'tool_calls': [
            {
              'id': 'call_1',
              'type': 'function',
              'function': {
                'name': 'yuanchuan__file_write',
                'arguments':
                    jsonEncode({'path': 'proof.txt', 'content': '单次确认'})
              }
            }
          ]
      };
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'choices': [
          {
            'index': 0,
            'message': msg,
            'finish_reason': write ? 'tool_calls' : 'stop'
          }
        ]
      }));
      await req.response.close();
    });
    final result = await goose.run(
        provider: AnyProvider(
            id: 'fixture',
            presetId: 'custom',
            name: '模拟模型',
            baseUrl: 'http://127.0.0.1:${model.port}/v1',
            apiKey: 'test'),
        model: 'fake-model',
        effort: 'high',
        prompt: '写入 proof.txt',
        context: AnyToolContext(
            reminderStore: reminderStore,
            memoryStore: AnyMemoryStore(localDeviceId: 'local'),
            searchConfig: const AnySearchConfig(),
            workspaceDir: dir.path),
        token: AnyCancellation(),
        ask: (s) async {
          asks++;
          return true;
        },
        auto: false,
        delta: (_) {},
        tool: (_) {});
    expect(seen, contains('yuanchuan__schedule_edit'));
    expect(asks, 1);
    expect(File('${dir.path}/proof.txt').readAsStringSync(), '单次确认');
    expect(result, contains('校验通过'));
  }, skip: !Platform.isWindows, timeout: const Timeout(Duration(seconds: 70)));
}
