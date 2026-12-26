import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/chat_models.dart';
import 'package:local_file_drop/models/transfer_models.dart';
import 'package:local_file_drop/pages/chat_page.dart';
import 'package:local_file_drop/pages/desktop_shell.dart';
import 'package:local_file_drop/pages/mobile_library.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 任何对 files 的访问都应让测试失败。
class _UnreadableDrop extends Fake implements DropDoneDetails {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppState app;
  late Directory root;
  late List<ChatMessage> messages;
  String? copied;
  int haptics = 0;
  const native = MethodChannel('yuanchuan/native');

  Future<void> mount(WidgetTester t, Widget Function() page,
      {bool mobile = false, bool thumbnail = false}) async {
    debugDefaultTargetPlatformOverride =
        mobile ? TargetPlatform.android : TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await t.binding
        .setSurfaceSize(mobile ? const Size(390, 850) : const Size(1100, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    root = Directory.systemTemp.createTempSync('yc_selection_');
    addTearDown(() => root.deleteSync(recursive: true));
    final image = File('${root.path}/photo.png');
    if (thumbnail) {
      image.writeAsBytesSync(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
      await t.pumpWidget(const MaterialApp(home: SizedBox()));
      await t.runAsync(() => precacheImage(
          ResizeImage(FileImage(image), width: 480),
          t.element(find.byType(ScaffoldMessenger))));
    }
    messages = [
      for (final (i, kind) in [
        ChatKind.text,
        ChatKind.text,
        ChatKind.file,
        ChatKind.file,
        ChatKind.image
      ].indexed)
        ChatMessage(
            id: 'm$i',
            deviceId: 'pc',
            direction: i == 1 ? ChatDirection.send : ChatDirection.receive,
            kind: kind,
            timestamp: DateTime(2026, 1, 1, 10, i),
            status: i == 1 ? ChatStatus.sent : ChatStatus.received,
            note: '收藏$i',
            textContent: i < 2 ? '正文$i' : null,
            fileName: i >= 2 ? '附件$i' : null,
            filePath: kind == ChatKind.file
                ? (File('${root.path}/file$i')..createSync()).path
                : thumbnail && kind == ChatKind.image
                    ? image.path
                    : null),
    ];
    SharedPreferences.setMockInitialValues({
      'local_file_drop.desktop.pane': 'favorites',
      'local_file_drop.fav.folders': <String>['归档'],
      'local_file_drop.chat.pc':
          jsonEncode(messages.map((m) => m.toJson()).toList()),
    });
    copied = null;
    haptics = 0;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      if (call.method == 'HapticFeedback.vibrate') haptics++;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      messenger.setMockMethodCallHandler(native, null);
    });
    app = AppState();
    app.identityService.identity = await DeviceIdentity.generate('test');
    final tm = TransferManager(
        identity: app.identityService.identity,
        gateway: app.gateway,
        deviceStore: app.deviceStore,
        endpointFor: (_) => null,
        authorize: (_) async => false);
    final store = ChatStore(transferManager: tm);
    app.attachTestStores(transferManager: tm, chatStore: store);
    await store.load();
    addTearDown(app.dispose);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: page())));
    await t.pumpAndSettle();
  }

  Widget chat() => DesktopChat(
      appState: app,
      compact: true,
      device: DiscoveredDevice(
          device: TrustedDevice(id: 'pc', name: '测试端', publicKey: 'key'),
          host: '127.0.0.1',
          port: 1,
          lastSeen: DateTime.now()));
  Future<void> click(WidgetTester t, String text, {bool ctrl = false}) async {
    if (ctrl) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tapAt(t.getCenter(find.text(text)));
    if (ctrl) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
  }

  testWidgets('PC 从空白拉框，框选期间禁止选字，Esc 恢复', (t) async {
    await mount(t, chat);
    final start = Offset(540, t.getCenter(find.text('正文0')).dy);
    final end = Offset(600, t.getCenter(find.text('正文1')).dy);
    final mouse = await t.startGesture(start, kind: PointerDeviceKind.mouse);
    await t.pump();
    expect(find.byType(SelectableText), findsNothing);
    await mouse.moveTo(end);
    await mouse.up();
    await t.pumpAndSettle();
    expect(find.text('已选 2 条'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(SelectableText), findsNWidgets(2));
  });

  testWidgets('PC Ctrl 与单击切换，文字让出手势，批量复制按会话顺序', (t) async {
    await mount(t, chat);
    expect(find.byType(SelectableText), findsNWidgets(2));
    await click(t, '正文0', ctrl: true);
    expect(find.byType(SelectableText), findsNothing);
    await click(t, '正文1');
    expect(find.text('已选 2 条'), findsOneWidget);
    await click(t, '正文0');
    expect(find.text('已选 1 条'), findsOneWidget);
    await click(t, '正文0');
    await click(t, '复制');
    expect(copied, '正文0\n正文1');
  });

  testWidgets('PC 拖出时拒绝本窗所有回调，取消后恢复外部拖入', (t) async {
    await mount(t, chat);
    final done = Completer<bool>();
    List<String>? paths;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(native,
        (call) async {
      if (call.method != 'dragFiles') return null;
      paths = List<String>.from(call.arguments as List);
      return done.future;
    });
    await click(t, '附件2', ctrl: true);
    await click(t, '附件3');
    await t.drag(find.text('拖出'), const Offset(60, -45));
    await t.pump();
    expect(paths, [messages[2].filePath, messages[3].filePath]);
    final target = t.widget<DropTarget>(find.byType(DropTarget));
    final event = DropEventDetails(
        localPosition: Offset.zero, globalPosition: Offset.zero);
    target.onDragEntered!(event);
    await t.pump();
    double opacity() => t
        .widget<AnimatedOpacity>(find.ancestor(
            of: find.textContaining('松开发送'),
            matching: find.byType(AnimatedOpacity)))
        .opacity;
    expect(opacity(), 0);
    target.onDragExited!(event);
    target.onDragDone!(_UnreadableDrop());
    done.complete(false);
    await t.pumpAndSettle();
    target.onDragEntered!(event);
    await t.pumpAndSettle();
    expect(opacity(), 1);
    target.onDragExited!(event);
    await t.pumpAndSettle();
  }, skip: !Platform.isWindows);

  testWidgets('PC 文字汇总只在有文字时附带，已选附件可直接整批拖出', (t) async {
    await mount(t, chat);
    final payloads = <List<String>>[];
    final contents = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(native,
        (call) async {
      if (call.method == 'dragFiles') {
        final paths = List<String>.from(call.arguments as List);
        payloads.add(paths);
        contents.add(File(paths.last).readAsStringSync());
      }
      return false;
    });
    await click(t, '正文0', ctrl: true);
    await t.drag(find.text('拖出'), const Offset(80, 0));
    await t.pumpAndSettle();
    await click(t, '正文1');
    await click(t, '附件2');
    await click(t, '附件3');
    await t.drag(find.text('附件3'), const Offset(100, 0));
    await t.pumpAndSettle();
    expect(payloads.first, hasLength(1));
    expect(payloads.last.take(2), [messages[2].filePath, messages[3].filePath]);
    expect(contents, ['正文0', '正文0\r\n正文1']);
    for (final paths in payloads) {
      expect(paths.last, endsWith('文本汇总.txt'));
      expect(File(paths.last).existsSync(), isFalse);
    }
  }, skip: !Platform.isWindows);

  testWidgets('PC 收藏夹保留归类，支持卡片和选区拖出、复制', (t) async {
    await mount(t, () => DesktopShell(appState: app));
    final batches = <List<String>>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(native,
        (call) async {
      if (call.method == 'dragFiles') {
        batches.add(List<String>.from(call.arguments as List));
      }
      return false;
    });
    await t.drag(find.text('拖出').first, const Offset(80, 0));
    await t.pumpAndSettle();
    expect(batches.single, hasLength(1));
    await click(t, '收藏2', ctrl: true);
    await click(t, '收藏3');
    expect(find.text('已选 2 条'), findsOneWidget);
    await t.drag(find.text('拖出').last, const Offset(80, 0));
    await t.pumpAndSettle();
    expect(batches.last, [messages[3].filePath, messages[2].filePath]);
    await t.tap(find.byTooltip('取消选择'));
    await t.pumpAndSettle();
    await click(t, '收藏1', ctrl: true);
    await click(t, '收藏0');
    await click(t, '复制');
    expect(copied, '正文1\n正文0');
    await t.dragFrom(t.getCenter(find.text('收藏1')),
        t.getCenter(find.text('归档')) - t.getCenter(find.text('收藏1')));
    await t.pumpAndSettle();
    expect(app.chatStore.folderOf('m1'), '归档');
  }, skip: !Platform.isWindows);

  testWidgets('Android 文字、图片和本机文件长按反馈，点行切换并显示保存', (t) async {
    await mount(t, () => ChatPage(appState: app, deviceId: 'pc'), mobile: true);
    for (final label in ['正文0', '附件4', '附件2']) {
      final before = haptics;
      await t.longPressAt(t.getCenter(find.text(label)));
      await t.pumpAndSettle();
      expect(haptics, greaterThan(before));
      expect(find.text('已选 1 条'), findsOneWidget);
      await click(t, '正文1');
      expect(find.text('已选 2 条'), findsOneWidget);
      if (label == '附件2') expect(find.text('保存'), findsOneWidget);
      await click(t, label);
      await click(t, '正文1');
      expect(find.text('已选 1 条'), findsNothing);
    }
  });

  testWidgets('Android 实际图片缩略图长按与两个本机文件批量保存', (t) async {
    await mount(t, () => ChatPage(appState: app, deviceId: 'pc'),
        mobile: true, thumbnail: true);
    final picture = find.byType(Image);
    expect(picture, findsOneWidget);
    expect(t.getSize(picture).height, greaterThan(0));
    await t.longPressAt(t.getCenter(picture));
    await t.pumpAndSettle();
    expect(find.text('已选 1 条'), findsOneWidget);
    await click(t, '附件2');
    await click(t, '附件3');
    await t.tapAt(t.getCenter(picture));
    await t.pumpAndSettle();
    expect(find.text('已选 2 条'), findsOneWidget);
    await click(t, '保存');
    expect(find.text('已保存 2 个文件到手机'), findsOneWidget);
  });

  testWidgets('Android 收藏长按、切换、复制文本、批量归类、退出', (t) async {
    await mount(t, () => MobileFavorites(app.chatStore), mobile: true);
    Future<void> select() async {
      await t.longPress(find.text('收藏0'));
      await t.pumpAndSettle();
      await click(t, '收藏1');
      expect(find.text('已选 2 条'), findsOneWidget);
    }

    await select();
    await t.tap(find.byTooltip('复制文本'));
    await t.pumpAndSettle();
    expect(copied, '正文1\n正文0');
    await select();
    await t.tap(find.byTooltip('批量移入文件夹'));
    await t.pumpAndSettle();
    await click(t, '归档');
    expect(app.chatStore.folderOf('m0'), '归档');
    expect(app.chatStore.folderOf('m1'), '归档');
    expect(app.chatStore.folderOf('m2'), isNull);
    expect(find.byTooltip('分类到文件夹'), findsWidgets);
  });

  test('原生路径归一化、跳过无效项、避免自投递和重入', () {
    final source = File('windows/runner/flutter_window.cpp').readAsStringSync();
    final body = source
        .split('bool DragFilesOut(')
        .last
        .split('HICON LoadIconFile')
        .first;
    expect(
        body, contains(r"std::replace(path.begin(), path.end(), L'/', L'\\')"));
    expect(body, contains('if (!pidl) continue;'));
    expect(body, contains('if (absolute.empty()) return false;'));
    expect(body, isNot(contains('absolute.size() == paths.size()')));
    expect(body, contains('::SHCreateShellItemArrayFromIDLists'));
    expect(
        body,
        contains(RegExp(
            r'dragging_out = true;\s*hr = ::DoDragDrop.*;\s*dragging_out = false;')));
    expect(source, contains('OverOwnWindow() ? DRAGDROP_S_CANCEL'));
  });
}
