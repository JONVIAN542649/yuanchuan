import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/chat_models.dart';
import 'package:local_file_drop/pages/desktop_shell.dart';

void main() {
  late Directory root;
  late List<ChatMessage> messages;

  setUp(() {
    root = Directory.systemTemp.createTempSync('desktop_drag_');
    addTearDown(() => root.deleteSync(recursive: true));
    final first = File('${root.path}/a/图片.jpg')..createSync(recursive: true);
    final second = File('${root.path}/b/图片.jpg')..createSync(recursive: true);

    ChatMessage item(String id, File file,
            {ChatDirection direction = ChatDirection.receive,
            ChatKind kind = ChatKind.file,
            ChatStatus status = ChatStatus.received}) =>
        ChatMessage(
          id: id,
          deviceId: 'pc',
          direction: direction,
          kind: kind,
          timestamp: DateTime(2026),
          status: status,
          filePath: file.path,
        );

    messages = [
      item('a', first, kind: ChatKind.image),
      item('b', second,
          direction: ChatDirection.send, status: ChatStatus.pending),
      item('duplicate', first),
      item('missing', File('${root.path}/missing')),
      item('text', first, kind: ChatKind.text),
      item('partial', first, status: ChatStatus.transferring),
      item('failed', second, status: ChatStatus.failed),
    ];
  });

  test('从任意已选附件拖动，保留跨目录同名文件并按路径去重', () {
    final ids = messages.map((m) => m.id).toSet();
    for (final anchor in messages.take(2)) {
      expect(desktopDragPaths(messages, ids, anchor),
          [messages[0].filePath, messages[1].filePath]);
    }
  });

  test('拖动选区外的文件仍然只拖出当前文件', () {
    expect(
        desktopDragPaths(messages, {'a'}, messages[1]), [messages[1].filePath]);
    expect(desktopDragPaths(messages, {}, messages.first),
        [messages.first.filePath]);
  });

  test('不拖出文字、已删除文件和未接收完成的附件', () {
    final ids = messages.skip(3).map((m) => m.id).toSet();
    expect(desktopDragPaths(messages, ids, messages.last), isEmpty);
  });
}
