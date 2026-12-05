import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_touch_target.dart';
import 'ak_decor.dart';

/// 按钮 7 种语义变体。
enum AkButtonVariant {
  /// 日常默认按钮（surface-2 + border-strong）。
  standard,

  /// 主动作（一处一枚，accent 实底）。
  primary,

  /// 强动作反相按钮（游戏 btn_on：暗白/亮深墨）。
  contrast,

  /// 青色描边按钮。
  outline,

  /// 幽灵透明按钮（工具栏密集动作）。
  ghost,

  /// 危险实底按钮（`#711111`，可叠斜纹）。
  danger,

  /// 正文内次要文字链接按钮。
  link,
}

/// 统一全状态矩阵与紧凑尺寸（24/28/32/38px）的自实现按钮。
///
/// 遵循方舟状态语言：
/// - Hover：语义底色切换或半透明叠加（primary 附加 3px 淡青外圈）
/// - Pressed：物理下沉 `translateY(1px)`，无 M3 水波纹
/// - Focus：2px 实线 `borderFocus` 外环（offset 2px）
/// - Disabled：`Opacity(0.45)` + `fgDisabled`
/// - Loading：保留原按钮宽高（文字透明 + 居中转圈）
class AkButton extends StatefulWidget {
  const AkButton({
    super.key,
    required this.onPressed,
    this.label,
    this.child,
    this.icon,
    this.trailingIcon,
    this.variant = AkButtonVariant.standard,
    this.size,
    this.loading = false,
    this.stripes = false,
    this.selected = false,
    this.expand = false,
    this.tooltip,
    this.semanticLabel,
    this.padding,
    this.focusNode,
    this.autofocus = false,
  }) : assert(
         label != null || child != null || icon != null,
         'AkButton requires label, child, or icon',
       );

  final VoidCallback? onPressed;
  final String? label;
  final Widget? child;
  final IconData? icon;
  final IconData? trailingIcon;
  final AkButtonVariant variant;
  final AkControlSize? size;
  final bool loading;
  final bool stripes;
  final bool selected;
  final bool expand;
  final String? tooltip;
  final String? semanticLabel;
  final EdgeInsetsGeometry? padding;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  State<AkButton> createState() => _AkButtonState();
}

class _AkButtonState extends State<AkButton> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  bool get _enabled => widget.onPressed != null && !widget.loading;

  void _trigger() {
    if (_enabled) widget.onPressed?.call();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AkControlTheme.colorsOf(context);
    final size = widget.size ?? AkControlTheme.defaultSizeOf(context);
    final isLink = widget.variant == AkButtonVariant.link;
    final minHeight = isLink ? 0.0 : AkSizing.buttonHeight(size);
    final fontSize = AkSizing.buttonFontSize(size);
    final iconSize = AkSizing.buttonIconSize(size);
    final hPad = isLink ? 0.0 : AkSizing.buttonHorizontalPadding(size);
    final gap = size == AkControlSize.xs ? 4.0 : 6.0;

    final resolved = _resolveColors(colors);
    final animDuration = AkMotion.duration(context, AkMotion.fast);

    Widget content = Row(
      mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.icon != null)
          Icon(widget.icon, size: iconSize, color: resolved.fg),
        if (widget.icon != null &&
            (widget.label != null || widget.child != null))
          SizedBox(width: gap),
        if (widget.child != null)
          Flexible(
            child: DefaultTextStyle.merge(
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: fontSize,
                fontWeight: size == AkControlSize.lg
                    ? FontWeight.w700
                    : FontWeight.w600,
                color: resolved.fg,
                height: 1.15,
                decoration: isLink && _hovered
                    ? TextDecoration.underline
                    : TextDecoration.none,
              ),
              child: IconTheme.merge(
                data: IconThemeData(size: iconSize, color: resolved.fg),
                child: widget.child!,
              ),
            ),
          )
        else if (widget.label != null)
          Flexible(
            child: Text(
              widget.label!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: fontSize,
                fontWeight: size == AkControlSize.lg
                    ? FontWeight.w700
                    : FontWeight.w600,
                color: resolved.fg,
                height: 1.15,
                decoration: isLink && _hovered
                    ? TextDecoration.underline
                    : TextDecoration.none,
              ),
            ),
          ),
        if (widget.trailingIcon != null) ...[
          SizedBox(width: gap),
          Icon(widget.trailingIcon, size: iconSize, color: resolved.fg),
        ],
      ],
    );

    if (widget.loading) {
      content = Stack(
        alignment: Alignment.center,
        children: [
          Opacity(opacity: 0, child: content),
          SizedBox(
            width: 13,
            height: 13,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: resolved.fg,
            ),
          ),
        ],
      );
    }

    Widget box = AnimatedContainer(
      duration: animDuration,
      curve: AkMotion.ease,
      constraints: BoxConstraints(minHeight: minHeight),
      decoration: BoxDecoration(
        color: resolved.bg,
        border: isLink ? null : Border.all(color: resolved.border, width: 1),
        borderRadius: AkRadius.none,
        boxShadow:
            widget.variant == AkButtonVariant.primary && _hovered && _enabled
            ? colors.shadowAccent
            : null,
      ),
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          if (widget.stripes)
            Positioned.fill(
              child: CustomPaint(
                painter: AkHatchPainter(
                  color: widget.variant == AkButtonVariant.danger
                      ? const Color(0x1AFFFFFF)
                      : colors.stripeColor,
                ),
              ),
            ),
          Padding(
            padding:
                widget.padding ??
                EdgeInsets.symmetric(
                  horizontal: hPad,
                  vertical: isLink ? 2 : 0,
                ),
            child: content,
          ),
          if (widget.selected)
            Positioned(
              left: 0,
              top: 0,
              child: AkCornerMark(
                size: 6,
                color: widget.variant == AkButtonVariant.primary
                    ? colors.accentFg
                    : colors.accent,
              ),
            ),
        ],
      ),
    );

    if (_focused && _enabled) {
      box = Stack(
        clipBehavior: Clip.none,
        children: [
          box,
          Positioned(
            left: -4,
            top: -4,
            right: -4,
            bottom: -4,
            child: IgnorePointer(
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: Border.all(color: colors.borderFocus, width: 2),
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (_pressed && _enabled && !isLink) {
      box = Transform.translate(offset: const Offset(0, 1), child: box);
    }

    if (!widget.loading && widget.onPressed == null) {
      box = Opacity(opacity: 0.45, child: box);
    }

    Widget interactive = Semantics(
      button: true,
      enabled: _enabled,
      selected: widget.selected,
      label: widget.semanticLabel ?? widget.label ?? widget.tooltip,
      child: FocusableActionDetector(
        enabled: _enabled,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        mouseCursor: _enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.forbidden,
        onShowHoverHighlight: (v) {
          if (_hovered != v) setState(() => _hovered = v);
        },
        onShowFocusHighlight: (v) {
          if (_focused != v) setState(() => _focused = v);
        },
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _trigger();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: _enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: _enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: _enabled ? () => setState(() => _pressed = false) : null,
          onTap: _enabled ? _trigger : null,
          child: Padding(
            padding: EdgeInsets.all(AkSizing.touchExpandPad),
            child: box,
          ),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      interactive = Tooltip(message: widget.tooltip!, child: interactive);
    }

    return AkTouchTarget(child: interactive);
  }

  ({Color bg, Color fg, Color border}) _resolveColors(AkSemantic c) {
    final disabled = widget.onPressed == null && !widget.loading;
    final active = (_hovered || _pressed) && _enabled;

    if (widget.selected &&
        (widget.variant == AkButtonVariant.standard ||
            widget.variant == AkButtonVariant.ghost)) {
      return (bg: c.accentSubtle, fg: c.accent, border: c.accent);
    }

    switch (widget.variant) {
      case AkButtonVariant.standard:
        return (
          bg: active ? c.bgSurface3 : c.bgSurface2,
          fg: disabled ? c.fgDisabled : c.fg,
          border: active ? c.fgMuted : c.borderStrong,
        );
      case AkButtonVariant.primary:
        return (
          bg: active ? c.accentHover : c.accent,
          fg: c.accentFg,
          border: active ? c.accentHover : c.accent,
        );
      case AkButtonVariant.contrast:
        return (
          bg: active ? c.fgSecondary : c.bgInverse,
          fg: c.fgInverse,
          border: active ? c.fgSecondary : c.bgInverse,
        );
      case AkButtonVariant.outline:
        return (
          bg: active ? c.accentSubtle : Colors.transparent,
          fg: disabled ? c.fgDisabled : c.accent,
          border: c.accent,
        );
      case AkButtonVariant.ghost:
        return (
          bg: active ? c.bgHover : Colors.transparent,
          fg: disabled ? c.fgDisabled : (active ? c.fg : c.fgSecondary),
          border: Colors.transparent,
        );
      case AkButtonVariant.danger:
        return (
          bg: active ? c.dangerSolidHover : c.dangerSolid,
          fg: const Color(0xFFFFFFFF),
          border: active ? c.dangerSolidHover : c.dangerSolid,
        );
      case AkButtonVariant.link:
        return (
          bg: Colors.transparent,
          fg: disabled ? c.fgDisabled : (active ? c.linkHover : c.link),
          border: Colors.transparent,
        );
    }
  }
}

/// 紧凑方形图标按钮（sm 28 / md 32 / lg 36）。
class AkIconButton extends StatefulWidget {
  const AkIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.semanticLabel,
    this.variant = AkButtonVariant.ghost,
    this.size,
    this.iconSize,
    this.selected = false,
    this.color,
    this.focusNode,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final String? semanticLabel;
  final AkButtonVariant variant;
  final AkControlSize? size;
  final double? iconSize;
  final bool selected;
  final Color? color;
  final FocusNode? focusNode;

  @override
  State<AkIconButton> createState() => _AkIconButtonState();
}

class _AkIconButtonState extends State<AkIconButton> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  bool get _enabled => widget.onPressed != null;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final size = widget.size ?? AkControlTheme.defaultSizeOf(context);
    final boxSize = AkSizing.iconButtonSize(size);
    final icSize = widget.iconSize ?? AkSizing.buttonIconSize(size);
    final active = (_hovered || _pressed) && _enabled;

    Color bg;
    Color fg;
    Color border;
    if (widget.selected) {
      bg = c.accentSubtle;
      fg = widget.color ?? c.accent;
      border = c.accent;
    } else {
      switch (widget.variant) {
        case AkButtonVariant.standard:
          bg = active ? c.bgSurface3 : c.bgSurface2;
          fg = widget.color ?? c.fg;
          border = active ? c.fgMuted : c.borderStrong;
        case AkButtonVariant.primary:
          bg = active ? c.accentHover : c.accent;
          fg = widget.color ?? c.accentFg;
          border = bg;
        case AkButtonVariant.contrast:
          bg = active ? c.fgSecondary : c.bgInverse;
          fg = widget.color ?? c.fgInverse;
          border = bg;
        case AkButtonVariant.outline:
          bg = active ? c.accentSubtle : Colors.transparent;
          fg = widget.color ?? c.accent;
          border = c.accent;
        case AkButtonVariant.danger:
          bg = active ? c.dangerSolidHover : c.dangerSolid;
          fg = widget.color ?? const Color(0xFFFFFFFF);
          border = bg;
        case AkButtonVariant.ghost:
        case AkButtonVariant.link:
          bg = active ? c.bgHover : Colors.transparent;
          fg = widget.color ?? (active ? c.fg : c.fgSecondary);
          border = Colors.transparent;
      }
    }
    if (!_enabled) fg = c.fgDisabled;

    Widget visual = AnimatedContainer(
      duration: AkMotion.duration(context, AkMotion.fast),
      curve: AkMotion.ease,
      width: boxSize,
      height: boxSize,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(
          color: _focused && _enabled ? c.borderFocus : border,
          width: _focused && _enabled ? 2 : 1,
        ),
        borderRadius: AkRadius.none,
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(widget.icon, size: icSize, color: fg),
          if (widget.selected)
            Positioned(
              left: 0,
              top: 0,
              child: AkCornerMark(size: 5, color: c.accent),
            ),
        ],
      ),
    );

    if (_pressed && _enabled) {
      visual = Transform.translate(offset: const Offset(0, 1), child: visual);
    }
    if (!_enabled) {
      visual = Opacity(opacity: 0.45, child: visual);
    }

    Widget result = Semantics(
      button: true,
      enabled: _enabled,
      selected: widget.selected,
      label: widget.semanticLabel ?? widget.tooltip,
      child: FocusableActionDetector(
        enabled: _enabled,
        focusNode: widget.focusNode,
        mouseCursor: _enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.forbidden,
        onShowHoverHighlight: (v) {
          if (_hovered != v) setState(() => _hovered = v);
        },
        onShowFocusHighlight: (v) {
          if (_focused != v) setState(() => _focused = v);
        },
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: _enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: _enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: _enabled ? () => setState(() => _pressed = false) : null,
          onTap: widget.onPressed,
          child: Padding(
            padding: EdgeInsets.all(AkSizing.touchExpandPad),
            child: visual,
          ),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      result = Tooltip(message: widget.tooltip!, child: result);
    }
    return AkTouchTarget(child: result);
  }
}
