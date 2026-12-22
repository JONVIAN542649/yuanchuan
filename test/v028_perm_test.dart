import 'dart:io';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:local_file_drop/pages/ai_assistant_page.dart';
import 'package:local_file_drop/reminders/store.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'package:local_file_drop/services/any_memory.dart';
import 'package:local_file_drop/services/any_security.dart';
import 'package:local_file_drop/services/any_session_store.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  const root = r'C:\Work';
  const outside = r'C:\Work2\app.exe';
  for (final mode in ['完全访问', '部分访问', '始终询问']) {
    test('$mode 文件、命令和删除确认', () {
      final cfg = AnyConfigStore()
        ..access = mode
        ..trustedDirs.add(r'D:\Safe');
      cfg.rules['删除文件'] = true;
      final full = mode == '完全访问', local = mode != '始终询问';
      bool allow(String name, Map<String, dynamic> args) =>
          cfg.permits(name, args, workspaceDir: root);
      bool command(String cmd) => allow('pc_run_command', {'command': cmd});
      for (final tool in [
        'file_list',
        'file_read',
        'file_search',
        'file_write'
      ]) {
        for (final path in [
          r'c:\WORK\a.txt',
          'a.txt',
          'd:/safe/b.txt',
          outside
        ]) {
          expect(allow(tool, {'path': path}),
              tool == 'file_write' && path == outside ? full : local,
              reason: '$tool $path');
        }
      }
      expect(command(r'Set-Content C:\Work\a.txt hello'), local);
      expect(command(r'Set-Content C:\Work2\a.txt hello'), full);
      expect(command(r'Start-Process "D:\safe\app.exe"'), local);
      for (final verb in [
        'Start-Process',
        'explorer',
        'Invoke-Item',
        'ii',
        'cmd /c start'
      ]) {
        expect(command('$verb "$outside"'), full);
      }
      for (final tool in ['gui_action', 'code_sandbox_run', 'phone_rpc']) {
        expect(allow(tool, {}), full);
      }
      expect(allow('gui_inspect', {}), local);
      for (final cmd in [
        'rm -rf a',
        'del a',
        'erase a',
        'rd a',
        'rmdir a',
        'ri a',
        'unlink a',
        'Remove-Item a',
        'Remove-ItemProperty a',
        'Clear-Content a',
        'msiexec /x {abc}',
        'msiexec.exe /uninstall a',
        'winget uninstall app',
        'choco uninstall x',
        'scoop uninstall x',
        'pip uninstall x',
        'npm uninstall x',
        'Remove-AppxPackage x',
        'Uninstall-Package x',
        'wmic product call uninstall',
        'reg delete x',
        'sc delete x',
        'schtasks /delete /tn a',
        'File.delete(x)',
        'Directory.delete(x)',
        'shutil.rmtree(x)',
        'os.remove(x)',
        'os.unlink(x)',
        'fs.rmSync(x)',
        'format D:',
        'Get-Date; Remove-Item a',
        'echo ok && cmd /c del a',
        'echo ok || rm a',
        'ls | powershell -c "Remove-Item a"'
      ]) {
        expect(command(cmd), isFalse, reason: cmd);
        expect(
            AnySecurity.destructiveReason('pc_run_command', {'command': cmd}),
            isNotNull,
            reason: cmd);
      }
      for (final name in [
        'todo_delete',
        'todo_clear_batch',
        'memory_clear_batch',
        'file_delete',
        'schedule_edit',
        'mcp__fs__delete_file',
        'mcp__data__edit'
      ]) {
        expect(allow(name, {'action': 'delete'}), false, reason: name);
      }
    });
  }
  test('Windows 路径边界', () {
    for (final path in [
      outside,
      r'..\outside',
      r'C:\Work\..\outside',
      r'C:relative',
      r'\outside'
    ]) {
      expect(AnySecurity.isPathWithinSandbox(path, root, []), false,
          reason: path);
    }
  });
  test('真实文件路径校验、搜索和单次批准', () async {
    final temp = Directory.systemTemp.createTempSync('m7-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final dir = temp.createTempSync('work');
    final other = temp.createTempSync('outside');
    final file = File('${other.path}/note.txt');
    final todos = WindowsReminders(
        directory: dir, now: DateTime.now, alert: (_) async {});
    addTearDown(todos.stop);
    final memory = AnyMemoryStore(
        localDeviceId: 'test', directory: dir, now: DateTime.now);
    addTearDown(memory.dispose);
    final ctx = AnyToolContext(
        reminderStore: todos,
        memoryStore: memory,
        searchConfig: const AnySearchConfig(),
        workspaceDir: dir.path);
    final policy = AnyConfigStore();
    final h = AnyHarness(
        policy: policy,
        desktopTools: true,
        directEdits: true,
        autoExecute: true,
        completion: defaultAnyCompletion);
    final args = {'path': file.path, 'content': 'needle'};
    final card = AnyPendingAction(
        id: '1', toolName: 'file_write', args: args, summary: 'write');
    expect(card.destructive, false);
    expect(card.dangerReason, isNull);
    const delete = AnyPendingAction(
        id: '2', toolName: 'todo_delete', args: {}, summary: '');
    expect(delete.destructive, true);
    await expectLater(
        h.runRegistered('file_write', args, ctx), throwsStateError);
    expect(file.existsSync(), false);
    await h.executeApprovedAction(card, ctx);
    expect(file.readAsStringSync(), 'needle');
    expect(
        await h.runRegistered(
            'file_search', {'query': 'needle', 'path': other.path}, ctx),
        contains('note.txt'));
    expect(await h.runRegistered('file_read', args, ctx), contains('needle'));
    await expectLater(
        h.runRegistered('file_write', args, ctx), throwsStateError);
    policy.access = '始终询问';
    await expectLater(
        h.runRegistered('file_read', args, ctx), throwsStateError);
    expect(await h.runRegistered('file_read', args, ctx, approved: true),
        contains('needle'));
    policy.access = '完全访问';
    expect(await h.runRegistered('file_write', args, ctx), contains('已写入'));
    var first = true;
    final turn = await AnyHarness(
      desktopTools: true,
      policy: policy,
      directEdits: true,
      autoExecute: true,
      completion: (provider, model, request, {onDelta}) async {
        if (!first) return {'role': 'assistant', 'content': '等待审批'};
        first = false;
        return {
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'test',
              'type': 'function',
              'function': {
                'name': 'pc_run_command',
                'arguments': '{"command":"Remove-Item -WhatIf sample.txt"}'
              }
            }
          ]
        };
      },
    ).runTurn(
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
      userText: '测试审批',
      ctx: ctx,
    );
    final pending = turn.pendingActions.single;
    expect(pending.summary, contains('[删除/卸载需明确确认]'));
    expect(pending.destructive, isTrue);
    expect(pending.dangerReason, contains('Remove-Item'));
    await expectLater(
        h.runRegistered(
            'pc_run_command', {'command': 'echo ok; rm dummy'}, ctx),
        throwsStateError);
    await expectLater(
        h.executeApprovedAction(
            AnyPendingAction(
                id: '3',
                toolName: 'file_write',
                summary: '',
                args: {...args, 'path': r'..\escape'}),
            ctx),
        throwsFormatException);
  }, skip: !Platform.isWindows);

  testWidgets('Android 工作模式无权限胶囊', (tester) async {
    final app = await _createAppState(workMode: true);
    addTearDown(app.dispose);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: AiAssistantPage(appState: app, desktopLayout: false)));
    await tester.pumpAndSettle();
    expect(find.byTooltip('访问权限'), findsNothing);
    for (final label in ['完全访问', '部分访问', '始终询问']) {
      expect(find.text(label), findsNothing);
    }
  });
}

Future<AppState> _createAppState({
  bool workMode = false,
  AnyCompletionFn? anyCompletion,
}) async {
  final app = AppState(anyCompletion: anyCompletion);
  final identity = await DeviceIdentity.generate('测试电脑');
  app.identityService.identity = identity;
  final scheduleStore = ScheduleStore(localDeviceId: identity.id);
  await scheduleStore.load();
  await app.pluginRegistry.load();
  await app.anyConfig.load();
  await app.anyConfig.setWorkMode(workMode);
  await app.anySessions.load();
  await app.draftStore.load();
  final manager = TransferManager(
    identity: identity,
    gateway: app.gateway,
    deviceStore: app.deviceStore,
    endpointFor: (_) => null,
    authorize: (_) async => false,
    readSchedule: (_) => scheduleStore.payload(),
    applySchedule: (peer, data) => scheduleStore.merge(peer, data),
  );
  final chatStore = ChatStore(transferManager: manager);
  await chatStore.load();
  app.attachTestStores(
    transferManager: manager,
    chatStore: chatStore,
    scheduleStore: scheduleStore,
  );
  return app;
}
