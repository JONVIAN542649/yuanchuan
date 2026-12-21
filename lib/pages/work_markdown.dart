import 'dart:async';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import '../theme/app_theme.dart';

class WorkMarkdown extends StatelessWidget {
  const WorkMarkdown(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    void prose(String value) {
      if (value.trim().isNotEmpty) {
        children.add(MarkdownBody(
            data: value,
            selectable: true,
            imageBuilder: (uri, title, alt) => Text(alt ?? '图片')));
      }
    }

    var at = 0;
    final fence = RegExp(
        r'^ {0,3}(\x60{3,}|~{3,})([^\r\n]*)\r?\n(.*?)^ {0,3}\1[ \t]*\r?$',
        multiLine: true,
        dotAll: true);
    for (final m in fence.allMatches(text)) {
      prose(text.substring(at, m.start));
      children.add(
          _CodeBlock(m[2]!.trim(), m[3]!.replaceFirst(RegExp(r'\r?\n$'), '')));
      at = m.end;
    }
    prose(text.substring(at));
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }
}

class _CodeBlock extends StatefulWidget {
  const _CodeBlock(this.lang, this.code);
  final String lang, code;
  @override
  State<_CodeBlock> createState() => _CodeState();
}

class _CodeState extends State<_CodeBlock> {
  ScrollPosition? _position;
  bool copied = false;
  Timer? reset;
  double top = 0;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _position?.removeListener(_track);
    _position = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    _position?.addListener(_track);
    WidgetsBinding.instance.addPostFrameCallback((_) => _track());
  }

  void _track() {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    final parent = _position?.context.notificationContext?.findRenderObject()
        as RenderBox?;
    if (box == null || parent == null || !box.hasSize) return;
    final offset = (parent.localToGlobal(Offset.zero).dy -
            box.localToGlobal(Offset.zero).dy)
        .clamp(0.0, (box.size.height - 42).abs());
    if (offset != top) setState(() => top = offset);
  }

  @override
  void dispose() {
    _position?.removeListener(_track);
    reset?.cancel();
    super.dispose();
  }

  Future<void> copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => copied = true);
    reset?.cancel();
    reset =
        Timer(const Duration(seconds: 2), () => setState(() => copied = false));
  }

  @override
  Widget build(BuildContext context) => Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          color: context.isDark
              ? const Color(0xff1c1d1e)
              : const Color(0xfff4f5f6),
          borderRadius: BorderRadius.circular(12)),
      child: Stack(children: [
        Padding(
            padding: const EdgeInsets.only(top: 42),
            child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.all(12),
                child: SelectableText(widget.code,
                    style: TextStyle(
                        fontFamily: 'monospace',
                        fontFamilyFallback: const ['Consolas', 'Courier New'],
                        fontSize: 13,
                        color: context.ink,
                        height: 1.5)))),
        Positioned(
            left: 0,
            right: 0,
            top: top,
            height: 42,
            child: Material(
                color: context.chip,
                child: Row(children: [
                  const SizedBox(width: 12),
                  Expanded(
                      child: Text(widget.lang.isEmpty ? 'code' : widget.lang,
                          maxLines: 1, overflow: TextOverflow.ellipsis)),
                  TextButton.icon(
                      onPressed: copy,
                      icon: Icon(copied ? Icons.check : Icons.copy_outlined,
                          size: 15, color: context.ink),
                      label: Text(copied ? '已复制' : '复制',
                          style: TextStyle(color: context.ink)))
                ])))
      ]));
}
