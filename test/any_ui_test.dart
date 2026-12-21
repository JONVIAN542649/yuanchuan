// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_file_drop/services/any_session_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/ai_assistant_page.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('切换 12 次后手动展开思考不回弹，技能支持键盘选择', (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final app = AppState();
    addTearDown(app.dispose);
    await app.anyConfig.load();
    await app.anySessions.load();
    await app.draftStore.load();
    await app.anySessions.appendMessage(
        AnySessionStore.assistantId,
        AnyChatMessage(
            id: 'answer',
            role: 'assistant',
            content: '完成',
            thought: '核对要点',
            thoughtMs: 1200,
            timestamp: DateTime.now()));
    await tester.pumpWidget(MaterialApp(home: AiAssistantPage(appState: app)));
    await tester.pumpAndSettle();
    for (var i = 0; i < 12; i++) {
      await tester.tap(find.byTooltip(i.isEven ? '切到工作模式' : '切到助手模式'));
      await tester.pump(const Duration(milliseconds: 30));
    }
    await tester.pumpAndSettle();
    expect(app.anyConfig.workMode, false);
    await tester.tap(find.text('思考过程 · 1.2s'));
    await tester.pumpAndSettle();
    await app.anyConfig.setAssistantName('小传');
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('核对要点'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '/pd');
    await tester.pump();
    expect(find.text('/pdf'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '/pdf ');
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('Any 顶栏：模式胶囊在右上角设置左侧；工作模式左上角才出现对话列表与新建对话', (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final app = AppState();
    addTearDown(app.dispose);
    await app.anyConfig.load();
    await app.anySessions.load();
    await app.draftStore.load();
    await tester.pumpWidget(MaterialApp(home: AiAssistantPage(appState: app)));
    await tester.pumpAndSettle();

    expect(find.byTooltip('工作对话列表'), findsNothing);
    expect(find.byTooltip('新建对话'), findsNothing);
    final pill = tester.getTopLeft(find.byTooltip('切到工作模式'));
    final settings = tester.getTopLeft(find.byTooltip('Any 设置'));
    expect(pill.dx, greaterThan(400));
    expect(settings.dx, greaterThan(pill.dx));

    // 点一下直接切到工作模式，不再弹菜单。
    await tester.tap(find.byTooltip('切到工作模式'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('切到助手模式'), findsOneWidget);
    expect(find.textContaining('这次要处理什么'), findsOneWidget);
    expect(find.byTooltip('复制'), findsNothing);

    expect(find.byTooltip('工作对话列表'), findsOneWidget);
    expect(find.byTooltip('新建对话'), findsOneWidget);
    final openX = tester.getTopLeft(find.byTooltip('工作对话列表')).dx;
    await tester.tap(find.byTooltip('工作对话列表'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byTooltip('工作对话列表')).dx, lessThan(openX));
    expect(app.anySessions.expanded, false);
    await tester.tap(find.byTooltip('工作对话列表'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(app.anySessions.expanded, true);
    expect(app.anySessions.workSessions, hasLength(1));

    await tester.tap(find.byTooltip('新建对话'));
    await tester.pumpAndSettle();
    expect(app.anySessions.workSessions, hasLength(2));
  });

  testWidgets('Any 输入框：多行文本移动光标后，外部重建不会把光标甩到最后一行', (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final app = AppState();
    addTearDown(app.dispose);
    await app.anyConfig.load();
    await app.anySessions.load();
    await app.draftStore.load();
    await tester.pumpWidget(MaterialApp(home: AiAssistantPage(appState: app)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '第一行\n第二行\n第三行');
    await tester.pump();
    final field = tester.widget<TextField>(find.byType(TextField));
    final controller = field.controller!;
    controller.selection = const TextSelection.collapsed(offset: 2);
    await tester.pump();
    // 外部重建（改名触发 config 通知）
    await app.anyConfig.setAssistantName('小传');
    await tester.pump();
    expect(controller.selection.baseOffset, 2);

    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: '第一A行\n第二行\n第三行',
      selection: TextSelection.collapsed(offset: 3),
    ));
    await tester.pump();
    await app.anyConfig.setAssistantName('Any2');
    await tester.pump();
    expect(controller.text, '第一A行\n第二行\n第三行');
    expect(controller.selection.baseOffset, 3);
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pumpAndSettle();
  });
}
