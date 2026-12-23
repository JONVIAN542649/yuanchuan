import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/reminders/store.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'package:local_file_drop/services/any_memory.dart';
import 'package:local_file_drop/services/any_sandbox.dart';
import 'package:local_file_drop/services/any_security.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _psBase64(String script) {
  final bytes = <int>[];
  for (final unit in script.codeUnits) {
    bytes.add(unit & 0xff);
    bytes.add((unit >> 8) & 0xff);
  }
  return base64Encode(bytes);
}

String _psQuote(String value) => "'${value.replaceAll("'", "''")}'";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AnySecurity.destructiveReason 绕过封堵', () {
    String? check(String cmd, {String tool = 'pc_run_command'}) =>
        AnySecurity.destructiveReason(tool, {
          if (tool == 'code_sandbox_run') 'code': cmd else 'command': cmd,
        });

    test('PowerShell Base64 编码命令（UTF-16LE）递归解码识别', () {
      final b64 = _psBase64(r'Remove-Item C:\important -Force');
      for (final flag in ['-enc', '-EncodedCommand', '-ENC']) {
        final reason = check('powershell.exe $flag $b64');
        expect(reason, isNotNull, reason: flag);
        expect(reason, contains('Remove-Item'));
      }
      for (final flag in ['-e', '-en']) {
        final reason = check('powershell.exe -NoProfile $flag "$b64"');
        expect(reason, isNotNull, reason: flag);
      }
      expect(check('powershell.exe -enc $b64', tool: 'code_sandbox_run'),
          isNotNull);

      // 无尾部 = padding 与嵌套编码也能识别。
      expect(check('powershell.exe -enc ${b64.replaceAll('=', '')}'), isNotNull);
      final nested = _psBase64('powershell.exe -enc $b64');
      expect(check('powershell -enc $nested'), isNotNull);

      // 编码的非删除命令不误伤。
      final listB64 = _psBase64(r'Get-ChildItem C:\work');
      expect(check('powershell.exe -enc $listB64'), isNull);
      // 损坏的 Base64 不抛异常、不崩溃。
      expect(check('powershell.exe -enc "AAA!!!invalid"'), isNull);
    });

    test('遗漏删除命令与 API 覆盖', () {
      for (final cmd in [
        'python -c "import os; os.rmdir(\'d\')"',
        'python -c "import os; os.removedirs(\'a/b\')"',
        'rimraf dist',
        'rimraf.cmd dist',
        'rimraf.exe build',
        "Path('x').unlink()",
        "Path('x').rmdir()",
        "p.unlink(missing_ok=True)",
        "dir_path.rmdir()",
        "fs.rmdirSync('d')",
      ]) {
        expect(check(cmd), isNotNull, reason: cmd);
        expect(
            AnySecurity.destructiveReason(
                'code_sandbox_run', {'code': cmd}),
            isNotNull,
            reason: cmd);
      }
    });

    test('引号与 + 拼接、反引号拆词归一化', () {
      for (final cmd in [
        'powershell -Command "& (\'R\'+\'emove-\'+\'Item\') foo"',
        'powershell -Command "& (\'r\' + \'m\') foo"',
        'powershell -Command "& (\'d\' + "e" + \'l\') foo"',
        r'powershell -Command "R`emove-Item foo"',
        'powershell -Command "& (\'Rem\' + \'ove-Item\') foo"',
      ]) {
        expect(check(cmd), isNotNull, reason: cmd);
      }
    });

    test('正常命令不误伤', () {
      for (final cmd in [
        'Get-ChildItem .',
        'dir',
        'python -c "print(1+1)"',
        'node -e "console.log(1+1)"',
        'node -e "consolelog1234567890abcdef"',
        'powershell -enc ${_psBase64('Get-Date')}',
      ]) {
        expect(check(cmd), isNull, reason: cmd);
      }
    });
  });

  group('code_sandbox_run 完全访问本机直跑与删/卸闸门', () {
    test('确认摘要包含具体红线原因并截断超长参数', () async {
      final env = _makeEnv();
      addTearDown(env.dispose);
      final policy = AnyConfigStore()..access = '完全访问';
      final h = AnyHarness(
        policy: policy,
        desktopTools: true,
        autoExecute: false,
        completion: defaultAnyCompletion,
      );
      final longPadding = 'A' * 3000;
      final code = '$longPadding; Remove-Item -LiteralPath "never.txt"';
      final turn = await _runSandboxTurn(
        harness: h,
        args: {'language': 'powershell', 'code': code},
        ctx: env.ctx,
      );
      final pending = turn.pendingActions.single;
      expect(pending.status, 'pending');
      expect(pending.summary, startsWith(AnySecurity.warning));
      expect(pending.summary, contains('检测到删除或卸载指令 Remove-Item'));
      expect(pending.summary, contains('code_sandbox_run'));
      expect(pending.summary.length, lessThan(800));
      expect(pending.summary, contains('…'));
    }, skip: !Platform.isWindows);

    test('完全访问下 PowerShell 本机直跑可跨出工作目录且不脱沙箱语义', () async {
      final env = _makeEnv();
      addTearDown(env.dispose);
      final probe = File(
          '${env.temp.path}${Platform.pathSeparator}outside_probe.txt');
      probe.writeAsStringSync('PARENT_FILE_OK');
      final wrote = File(
          '${env.temp.path}${Platform.pathSeparator}wrote_from_parent.txt');

      final policy = AnyConfigStore()..access = '完全访问';
      final h = AnyHarness(
        policy: policy,
        desktopTools: true,
        autoExecute: false,
        completion: defaultAnyCompletion,
      );
      final code = [
        r"Write-Output ('READ=' + (Get-Content -LiteralPath '..\outside_probe.txt' -Raw).Trim())",
        r"Set-Content -LiteralPath '..\wrote_from_parent.txt' -Value 'WROTE_OK' -Encoding ascii",
        r'Set-Location ..',
        r"Write-Output ('AFTER_CD=' + (Get-Location).Path)",
        r"Write-Output 'sk-1234567890abcdefghijklmnop'",
      ].join('; ');

      final result = await h.runRegistered(
        'code_sandbox_run',
        {'language': 'powershell', 'code': code, 'timeoutSec': 30},
        env.ctx,
      );
      expect(result, contains('[local_direct]'));
      expect(result, contains('退出码 0'));
      expect(result, contains('READ=PARENT_FILE_OK'));
      expect(wrote.existsSync(), isTrue);
      expect(wrote.readAsStringSync().trim(), 'WROTE_OK');
      expect(result, isNot(contains('sk-1234567890abcdefghijklmnop')));
      expect(result, contains('[REDACTED_SECRET]'));
    }, skip: !Platform.isWindows, timeout: const Timeout(Duration(seconds: 60)));

    test('完全访问下本机直跑沿用超时终止', () async {
      final env = _makeEnv();
      addTearDown(env.dispose);
      final policy = AnyConfigStore()..access = '完全访问';
      final h = AnyHarness(
        policy: policy,
        desktopTools: true,
        autoExecute: false,
        completion: defaultAnyCompletion,
      );
      final result = await h.runRegistered(
        'code_sandbox_run',
        {
          'language': 'powershell',
          'code': 'Start-Sleep -Seconds 15',
          'timeoutSec': 2,
        },
        env.ctx,
      );
      expect(result, contains('[local_direct]'));
      expect(result, contains('已超时终止'));
    }, skip: !Platform.isWindows, timeout: const Timeout(Duration(seconds: 60)));

    test('部分访问、始终询问与空 policy 不进入本机直跑', () async {
      final env = _makeEnv();
      addTearDown(env.dispose);
      final benignArgs = {
        'language': 'powershell',
        'code': r"Set-Content -LiteralPath '..\blocked_mode_proof.txt' -Value 'ran'",
      };
      final proofFile = File(
          '${env.temp.path}${Platform.pathSeparator}blocked_mode_proof.txt');

      for (final mode in ['部分访问', '始终询问']) {
        final policy = AnyConfigStore()..access = mode;
        final h = AnyHarness(
          policy: policy,
          desktopTools: true,
          autoExecute: true,
          completion: defaultAnyCompletion,
        );
        final turn = await _runSandboxTurn(
          harness: h,
          args: benignArgs,
          ctx: env.ctx,
        );
        expect(turn.pendingActions, hasLength(1), reason: mode);
        expect(turn.pendingActions.single.toolName, 'code_sandbox_run');
        expect(proofFile.existsSync(), isFalse, reason: mode);
      }

      // policy == null 且 autoExecute 为 true 时虽能进入执行层，也必须走原沙箱而非本机直跑。
      final noPolicyHarness = AnyHarness(
        policy: null,
        desktopTools: true,
        autoExecute: true,
        completion: defaultAnyCompletion,
      );
      final docker = await AnyCodeSandbox.isDockerAvailable();
      if (!docker) {
        final sandboxResult = await noPolicyHarness.runRegistered(
          'code_sandbox_run',
          {'language': 'powershell', 'code': "Write-Output 'sandbox-ok'", 'timeoutSec': 30},
          env.ctx,
        );
        expect(sandboxResult, isNot(contains('[local_direct]')));
        expect(sandboxResult, contains(RegExp(r'^\[(job_object|restricted_process)\]')));

        // 部分访问下即便用户批准执行，也仍走原沙箱后端。
        final partial = AnyConfigStore()..access = '部分访问';
        final partialHarness = AnyHarness(
          policy: partial,
          desktopTools: true,
          autoExecute: true,
          completion: defaultAnyCompletion,
        );
        final partialApproved = await partialHarness.runRegistered(
          'code_sandbox_run',
          {'language': 'powershell', 'code': "Write-Output 'sandbox-partial'", 'timeoutSec': 30},
          env.ctx,
          approved: true,
        );
        expect(partialApproved, isNot(contains('[local_direct]')));
        expect(partialApproved,
            contains(RegExp(r'^\[(job_object|restricted_process)\]')));
      }
    }, skip: !Platform.isWindows, timeout: const Timeout(Duration(seconds: 120)));

    test('完全访问下含删除命令或绕过写法的 code_sandbox_run 一律先确认且不执行', () async {
      final env = _makeEnv();
      addTearDown(env.dispose);
      final policy = AnyConfigStore()..access = '完全访问';
      final h = AnyHarness(
        policy: policy,
        desktopTools: true,
        autoExecute: true,
        completion: defaultAnyCompletion,
      );

      var index = 0;
      final codes = <String Function(String side, String marker)>[
        (side, marker) =>
            'Set-Content -LiteralPath ${_psQuote(side)} -Value ran; Remove-Item -LiteralPath ${_psQuote(marker)} -Force',
        (side, marker) =>
            'Set-Content -LiteralPath ${_psQuote(side)} -Value ran; & (\'R\'+\'emove-\'+\'Item\') -LiteralPath ${_psQuote(marker)} -Force',
        (_, marker) =>
            'powershell.exe -NoProfile -enc ${_psBase64('Remove-Item -LiteralPath ${_psQuote(marker)} -Force')}',
      ];

      for (final build in codes) {
        index++;
        final marker = File(
            '${env.temp.path}${Platform.pathSeparator}marker_$index.txt')
          ..writeAsStringSync('KEEP_ME');
        final side = File(
            '${env.temp.path}${Platform.pathSeparator}side_effect_$index.txt');
        final code = build(side.path, marker.path);
        final args = {'language': 'powershell', 'code': code};

        // 直接注册执行：未批准时抛 StateError，且进程根本没有启动。
        await expectLater(
          h.runRegistered('code_sandbox_run', args, env.ctx),
          throwsStateError,
        );
        expect(marker.existsSync(), isTrue);
        expect(side.existsSync(), isFalse);

        // Agent 轮次：进入 pendingActions 等待确认，不执行删除也不产生前置副作用。
        final turn = await _runSandboxTurn(harness: h, args: args, ctx: env.ctx);
        expect(turn.pendingActions, hasLength(1));
        final pending = turn.pendingActions.single;
        expect(pending.status, 'pending');
        expect(pending.destructive, isTrue);
        expect(pending.summary, contains(AnySecurity.warning));
        expect(pending.summary, contains('检测到删除或卸载指令'));
        expect(pending.summary, contains('Remove-Item'));
        expect(turn.content, contains('确认'));
        expect(marker.existsSync(), isTrue);
        expect(side.existsSync(), isFalse);
      }
    }, skip: !Platform.isWindows);
  });
}

class _TestEnv {
  _TestEnv(this.temp, this.workspace, this.ctx, this.todos, this.memory);

  final Directory temp;
  final Directory workspace;
  final AnyToolContext ctx;
  final WindowsReminders todos;
  final AnyMemoryStore memory;

  Future<void> dispose() async {
    memory.dispose();
    todos.stop();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  }
}

_TestEnv _makeEnv() {
  final temp = Directory.systemTemp.createTempSync('yc-hardlock-');
  final workspace =
      Directory('${temp.path}${Platform.pathSeparator}ws')..createSync();
  final todos = WindowsReminders(directory: workspace, alert: (_) async {});
  final memory =
      AnyMemoryStore(localDeviceId: 'test', directory: workspace, now: DateTime.now);
  final ctx = AnyToolContext(
    reminderStore: todos,
    memoryStore: memory,
    searchConfig: const AnySearchConfig(),
    workspaceDir: workspace.path,
  );
  return _TestEnv(temp, workspace, ctx, todos, memory);
}

Future<AnyTurnResult> _runSandboxTurn({
  required AnyHarness harness,
  required Map<String, dynamic> args,
  required AnyToolContext ctx,
}) async {
  // 重新包装一个只触发一次 code_sandbox_run 的 completion，复用 harness 的策略字段。
  final h = AnyHarness(
    trustedDirs: harness.trustedDirs,
    policy: harness.policy,
    cancellation: harness.cancellation,
    autoExecute: harness.autoExecute,
    desktopTools: harness.desktopTools,
    directEdits: harness.directEdits,
    completion: () {
      var called = false;
      return (provider, model, request, {onDelta}) async {
        if (called) return {'role': 'assistant', 'content': '已处理'};
        called = true;
        return {
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'call_sb_hardlock',
              'type': 'function',
              'function': {
                'name': 'code_sandbox_run',
                'arguments': jsonEncode(args),
              },
            },
          ],
        };
      };
    }(),
  );
  return h.runTurn(
    provider: const AnyProvider(
      id: 'test',
      presetId: 'openai',
      name: 'test',
      baseUrl: 'https://example.invalid',
      apiKey: 'mock',
      models: ['m'],
    ),
    modelId: 'm',
    assistantName: 'Any',
    workMode: true,
    history: const [],
    userText: '执行代码',
    ctx: ctx,
  );
}
