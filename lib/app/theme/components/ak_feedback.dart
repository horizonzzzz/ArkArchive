import 'dart:math' as math;

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_touch_target.dart';

/// 点击浮现的配置说明感叹号图标，适用于设置项与表单字段的简短说明。
///
/// 使用独立浮层而非原生 `Tooltip`，保证桌面端点击与移动端触控都能稳定展开、
/// 点击外部或按 `Esc` 收起，并与方舟直角风格保持一致。
class AkHelpTip extends StatefulWidget {
  const AkHelpTip({
    super.key,
    required this.message,
    this.title,
    this.semanticLabel,
    this.iconSize = 15,
  });

  final String message;
  final String? title;
  final String? semanticLabel;
  final double iconSize;

  @override
  State<AkHelpTip> createState() => _AkHelpTipState();
}

class _AkHelpTipState extends State<AkHelpTip> {
  bool _hovered = false;
  bool _focused = false;
  bool _open = false;

  Future<void> _showPopover() async {
    if (_open) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final anchorOffset = box.localToGlobal(Offset.zero);
    final anchorSize = box.size;
    final c = AkControlTheme.colorsOf(context);
    final defaultSize = AkControlTheme.defaultSizeOf(context);

    setState(() => _open = true);
    try {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: '关闭说明',
        barrierColor: Colors.transparent,
        transitionDuration: AkMotion.duration(context, AkMotion.instant),
        pageBuilder: (dialogContext, _, _) => AkControlTheme(
          colors: c,
          defaultSize: defaultSize,
          child: LayoutBuilder(
            builder: (layoutContext, constraints) {
              final mq = MediaQuery.sizeOf(layoutContext);
              final padding = MediaQuery.paddingOf(layoutContext);
              final vw = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : mq.width;
              final vh = constraints.maxHeight.isFinite
                  ? constraints.maxHeight
                  : mq.height;
              final maxPopoverWidth = math.min(
                288.0,
                math.max(180.0, vw - 24.0),
              );
              return Focus(
                autofocus: true,
                skipTraversal: true,
                onKeyEvent: (_, event) {
                  if (event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.escape) {
                    Navigator.of(dialogContext).pop();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: () => Navigator.of(dialogContext).pop(),
                      ),
                    ),
                    CustomSingleChildLayout(
                      delegate: _AkHelpTipPositionDelegate(
                        anchorOffset: anchorOffset,
                        anchorSize: anchorSize,
                        safePadding: padding,
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: maxPopoverWidth,
                            maxHeight: math.max(120.0, vh - 32.0),
                          ),
                          child: Container(
                            decoration: BoxDecoration(
                              color: c.bgSurface,
                              border: Border(
                                top: BorderSide(color: c.borderStrong),
                                right: BorderSide(color: c.borderStrong),
                                bottom: BorderSide(color: c.borderStrong),
                                left: BorderSide(
                                  color: c.accent,
                                  width: AkSpacing.barW,
                                ),
                              ),
                              borderRadius: AkRadius.none,
                              boxShadow: c.shadowLg,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            child: SingleChildScrollView(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (widget.title != null &&
                                      widget.title!.trim().isNotEmpty) ...[
                                    Text(
                                      widget.title!,
                                      style: TextStyle(
                                        fontFamily: AkTypography.sans,
                                        fontSize: AkTypography.sm,
                                        fontWeight: FontWeight.w700,
                                        color: c.fg,
                                        height: 1.35,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                  ],
                                  Text(
                                    widget.message,
                                    style: TextStyle(
                                      fontFamily: AkTypography.sans,
                                      fontSize: AkTypography.sm,
                                      color: c.fgSecondary,
                                      height: 1.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final active = _hovered || _focused || _open;
    return AkTouchTarget(
      child: Focus(
        onFocusChange: (value) {
          if (_focused != value) setState(() => _focused = value);
        },
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.space)) {
            _showPopover();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Semantics(
          button: true,
          label:
              widget.semanticLabel ??
              (widget.title != null ? '${widget.title}说明' : '查看说明'),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _showPopover,
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Icon(
                  Icons.error_outline,
                  size: widget.iconSize,
                  color: active ? c.accent : c.fgMuted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AkHelpTipPositionDelegate extends SingleChildLayoutDelegate {
  const _AkHelpTipPositionDelegate({
    required this.anchorOffset,
    required this.anchorSize,
    required this.safePadding,
  });

  final Offset anchorOffset;
  final Size anchorSize;
  final EdgeInsets safePadding;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(constraints.biggest);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    const gap = 6.0;
    final minLeft = 12.0 + safePadding.left;
    final maxRight = size.width - 12.0 - safePadding.right;
    final minTop = 12.0 + safePadding.top;
    final maxBottom = size.height - 12.0 - safePadding.bottom;

    var left = anchorOffset.dx - 8.0;
    if (left + childSize.width > maxRight) {
      left = maxRight - childSize.width;
    }
    if (left < minLeft) left = minLeft;

    final belowTop = anchorOffset.dy + anchorSize.height + gap;
    final aboveTop = anchorOffset.dy - childSize.height - gap;
    double top;
    if (belowTop + childSize.height <= maxBottom) {
      top = belowTop;
    } else if (aboveTop >= minTop) {
      top = aboveTop;
    } else {
      top = (maxBottom - childSize.height).clamp(minTop, maxBottom);
    }

    return Offset(left, top);
  }

  @override
  bool shouldRelayout(covariant _AkHelpTipPositionDelegate oldDelegate) =>
      anchorOffset != oldDelegate.anchorOffset ||
      anchorSize != oldDelegate.anchorSize ||
      safePadding != oldDelegate.safePadding;
}

/// 直角折叠面板（替代 M3 `Card + ExpansionTile` 及检查器分组折叠）。
class AkAccordion extends StatefulWidget {
  const AkAccordion({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    required this.children,
    this.initiallyExpanded = false,
    this.onExpansionChanged,
    this.contentPadding = const EdgeInsets.all(AkSpacing.s3),
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final List<Widget> children;
  final bool initiallyExpanded;
  final ValueChanged<bool>? onExpansionChanged;
  final EdgeInsetsGeometry contentPadding;

  @override
  State<AkAccordion> createState() => _AkAccordionState();
}

class _AkAccordionState extends State<AkAccordion> {
  late bool _expanded = widget.initiallyExpanded;
  bool _hovered = false;

  @override
  void didUpdateWidget(covariant AkAccordion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initiallyExpanded != oldWidget.initiallyExpanded) {
      _expanded = widget.initiallyExpanded;
    }
  }

  void _toggle() {
    setState(() => _expanded = !_expanded);
    widget.onExpansionChanged?.call(_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border.all(color: c.border),
        borderRadius: AkRadius.none,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggle,
              child: Container(
                constraints: const BoxConstraints(minHeight: 38),
                decoration: BoxDecoration(
                  color: _hovered ? c.bgHover : c.bgSurface2,
                  border: Border(
                    left: BorderSide(
                      color: _expanded ? c.accent : Colors.transparent,
                      width: 3,
                    ),
                    bottom: _expanded
                        ? BorderSide(color: c.borderSubtle)
                        : BorderSide.none,
                  ),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: AkSpacing.s3,
                  vertical: 7,
                ),
                child: Row(
                  children: [
                    Icon(
                      _expanded
                          ? Icons.keyboard_arrow_down
                          : Icons.keyboard_arrow_right,
                      size: 16,
                      color: _expanded ? c.accent : c.fgMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: AkTypography.sans,
                              fontSize: AkTypography.md,
                              fontWeight: FontWeight.w700,
                              color: c.fg,
                            ),
                          ),
                          if (widget.subtitle != null &&
                              widget.subtitle!.isNotEmpty)
                            Text(
                              widget.subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: AkTypography.sans,
                                fontSize: AkTypography.overline,
                                color: c.fgMuted,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (widget.trailing != null) ...[
                      const SizedBox(width: 8),
                      widget.trailing!,
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: widget.contentPadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: widget.children,
              ),
            ),
        ],
      ),
    );
  }
}

/// 4px 直角轨道 + 14px 方形滑块（替代 M3 `Slider`）。
class AkSlider extends StatefulWidget {
  const AkSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.onChangeEnd,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.readout,
  });

  final double value;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final double min;
  final double max;
  final int? divisions;
  final String? readout;

  @override
  State<AkSlider> createState() => _AkSliderState();
}

class _AkSliderState extends State<AkSlider> {
  bool _dragging = false;
  bool _focused = false;

  bool get _enabled => widget.onChanged != null;

  double _valueFromLocal(double dx, double width) {
    final span = math.max(1.0, width - 14);
    final t = ((dx - 7) / span).clamp(0.0, 1.0);
    var v = widget.min + (widget.max - widget.min) * t;
    final div = widget.divisions;
    if (div != null && div > 0) {
      final step = (widget.max - widget.min) / div;
      v = widget.min + ((v - widget.min) / step).round() * step;
    }
    return v.clamp(widget.min, widget.max);
  }

  void _adjust(double delta) {
    if (!_enabled || widget.max <= widget.min) return;
    final range = widget.max - widget.min;
    final step = widget.divisions != null && widget.divisions! > 0
        ? range / widget.divisions!
        : range / 100;
    final raw = (widget.value + delta).clamp(widget.min, widget.max);
    final value = (widget.min + ((raw - widget.min) / step).round() * step)
        .clamp(widget.min, widget.max);
    widget.onChanged?.call(value);
    widget.onChangeEnd?.call(value);
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final ratio = widget.max > widget.min
        ? ((widget.value - widget.min) / (widget.max - widget.min)).clamp(
            0.0,
            1.0,
          )
        : 0.0;

    Widget track = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 160.0;
        final thumbX = ratio * math.max(0.0, width - 14);
        return MouseRegion(
          cursor: _enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.forbidden,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: _enabled
                ? (d) {
                    setState(() => _dragging = true);
                    widget.onChanged?.call(
                      _valueFromLocal(d.localPosition.dx, width),
                    );
                  }
                : null,
            onHorizontalDragUpdate: _enabled
                ? (d) => widget.onChanged?.call(
                    _valueFromLocal(d.localPosition.dx, width),
                  )
                : null,
            onHorizontalDragEnd: _enabled
                ? (_) {
                    setState(() => _dragging = false);
                    widget.onChangeEnd?.call(widget.value);
                  }
                : null,
            onTapDown: _enabled
                ? (d) {
                    final v = _valueFromLocal(d.localPosition.dx, width);
                    widget.onChanged?.call(v);
                    widget.onChangeEnd?.call(v);
                  }
                : null,
            child: SizedBox(
              height: 24,
              width: width,
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    child: Container(height: 4, color: c.bgSurface3),
                  ),
                  Positioned(
                    left: 0,
                    width: thumbX + 7,
                    child: Container(height: 4, color: c.accent),
                  ),
                  Positioned(
                    left: thumbX,
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: _dragging ? c.accent : c.bgInverse,
                        border: Border.all(
                          color: _dragging ? c.accentHover : c.accent,
                          width: 1.5,
                        ),
                        borderRadius: AkRadius.none,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (!_enabled) track = Opacity(opacity: 0.45, child: track);
    final valueText = widget.readout ?? widget.value.toStringAsFixed(2);
    final range = widget.max - widget.min;
    final step = widget.divisions != null && widget.divisions! > 0
        ? range / widget.divisions!
        : range / 100;
    String formatted(double value) => value.toStringAsFixed(2);
    final interactiveTrack = Focus(
      canRequestFocus: _enabled,
      onFocusChange: (focused) {
        if (_focused != focused) setState(() => _focused = focused);
      },
      onKeyEvent: (_, event) {
        if (!_enabled || (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
          return KeyEventResult.ignored;
        }
        switch (event.logicalKey) {
          case LogicalKeyboardKey.arrowRight:
          case LogicalKeyboardKey.arrowUp:
            _adjust(step);
            return KeyEventResult.handled;
          case LogicalKeyboardKey.arrowLeft:
          case LogicalKeyboardKey.arrowDown:
            _adjust(-step);
            return KeyEventResult.handled;
          case LogicalKeyboardKey.home:
            widget.onChanged?.call(widget.min);
            widget.onChangeEnd?.call(widget.min);
            return KeyEventResult.handled;
          case LogicalKeyboardKey.end:
            widget.onChanged?.call(widget.max);
            widget.onChangeEnd?.call(widget.max);
            return KeyEventResult.handled;
          default:
            return KeyEventResult.ignored;
        }
      },
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: _focused && _enabled
              ? Border.all(color: c.borderFocus, width: 2)
              : null,
        ),
        child: track,
      ),
    );

    final slider = Semantics(
      slider: true,
      enabled: _enabled,
      value: valueText,
      increasedValue: formatted(
        (widget.value + step).clamp(widget.min, widget.max),
      ),
      decreasedValue: formatted(
        (widget.value - step).clamp(widget.min, widget.max),
      ),
      onIncrease: _enabled ? () => _adjust(step) : null,
      onDecrease: _enabled ? () => _adjust(-step) : null,
      child: interactiveTrack,
    );
    if (widget.readout == null) return slider;
    return Row(
      children: [
        Expanded(child: slider),
        const SizedBox(width: 8),
        Text(
          widget.readout!,
          style: AkTypography.tabular.copyWith(
            fontSize: AkTypography.sm,
            fontWeight: FontWeight.w600,
            color: c.fgSecondary,
          ),
        ),
      ],
    );
  }
}

/// 直角线性进度条（支持确定进度平滑过渡与不确定进度条）。
class AkProgress extends StatelessWidget {
  const AkProgress({
    super.key,
    required this.value,
    this.semanticsLabel,
    this.height = 3,
    this.color,
  });

  final double? value;
  final String? semanticsLabel;
  final double height;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final fg = color ?? c.accent;
    final target = value;
    final duration = AkMotion.duration(context, AkMotion.fast);

    if (target == null) {
      return Semantics(
        label: semanticsLabel,
        child: LinearProgressIndicator(
          minHeight: height,
          color: fg,
          backgroundColor: c.bgSurface3,
        ),
      );
    }

    Widget bar(double progress) => Semantics(
      label: semanticsLabel,
      value: '${(progress.clamp(0.0, 1.0) * 100).round()}%',
      child: Container(
        height: height,
        color: c.bgSurface3,
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: progress.clamp(0.0, 1.0),
          child: Container(color: fg),
        ),
      ),
    );

    if (duration == Duration.zero) return bar(target);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: target, end: target),
      duration: duration,
      curve: AkMotion.ease,
      builder: (context, progress, _) => bar(progress),
    );
  }
}

/// 菱形涟漪加载器（游戏 loading 同款，替代 M3 `CircularProgressIndicator`）。
class AkSpinner extends StatefulWidget {
  const AkSpinner({
    super.key,
    this.size = 24,
    this.color,
    this.semanticsLabel = '加载中',
  });

  final double size;
  final Color? color;
  final String? semanticsLabel;

  @override
  State<AkSpinner> createState() => _AkSpinnerState();
}

class _AkSpinnerState extends State<AkSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _controller.value = 0.35;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.color ?? AkControlTheme.colorsOf(context).accent;
    return Semantics(
      label: widget.semanticsLabel,
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => CustomPaint(
            painter: _DiamondSpinnerPainter(
              color: c,
              progress: _controller.value,
            ),
          ),
        ),
      ),
    );
  }
}

class _DiamondSpinnerPainter extends CustomPainter {
  const _DiamondSpinnerPainter({required this.color, required this.progress});

  final Color color;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseSide = size.shortestSide * 0.34;
    final rippleSide =
        size.shortestSide * (0.42 + 0.48 * Curves.easeOut.transform(progress));
    final rippleAlpha = (1.0 - Curves.easeIn.transform(progress)).clamp(
      0.0,
      1.0,
    );

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(math.pi / 4);

    final innerPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(
      Rect.fromCenter(center: Offset.zero, width: baseSide, height: baseSide),
      innerPaint,
    );

    final outerPaint = Paint()
      ..color = color.withValues(alpha: rippleAlpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    canvas.drawRect(
      Rect.fromCenter(
        center: Offset.zero,
        width: rippleSide,
        height: rippleSide,
      ),
      outerPaint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DiamondSpinnerPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.progress != progress;
}

/// 直角骨架屏占位块。
class AkSkeleton extends StatelessWidget {
  const AkSkeleton({super.key, this.width = double.infinity, this.height = 14});

  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Container(width: width, height: height, color: c.bgSurface2);
  }
}

/// 脉冲信号灯：运行态在实心圆点外扩散一圈低对比度涟漪，尊重系统「减少动画」。
class AkPulseDot extends StatefulWidget {
  const AkPulseDot({
    super.key,
    required this.color,
    this.size = 8,
    this.active = false,
  });

  final Color color;
  final double size;
  final bool active;

  @override
  State<AkPulseDot> createState() => _AkPulseDotState();
}

class _AkPulseDotState extends State<AkPulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(AkPulseDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _syncAnimation();
  }

  void _syncAnimation() {
    if (!widget.active || MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _controller.value = 0;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    if (!widget.active) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
      );
    }
    return SizedBox(
      width: size,
      height: size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) => CustomPaint(
          painter: _PulseDotPainter(
            color: widget.color,
            progress: _controller.value,
          ),
        ),
      ),
    );
  }
}

class _PulseDotPainter extends CustomPainter {
  const _PulseDotPainter({required this.color, required this.progress});

  final Color color;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseRadius = size.shortestSide / 2;
    if (progress > 0) {
      final rippleRadius =
          baseRadius * (1 + 1.05 * Curves.easeOut.transform(progress));
      final rippleAlpha = (0.55 * (1 - Curves.easeIn.transform(progress)))
          .clamp(0.0, 1.0);
      canvas.drawCircle(
        center,
        rippleRadius,
        Paint()
          ..color = color.withValues(alpha: rippleAlpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
    }
    canvas.drawCircle(
      center,
      baseRadius,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(_PulseDotPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.progress != progress;
}

/// 直角扫描光轨：用于表示未知时长的持续处理中，尊重系统「减少动画」。
class AkScanBar extends StatefulWidget {
  const AkScanBar({
    super.key,
    this.height = 2,
    this.color,
    this.backgroundColor,
    this.runnerFraction = 0.28,
  });

  final double height;
  final Color? color;
  final Color? backgroundColor;
  final double runnerFraction;

  @override
  State<AkScanBar> createState() => _AkScanBarState();
}

class _AkScanBarState extends State<AkScanBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _controller.value = 0.45;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final fg = widget.color ?? c.accent;
    final bg = widget.backgroundColor ?? c.bgSurface3;
    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => CustomPaint(
            painter: _ScanBarPainter(
              color: fg,
              backgroundColor: bg,
              progress: _controller.value,
              runnerFraction: widget.runnerFraction,
            ),
          ),
        ),
      ),
    );
  }
}

class _ScanBarPainter extends CustomPainter {
  const _ScanBarPainter({
    required this.color,
    required this.backgroundColor,
    required this.progress,
    required this.runnerFraction,
  });

  final Color color;
  final Color backgroundColor;
  final double progress;
  final double runnerFraction;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.drawRect(Offset.zero & size, Paint()..color = backgroundColor);
    final runnerWidth = size.width * runnerFraction.clamp(0.1, 0.8);
    final startX = -runnerWidth + (size.width + runnerWidth) * progress;
    final rect = Rect.fromLTWH(startX, 0, runnerWidth, size.height);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [
            color.withValues(alpha: 0.0),
            color.withValues(alpha: 0.85),
            color,
          ],
          stops: const [0.0, 0.72, 1.0],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_ScanBarPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.backgroundColor != backgroundColor ||
      oldDelegate.progress != progress ||
      oldDelegate.runnerFraction != runnerFraction;
}
