import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:xml/xml.dart';
import 'pdf_text_extractor.dart';

const bundledSkills = {
  'pdf': '先用 file_read 读取 PDF，按页整理标题、数据和原文依据。图片页无文本时标记需 OCR，禁止推断数字。',
  'docx': '读取 Word 段落与表格，保留标题层次、专名和编号。修改前先列出差异，另存副本并核对。',
  'xlsx': '按工作表核对字段、空值、单位和合计。区分公式与缓存值，给出可复算的公式与异常行。',
  'pptx': '逐页提取文本，给每页确定一句结论与支撑证据，检查标题、图表单位及演讲备注。',
  'frontend-design': '明确受众与主操作，建立字体、颜色、间距变量；实现移动和桌面布局，检查键盘焦点、对比度和溢出。',
  'webapp-testing': '先列关键用户路径，测试正常、空、异常、慢网络和键盘操作。记录复现步骤与实际结果，标记未运行项。',
  'doc-coauthoring': '先确认读者、决策和事实来源，给出提纲后分节起草，最后以首次阅读者视角检查歧义与遗漏。',
  'skill-creator':
      '创建 SKILL.md，包含 YAML name 和 description、触发场景、操作步骤、权限边界、验收示例，以正反例验证。',
  'agent-browser': '通过 browser_read 读取用户指定公开页面，记录来源与可见内容。遇到登录或授权提示请停止并请求用户导出。',
  'react-best-practices': '检查 React 状态归属、稳定 key、依赖数组和并行数据获取；用性能测量验证渲染优化。',
  'code-review': '先读变更和测试，再按严重性列出可复现的正确性问题，附文件、位置和最小回归用例。',
  'security-best-practices': '检查信任边界、输入校验、权限、依赖和日志脱敏。给出防御性改进和回归验证方法。',
  'figma-implement-design': '按用户提供的设计标注拆组件与布局约束，映射色板与字号，比较目标尺寸截图并标注偏差。',
  'remotion-best-practices':
      '按帧率和时长规划 Sequence，用 useCurrentFrame 驱动确定性动画，抽查首尾帧、过渡和音画同步。',
  'yuanchuan-campus':
      '调用 schedule_query 和 todo_list 核对本周课程、实践及待办，按日期排出时间表，指出冲突和空档。',
  'local-doc-reader':
      '先 file_list 或 file_search 定位文件，file_read 读取正文，分段提炼结论，列出文件名和原文证据。',
};

String readableThought(String value) => value.replaceAll(
    RegExp(r'(?:data:[\w.+/-]+;base64,)?[A-Za-z0-9+/_-]{96,}={0,2}'),
    '〔已省略二进制内容〕');

Future<Uint8List> downloadPublic(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty || uri.port != 443) {
      throw const FormatException('请提供公开 HTTPS 直链');
    }
    final addresses =
        await InternetAddress.lookup(uri.host, type: InternetAddressType.IPv4);
    if (addresses.isEmpty ||
        addresses.any((a) => RegExp(
                r'^(0|10|127|169\.254|192\.168|172\.(1[6-9]|2\d|3[01])|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.')
            .hasMatch(a.address))) {
      throw const FormatException('仅允许公共站点');
    }
    client.connectionFactory =
        (url, proxy, port) => Socket.startConnect(addresses.first, url.port);
    final req = await client.getUrl(uri);
    req.followRedirects = false;
    final res = await req.close().timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw FormatException('无法访问 ${res.statusCode}，请提供公开直链或导出文件');
    }
    final bytes = BytesBuilder();
    await for (final part in res.timeout(const Duration(seconds: 10))) {
      if (bytes.length + part.length > 8 * 1024 * 1024) {
        throw const FormatException('超过 8 MB');
      }
      bytes.add(part);
    }
    return bytes.takeBytes();
  } finally {
    client.close(force: true);
  }
}

Iterable<ArchiveFile> _parts(List<int> bytes) sync* {
  if (bytes.length > 8 * 1024 * 1024) throw const FormatException('文件过大');
  final files = ZipDecoder().decodeBytes(bytes);
  var size = 0;
  for (final f in files) {
    size += f.size;
    if (files.length > 2048 ||
        size > 32 * 1024 * 1024 ||
        f.size > 8 * 1024 * 1024) {
      throw const FormatException('解压内容超限');
    }
    if (f.isFile && !f.isSymbolicLink) yield f;
  }
}

(String, String) parseSkill(String name, List<int> bytes) {
  if (bytes.length >= 2 && bytes[0] == 80 && bytes[1] == 75) {
    final file = _parts(bytes)
        .where((f) => f.name.split('/').last.toLowerCase() == 'skill.md')
        .single;
    bytes = file.content;
    if (file.name.contains('/')) {
      name = file.name.split('/').reversed.elementAt(1);
    }
  }
  if (bytes.length > 64000) throw const FormatException('技能说明过长');
  final body = utf8.decode(bytes).trim();
  final id = (RegExp(r'^name:\s*([A-Za-z0-9_-]+)\s*$', multiLine: true)
              .firstMatch(body)
              ?.group(1) ??
          name.split('.').first)
      .toLowerCase();
  if (!RegExp(r'^[a-z0-9_-]{1,64}$').hasMatch(id) ||
      body.isEmpty ||
      bundledSkills.containsKey(id)) {
    throw const FormatException('名称无效、与内置重名或内容为空');
  }
  return (id, body);
}

const officeTypes = {'docx', 'xlsx', 'pptx', 'pdf'};
String documentText(String ext, List<int> bytes) {
  if (ext == 'pdf') return PdfTextExtractor.extract(Uint8List.fromList(bytes));
  final strings = <String>[], lines = <String>[];
  final parts = _parts(bytes)
      .where((f) => RegExp(
              r'^(word/document|ppt/slides/slide\d+|xl/(sharedStrings|worksheets/sheet\d+))\.xml$')
          .hasMatch(f.name))
      .toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  for (final f in parts) {
    final doc = XmlDocument.parse(utf8.decode(f.content));
    if (f.name.endsWith('sharedStrings.xml')) {
      strings.addAll(doc.findAllElements('si').map((e) => e.innerText));
      continue;
    }
    lines.add(f.name);
    if (ext == 'xlsx') {
      for (final row in doc.findAllElements('row')) {
        lines.add(row.findElements('c').map((c) {
          final val = c.getElement('v')?.innerText ?? c.innerText;
          return "${c.getAttribute('r')}=${c.getAttribute('t') == 's' ? strings[int.parse(val)] : val}";
        }).join('\t'));
      }
    } else {
      lines.addAll(doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'p')
          .map((e) => e.innerText));
    }
  }
  return lines.join('\n');
}

Future<String> readPage(Uri url) async {
  final bytes = await downloadPublic(url);
  var html = utf8.decode(bytes, allowMalformed: true);
  if (Platform.isWindows &&
      [
        'docs.qq.com',
        'feishu.cn',
        'larksuite.com'
      ].any((domain) => url.host == domain || url.host.endsWith('.$domain'))) {
    final exe =
        File(r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe');
    if (await exe.exists()) {
      final temp = await Directory.systemTemp.createTemp('yuanchuan-browser-');
      try {
        final proc = await Process.start(exe.path, [
          '--headless=new',
          '--disable-extensions',
          '--no-first-run',
          '--user-data-dir=${temp.path}',
          '--virtual-time-budget=7000',
          '--dump-dom',
          url.toString()
        ]);
        final output = proc.stdout
            .take(2048)
            .transform(const Utf8Decoder(allowMalformed: true))
            .join();
        unawaited(proc.stderr.drain<void>());
        final code = await proc.exitCode.timeout(const Duration(seconds: 22),
            onTimeout: () {
          proc.kill();
          return -1;
        });
        final rendered = await output.timeout(const Duration(seconds: 4));
        if (code == 0 && rendered.isNotEmpty) html = rendered;
      } finally {
        try {
          await temp.delete(recursive: true);
        } on FileSystemException {
          /* Edge may still hold its temporary profile. */
        }
      }
    }
  }
  final body = html
      .replaceAll(
          RegExp(r'<(script|style|svg)\b[^>]*>.*?</\1>',
              dotAll: true, caseSensitive: false),
          ' ')
      .replaceAll(RegExp('<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (body.isEmpty) throw const FormatException('无法读取公开正文，请导出文件');
  return body.length > 20000 ? body.substring(0, 20000) : body;
}

int estimateTokens(String text) {
  final ascii = text.codeUnits.where((v) => v < 128).length;
  return (ascii / 4 + text.length - ascii).ceil();
}
