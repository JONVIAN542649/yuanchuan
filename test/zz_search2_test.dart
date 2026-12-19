import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/any_harness.dart';

void main() {
  test('bing/ddg 解析质量（UTF-8 正确解码）', () async {
    final client = HttpClient();
    final req = await client.getUrl(Uri.parse(
        'https://www.bing.com/search?q=%E9%83%91%E5%B7%9E%E5%A4%A9%E6%B0%94&setlang=zh-hans&count=8'));
    req.followRedirects = true;
    req.headers.set(HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36');
    req.headers.set(HttpHeaders.acceptHeader, 'text/html,application/xhtml+xml');
    final resp = await req.close();
    final bytes = <int>[];
    await for (final c in resp) { bytes.addAll(c); }
    final html = utf8.decode(bytes, allowMalformed: true);
    final items = parseBuiltinSearchHtml(html);
    print('parsed=${items.length}');
    for (final it in items) {
      print('TITLE=[${it['title']}]');
      print('  URL=${it['url']}');
      print('  SNIP=[${it['snippet']}]');
    }
    client.close(force: true);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
