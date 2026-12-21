import 'dart:convert';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/work_tools.dart';
import 'package:local_file_drop/services/any_session_store.dart';
import 'package:local_file_drop/pages/work_markdown.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:archive/archive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('部分访问的普通命令和敏感操作分离', () {
    final c = AnyConfigStore();
    expect(c.permits('file_write', {}), true);
    expect(c.permits('pc_run_command', {'command': 'Get-Date'}), true);
    expect(c.permits('pc_run_command', {'command': 'Get-Date; Get-Location'}),
        false);
    expect(c.rules['删除文件'], false);
    c.access = '始终询问';
    expect(c.permits('file_list', {}), false);
  });
  test('技能导入、禁用、思考摘要和 Office 正文', () {
    final c = AnyConfigStore();
    expect(c.skills.length, 16);
    final zip = Archive()
      ..addFile(ArchiveFile.string(
          'example/SKILL.md', '---\nname: demo\n---\nexample guide'))
      ..addFile(ArchiveFile.string('word/document.xml',
          '<w:document xmlns:w="word"><w:p><w:t>原传</w:t></w:p></w:document>'));
    final bytes = ZipEncoder().encode(zip);
    final (id, body) = parseSkill('demo.zip', bytes);
    c.customSkills[id] = body;
    expect(c.expandSkill('/demo test'), contains('example guide'));
    c.disabledSkills.add(id);
    expect(c.expandSkill('/demo test'), '/demo test');
    expect(documentText('docx', bytes), contains('原传'));
    expect(readableThought('分析 ${'A' * 200}'), contains('已省略'));
    expect(
        () => parseSkill('pdf.md', utf8.encode('bad')), throwsFormatException);
  });
  test('工作消息增量合并与回退，不影响助手', () async {
    final a = AnySessionStore(), b = AnySessionStore();
    await a.load();
    await b.load();
    final s = await a.createWorkSession();
    await a.appendMessage(
        s.id,
        AnyChatMessage(
            id: 'a', role: 'user', content: 'A', timestamp: DateTime.now()));
    await b.mergeWork(a.workPayload(s.id), s.id);
    expect(await b.mergeWork(a.workPayload(s.id), s.id), false);
    await b.rewind(s.id, 'a');
    await a.mergeWork(b.workPayload(s.id), s.id);
    expect(a.sessionById(s.id)!.messages, isEmpty);
    expect(
        () => a.mergeWork({
              'sessions': [a.assistantSession.toJson()],
              'deleted': [],
              'rewound': []
            }, s.id),
        throwsFormatException);
  });
  testWidgets('独立代码块，仅复制纯代码', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    final code = 'hello' * 200;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ListView(children: [
      WorkMarkdown('前文\n\x60\x60\x60dart\n$code\n\x60\x60\x60\n后文')
    ]))));
    await tester.tap(find.text('复制'));
    await tester.pump();
    expect(copied, code);
    expect(find.text('已复制'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('复制'), findsOneWidget);
  });
}
