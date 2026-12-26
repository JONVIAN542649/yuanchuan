import 'dart:io';

import 'package:flutter/foundation.dart';
// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// 纯平黑白灰控件统一动效：240ms 平滑滑入。
const Duration kCleanMotionDuration = Duration(milliseconds: 240);
const Curve kCleanMotionCurve = Cubic(0.22, 1, 0.36, 1);

/// 一个选单条目：value 用于回传，label 用于菜单展示，shortLabel 可用于触发器。
@immutable
class CleanOption<T> {
  const CleanOption(this.value, this.label, {this.shortLabel, this.style});

  final T value;
  final String label;
  final String? shortLabel;
  final TextStyle? style;
}

/// 选单结果包装，区分「选中了 null 值」与「取消关闭」。
@immutable
class CleanSelection<T> {
  const CleanSelection(this.value);

  final T value;
}

/// 仅测试用：强制选单与设置页按 Android 形态呈现。
@visibleForTesting
bool? debugCleanAndroidOverride;

bool isCleanAndroidPlatform([TargetPlatform? platform]) {
  if (debugCleanAndroidOverride != null) return debugCleanAndroidOverride!;
  if (Platform.isAndroid) return true;
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) return false;
  return (platform ?? defaultTargetPlatform) == TargetPlatform.android;
}

/// 2–3 项短选的哑光黑白灰滑动胶囊。
///
/// 选中块以 240ms Cubic(0.22, 1, 0.36, 1) 平移；禁用时整体优雅降透明。
class CleanSlidingPill<T> extends StatelessWidget {
  const CleanSlidingPill({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.itemWidth = 56,
    this.height = 30,
    this.semanticLabel,
  });

  final List<CleanOption<T>> options;
  final T value;
  final ValueChanged<T>? onChanged;
  final double itemWidth;
  final double height;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    if (options.isEmpty) return const SizedBox.shrink();
    final enabled = onChanged != null;
    final selectedIndex = options.indexWhere((option) => option.value == value);
    final radius = BorderRadius.circular(height / 2);
    return Semantics(
      label: semanticLabel,
      container: true,
      child: AnimatedOpacity(
        opacity: enabled ? 1 : 0.42,
        duration: kCleanMotionDuration,
        curve: kCleanMotionCurve,
        child: IgnorePointer(
          ignoring: !enabled,
          child: SizedBox(
            width: itemWidth * options.length,
            height: height,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: context.chip,
                borderRadius: radius,
                border: Border.all(color: context.line),
              ),
              child: Stack(
                children: [
                  if (selectedIndex >= 0)
                    AnimatedPositioned(
                      duration: kCleanMotionDuration,
                      curve: kCleanMotionCurve,
                      left: selectedIndex * itemWidth + 2,
                      top: 2,
                      bottom: 2,
                      width: itemWidth - 4,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: context.ink,
                          borderRadius: BorderRadius.circular((height - 4) / 2),
                        ),
                      ),
                    ),
                  Positioned.fill(
                    child: Row(
                      children: [
                        for (var i = 0; i < options.length; i++)
                          Expanded(
                            child: Semantics(
                              button: true,
                              selected: i == selectedIndex,
                              label: options[i].label,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: !enabled || i == selectedIndex
                                    ? null
                                    : () => onChanged!(options[i].value),
                                child: MouseRegion(
                                  cursor: enabled
                                      ? SystemMouseCursors.click
                                      : SystemMouseCursors.basic,
                                  child: Center(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 4),
                                      child: Text(
                                        options[i].shortLabel ??
                                            options[i].label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: (options[i].style ??
                                                const TextStyle())
                                            .copyWith(
                                          fontSize: 12,
                                          fontWeight: i == selectedIndex
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                          color: i == selectedIndex
                                              ? context.surface
                                              : context.subtle,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 4 项以上列表的极简触发器：右对齐文案 + 小箭头，零原生下拉。
///
/// 点击后桌面端在控件下方弹出锚定单色浮层，Android 端弹出紧凑底部半屏选单。
class CleanSelectTrigger<T> extends StatefulWidget {
  const CleanSelectTrigger({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.hint = '请选择',
    this.maxWidth = 220,
    this.valueStyle,
    this.menuTitle,
  });

  final List<CleanOption<T>> options;
  final T? value;
  final ValueChanged<T>? onChanged;
  final String hint;
  final double maxWidth;
  final TextStyle? valueStyle;
  final String? menuTitle;

  @override
  State<CleanSelectTrigger<T>> createState() => _CleanSelectTriggerState<T>();
}

class _CleanSelectTriggerState<T> extends State<CleanSelectTrigger<T>> {
  bool _hover = false;

  Future<void> _open() async {
    final result = await showCleanSelectMenu<T>(
      context: context,
      options: widget.options,
      value: widget.value,
      title: widget.menuTitle,
      maxWidth: widget.maxWidth,
    );
    if (!mounted || result == null || result.value == widget.value) return;
    widget.onChanged?.call(result.value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onChanged != null;
    CleanOption<T>? selected;
    for (final option in widget.options) {
      if (option.value == widget.value) {
        selected = option;
        break;
      }
    }
    final label = selected?.shortLabel ?? selected?.label ?? widget.hint;
    var style = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w500,
      color: selected == null ? context.subtle : context.ink,
    );
    if (widget.valueStyle != null) style = style.merge(widget.valueStyle);
    if (selected?.style != null) style = style.merge(selected!.style);
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: AnimatedOpacity(
        opacity: enabled ? 1 : 0.42,
        duration: kCleanMotionDuration,
        curve: kCleanMotionCurve,
        child: IgnorePointer(
          ignoring: !enabled,
          child: MouseRegion(
            cursor:
                enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
            onEnter: enabled ? (_) => setState(() => _hover = true) : null,
            onExit: (_) => setState(() => _hover = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: enabled ? _open : null,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: widget.maxWidth),
                child: AnimatedContainer(
                  duration: kCleanMotionDuration,
                  curve: kCleanMotionCurve,
                  padding: const EdgeInsets.fromLTRB(8, 6, 0, 6),
                  decoration: BoxDecoration(
                    color: _hover ? context.chip : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: style,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 16,
                        color: enabled
                            ? context.subtle
                            : context.subtle.withValues(alpha: 0.5),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 弹出选单：桌面端锚定在触发控件下方，Android 端使用底部半屏选单。
Future<CleanSelection<T>?> showCleanSelectMenu<T>({
  required BuildContext context,
  required List<CleanOption<T>> options,
  required T? value,
  String? title,
  double maxWidth = 260,
}) {
  if (options.isEmpty) return Future<CleanSelection<T>?>.value(null);
  if (isCleanAndroidPlatform(Theme.of(context).platform)) {
    return showModalBottomSheet<CleanSelection<T>>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      isScrollControlled: true,
      barrierColor: Colors.black.withValues(alpha: 0.28),
      builder: (_) => _CleanSelectSheet<T>(
        options: options,
        value: value,
        title: title,
      ),
    );
  }

  final triggerBox = context.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  final overlaySize = overlay?.size ?? const Size(360, 640);
  final menuWidth = maxWidth.clamp(140.0, 340.0).toDouble();
  double left = 8;
  double top = 8;
  if (triggerBox != null && overlay != null) {
    final anchor = triggerBox.localToGlobal(
      Offset(triggerBox.size.width - menuWidth, triggerBox.size.height + 6),
      ancestor: overlay,
    );
    left = anchor.dx;
    top = anchor.dy;
  }
  if (left + menuWidth > overlaySize.width - 8) {
    left = overlaySize.width - menuWidth - 8;
  }
  if (left < 8) left = 8;
  if (top < 8) top = 8;
  final right =
      (overlaySize.width - left - menuWidth).clamp(0.0, double.infinity);

  return showMenu<CleanSelection<T>>(
    context: context,
    position: RelativeRect.fromLTRB(left, top, right.toDouble(), 8),
    elevation: 0,
    color: context.surface,
    surfaceTintColor: Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: context.line),
    ),
    constraints: BoxConstraints(minWidth: menuWidth, maxWidth: menuWidth),
    items: [
      for (final option in options)
        PopupMenuItem<CleanSelection<T>>(
          value: CleanSelection<T>(option.value),
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  option.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: context.ink)
                      .merge(option.style),
                ),
              ),
              const SizedBox(width: 8),
              if (option.value == value)
                Icon(Icons.check_rounded, size: 16, color: context.ink)
              else
                const SizedBox(width: 16),
            ],
          ),
        ),
    ],
  );
}

class _CleanSelectSheet<T> extends StatelessWidget {
  const _CleanSelectSheet({
    required this.options,
    required this.value,
    this.title,
  });

  final List<CleanOption<T>> options;
  final T? value;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.5;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Container(
        width: double.infinity,
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: BoxDecoration(
          color: context.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
          border: Border(top: BorderSide(color: context.line)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              Container(
                width: 34,
                height: 4,
                decoration: BoxDecoration(
                  color: context.line,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title ?? '选择',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: context.ink,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 1, color: context.line),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 6),
                  children: [
                    for (final option in options)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => Navigator.pop(
                          context,
                          CleanSelection<T>(option.value),
                        ),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 10),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  option.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: context.ink,
                                  ).merge(option.style),
                                ),
                              ),
                              if (option.value == value)
                                Icon(Icons.check_rounded,
                                    size: 18, color: context.ink),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
