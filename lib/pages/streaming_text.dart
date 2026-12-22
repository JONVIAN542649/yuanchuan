import 'dart:ui' show ImageFilter;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// 单个正在柔雾浮现的流式文字片段。
class StreamingChunk {
  const StreamingChunk({
    required this.id,
    required this.text,
    required this.createdAtMs,
  });

  final int id;
  final String text;
  final int createdAtMs;
}

/// 呼吸光点：流式输出尾部轻柔提示当前仍在生成。
class StreamingBreathingDot extends StatefulWidget {
  const StreamingBreathingDot({
    this.color,
    this.size = 6,
    super.key,
  });

  final Color? color;
  final double size;

  @override
  State<StreamingBreathingDot> createState() => _StreamingBreathingDotState();
}

class _StreamingBreathingDotState extends State<StreamingBreathingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _controller.value = 1;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? DefaultTextStyle.of(context).style.color;
    return FadeTransition(
      opacity: Tween<double>(begin: 0.32, end: 1.0).animate(
        CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
      ),
      child: Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

/// Bug 5 逐词/逐字柔雾浮现（Token Fade-Blur）：
/// - 已稳定文本放在单一 TextSpan 中保持 O(1) 渲染开销；
/// - 新释放的 1–2 字片段通过 160ms、Cubic(0.22, 1, 0.36, 1) 从 opacity 0→1 与 blur 3→0 浮现；
/// - 若系统开启减少动画，自动降级为立即清晰呈现。
class StreamingFadeText extends StatelessWidget {
  const StreamingFadeText({
    required this.prefix,
    required this.chunks,
    required this.style,
    this.active = true,
    this.showCursorDot = false,
    this.maxLines,
    super.key,
  });

  final String prefix;
  final List<StreamingChunk> chunks;
  final TextStyle style;
  final bool active;
  final bool showCursorDot;
  final int? maxLines;

  static const _curve = Cubic(0.22, 1, 0.36, 1);
  static const _duration = Duration(milliseconds: 160);

  @override
  Widget build(BuildContext context) {
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    if (disableAnim || chunks.isEmpty) {
      final combined = chunks.isEmpty
          ? prefix
          : '$prefix${chunks.map((c) => c.text).join()}';
      if (!active || !showCursorDot) {
        return Text(combined, style: style, maxLines: maxLines);
      }
      return Text.rich(
        TextSpan(
          style: style,
          children: [
            TextSpan(text: combined),
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(left: 5),
                child: StreamingBreathingDot(color: style.color),
              ),
            ),
          ],
        ),
        maxLines: maxLines,
      );
    }

    return Text.rich(
      TextSpan(
        style: style,
        children: [
          if (prefix.isNotEmpty) TextSpan(text: prefix),
          for (final chunk in chunks)
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: TweenAnimationBuilder<double>(
                key: ValueKey('fade-chunk-${chunk.id}'),
                tween: Tween<double>(begin: 0.0, end: 1.0),
                duration: _duration,
                curve: _curve,
                builder: (context, value, child) {
                  final sigma = 3.0 * (1.0 - value);
                  final faded = Opacity(opacity: value, child: child);
                  if (sigma <= 0.08) return faded;
                  return ImageFiltered(
                    imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                    child: faded,
                  );
                },
                child: Text(chunk.text, style: style),
              ),
            ),
          if (active && showCursorDot)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(left: 5),
                child: StreamingBreathingDot(color: style.color),
              ),
            ),
        ],
      ),
      maxLines: maxLines,
    );
  }
}

/// 思考过程卡片：支持流式柔雾呈现、正文到达时平滑自动收起、以及全程手动展开/折叠。
class ThinkingStreamCard extends StatelessWidget {
  const ThinkingStreamCard({
    required this.title,
    required this.leading,
    required this.expanded,
    required this.onToggle,
    required this.textStyle,
    this.staticText,
    this.livePrefix = '',
    this.liveChunks = const [],
    this.active = false,
    super.key,
  });

  final String title;
  final Widget leading;
  final bool expanded;
  final VoidCallback onToggle;
  final TextStyle textStyle;
  final String? staticText;
  final String livePrefix;
  final List<StreamingChunk> liveChunks;
  final bool active;

  static const _collapseCurve = Cubic(0.22, 1, 0.36, 1);

  @override
  Widget build(BuildContext context) {
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onToggle,
          child: SizedBox(
            height: 40,
            child: Row(
              children: [
                leading,
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                AnimatedRotation(
                  turns: expanded ? 0.5 : 0.0,
                  duration: disableAnim
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  curve: _collapseCurve,
                  child: const Icon(Icons.expand_more_rounded, size: 18),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration:
              disableAnim ? Duration.zero : const Duration(milliseconds: 220),
          curve: _collapseCurve,
          alignment: Alignment.topCenter,
          child: expanded
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: staticText != null
                        ? Text(staticText!, style: textStyle)
                        : StreamingFadeText(
                            prefix: livePrefix,
                            chunks: liveChunks,
                            style: textStyle,
                            active: active,
                            showCursorDot: active,
                          ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}
