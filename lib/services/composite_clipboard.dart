import 'dart:convert';

/// Windows 组合剪贴板（CF_HTML + CF_UNICODETEXT + 可选文件段落）。
/// 纯 Dart 的数据与拼装逻辑，便于单测验证字节偏移。
const String cfHtmlClipboardFormat = 'HTML Format';

class ClipboardSegment {
  const ClipboardSegment._({
    required this.type,
    this.text,
    this.name,
    this.dataUrl,
    this.path,
    this.localPath,
  });

  const ClipboardSegment.text(String text) : this._(type: 'text', text: text);

  const ClipboardSegment.image({required String dataUrl, String? name, String? localPath})
      : this._(type: 'image', dataUrl: dataUrl, name: name, localPath: localPath);

  const ClipboardSegment.file({required String name, String? path, String? localPath})
      : this._(type: 'file', name: name, path: path, localPath: localPath);

  /// `text` | `image` | `file`
  final String type;
  final String? text;
  final String? name;
  final String? dataUrl;
  final String? path;
  final String? localPath;

  Map<String, dynamic> toJson() => {
        'type': type,
        if (text != null) 'text': text,
        if (name != null) 'name': name,
        if (dataUrl != null) 'dataUrl': dataUrl,
        if (path != null) 'path': path,
        if (localPath != null) 'localPath': localPath,
      };

  static ClipboardSegment? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final type = '${raw['type'] ?? ''}';
    switch (type) {
      case 'text':
        return ClipboardSegment.text('${raw['text'] ?? ''}');
      case 'image':
        final dataUrl = raw['dataUrl'];
        if (dataUrl is! String || dataUrl.isEmpty) return null;
        return ClipboardSegment.image(
          dataUrl: dataUrl,
          name: raw['name'] is String ? raw['name'] as String : null,
          localPath: raw['localPath'] is String ? raw['localPath'] as String : null,
        );
      case 'file':
        final name = '${raw['name'] ?? '文件'}';
        return ClipboardSegment.file(
          name: name,
          path: raw['path'] is String ? raw['path'] as String : null,
          localPath: raw['localPath'] is String ? raw['localPath'] as String : null,
        );
      default:
        return null;
    }
  }
}

String escapeHtml(String raw) => raw
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');

String _fileUri(String path) {
  final normalized = path.replaceAll('\\', '/');
  if (normalized.startsWith('/')) return 'file://$normalized';
  return 'file:///$normalized';
}

/// 生成 HTML 片段（按原消息顺序：文字段落、内联 data URL 图片、文件链接）。
String buildCompositeHtmlFragment(List<ClipboardSegment> segments) {
  final buffer = StringBuffer();
  for (final segment in segments) {
    switch (segment.type) {
      case 'text':
        final text = escapeHtml(segment.text ?? '').replaceAll('\r\n', '\n');
        buffer.write('<p>${text.replaceAll('\n', '<br>')}</p>');
        break;
      case 'image':
        final url = segment.dataUrl ?? '';
        final alt = escapeHtml(segment.name ?? '图片');
        buffer.write('<p><img src="${escapeHtml(url)}" alt="$alt"></p>');
        break;
      case 'file':
        final name = escapeHtml(segment.name ?? '文件');
        final path = segment.path;
        if (path != null && path.isNotEmpty) {
          final uri = escapeHtml(_fileUri(path));
          buffer.write('<p>[文件] $name <a href="$uri">$uri</a></p>');
        } else {
          buffer.write('<p>[文件] $name</p>');
        }
        break;
    }
  }
  return buffer.toString();
}

/// 纯文本回退：文件/图片只保留标签与名称，保证记事本可读。
String buildCompositePlainText(List<ClipboardSegment> segments) {
  final lines = <String>[];
  for (final segment in segments) {
    switch (segment.type) {
      case 'text':
        lines.add(segment.text ?? '');
        break;
      case 'image':
        lines.add('[图片] ${segment.name ?? '图片'}');
        break;
      case 'file':
        lines.add('[文件] ${segment.name ?? '文件'}');
        break;
    }
  }
  return lines.join('\n');
}

const int _cfHtmlHeaderWidth = 10;

String _pad10(int value) => value.toString().padLeft(_cfHtmlHeaderWidth, '0');

String _cfHtmlHeader(int startHtml, int endHtml, int startFragment, int endFragment) =>
    'Version:0.9\r\n'
    'StartHTML:${_pad10(startHtml)}\r\n'
    'EndHTML:${_pad10(endHtml)}\r\n'
    'StartFragment:${_pad10(startFragment)}\r\n'
    'EndFragment:${_pad10(endFragment)}\r\n';

/// 生成 Windows CF_HTML 完整载荷：所有偏移均为 UTF-8 字节偏移。
String buildCfHtmlPayload(String fragmentHtml) {
  const bodyPrefix = '<html><body>\r\n<!--StartFragment-->';
  const bodySuffix = '<!--EndFragment-->\r\n</body></html>';
  final placeholderLen =
      utf8.encode(_cfHtmlHeader(0, 0, 0, 0)).length;
  final startHtml = placeholderLen;
  final startFragment = startHtml + utf8.encode(bodyPrefix).length;
  final endFragment = startFragment + utf8.encode(fragmentHtml).length;
  final endHtml = endFragment + utf8.encode(bodySuffix).length;
  return _cfHtmlHeader(startHtml, endHtml, startFragment, endFragment) +
      bodyPrefix +
      fragmentHtml +
      bodySuffix;
}

String mimeForImagePath(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.bmp')) return 'image/bmp';
  return 'image/png';
}
