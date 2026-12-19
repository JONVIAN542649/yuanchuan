import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/composite_clipboard.dart';

void main() {
  test('CF_HTML 载荷：偏移按 UTF-8 字节计算且与内容逐一对应', () {
    const fragment = '<p>你好，原传 &lt;图文&gt; 混排</p><p><img src="data:image/png;base64,AAAA" alt="图"></p>';
    final payload = buildCfHtmlPayload(fragment);
    final bytes = utf8.encode(payload);
    int offsetOf(String key) {
      final match = RegExp('$key:(\\d{10})').firstMatch(payload)!;
      return int.parse(match.group(1)!);
    }

    final startHtml = offsetOf('StartHTML');
    final endHtml = offsetOf('EndHTML');
    final startFragment = offsetOf('StartFragment');
    final endFragment = offsetOf('EndFragment');
    expect(endHtml, bytes.length);
    expect(utf8.decode(bytes.sublist(startHtml, startHtml + 12)), startsWith('<html><body>'));
    expect(utf8.decode(bytes.sublist(startFragment, endFragment)), fragment);
    expect(utf8.decode(bytes.sublist(endHtml - 14, endHtml)), '</body></html>');
    expect(startHtml, lessThan(startFragment));
    expect(startFragment, lessThan(endFragment));
    expect(endFragment, lessThan(endHtml));
  });

  test('图文混排片段：文字转义换行、图片 data URL 内联、文件链接与纯文本回退', () {
    final segments = ClipboardSegment.fromJson({
      'type': 'text',
      'text': '第一行\n<第二行>',
    })!;
    final image = ClipboardSegment.image(
      dataUrl: 'data:image/png;base64,QUFB',
      name: '截图.png',
    );
    final file = ClipboardSegment.file(name: '报告.pdf', path: r'C:\Users\demo\报告.pdf');
    final html = buildCompositeHtmlFragment([segments, image, file]);
    expect(html, contains('第一行<br>&lt;第二行&gt;'));
    expect(html, contains('src="data:image/png;base64,QUFB"'));
    expect(html, contains('[文件] 报告.pdf'));
    expect(html, contains('file:///C:/Users/demo/'));

    final plain = buildCompositePlainText([segments, image, file]);
    expect(plain, '第一行\n<第二行>\n[图片] 截图.png\n[文件] 报告.pdf');

    final roundTrip = ClipboardSegment.fromJson(image.toJson())!;
    expect(roundTrip.type, 'image');
    expect(roundTrip.dataUrl, image.dataUrl);
  });

  test('mime 推断与反序列化容错', () {
    expect(mimeForImagePath('a.JPEG'), 'image/jpeg');
    expect(mimeForImagePath('a.webp'), 'image/webp');
    expect(mimeForImagePath('a.bin'), 'image/png');
    expect(ClipboardSegment.fromJson({'type': 'image'}), isNull);
    expect(ClipboardSegment.fromJson({'type': 'unknown'}), isNull);
  });
}
