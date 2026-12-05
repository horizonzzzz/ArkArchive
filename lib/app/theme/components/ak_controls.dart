import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_touch_target.dart';

/// 直角轨道开关（md 34×18px，方钮 12×12；sm 28×16px，方钮 10×10）。
class AkSwitch extends StatefulWidget {
  const AkSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.compact = false,
    this.label,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool compact;
  final String? label;
  final String? semanticLabel;

  @override
  State<AkSwitch> createState() => _AkSwitchState();
}

class _AkSwitchState extends State<AkSwitch> {
  bool _focused = false;

  bool get _enabled => widget.onChanged != null;

  void _toggle() {
    if (_enabled) widget.onChanged?.call(!widget.value);
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final w = widget.compact ? AkSizing.switchWidthSm : AkSizing.switchWidthMd;
    final h = widget.compact
        ? AkSizing.switchHeightSm
        : AkSizing.switchHeightMd;
    final knob = widget.compact ? AkSizing.switchKnobSm : AkSizing.switchKnobMd;
    final pad = (h - knob) / 2;
    final duration = AkMotion.duration(context, AkMotion.fast);

    Widget track = AnimatedContainer(
      duration: duration,
      curve: AkMotion.ease,
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: widget.value ? c.toggleOn : c.fgMuted,
        borderRadius: AkRadius.none,
        border: _focused && _enabled
            ? Border.all(color: c.borderFocus, width: 1.5)
            : null,
      ),
      child: Stack(
        children: [
          AnimatedPositioned(
            duration: duration,
            curve: AkMotion.ease,
            top: pad,
            left: widget.value ? (w - knob - pad) : pad,
            child: Container(
              width: knob,
              height: knob,
              color: const Color(0xFFFFFFFF),
            ),
          ),
        ],
      ),
    );

    if (widget.label != null) {
      track = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          track,
          const SizedBox(width: 8),
          Text(
            widget.label!,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.md,
              color: _enabled ? c.fg : c.fgDisabled,
            ),
          ),
        ],
      );
    }

    if (!_enabled) track = Opacity(opacity: 0.45, child: track);

    return AkTouchTarget(
      child: Semantics(
        toggled: widget.value,
        enabled: _enabled,
        label: widget.semanticLabel ?? widget.label,
        child: FocusableActionDetector(
          enabled: _enabled,
          mouseCursor: _enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.forbidden,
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
                _toggle();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _enabled ? _toggle : null,
            child: Padding(
              padding: EdgeInsets.all(AkSizing.touchExpandPad),
              child: track,
            ),
          ),
        ),
      ),
    );
  }
}

/// 16×16px 直角勾选框（支持三态 indeterminate，无 M3 48px 占位膨胀）。
class AkCheckbox extends StatefulWidget {
  const AkCheckbox({
    super.key,
    required this.value,
    required this.onChanged,
    this.tristate = false,
    this.label,
    this.semanticLabel,
  });

  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final bool tristate;
  final String? label;
  final String? semanticLabel;

  @override
  State<AkCheckbox> createState() => _AkCheckboxState();
}

class _AkCheckboxState extends State<AkCheckbox> {
  bool _hovered = false;
  bool _focused = false;

  bool get _enabled => widget.onChanged != null;

  void _toggle() {
    if (!_enabled) return;
    if (widget.tristate) {
      final next = switch (widget.value) {
        false => true,
        true => null,
        null => false,
      };
      widget.onChanged?.call(next);
    } else {
      widget.onChanged?.call(!(widget.value ?? false));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final checked = widget.value == true;
    final indeterminate = widget.value == null;
    final active = checked || indeterminate;

    Widget box = AnimatedContainer(
      duration: AkMotion.duration(context, AkMotion.fast),
      width: AkSizing.checkboxSize,
      height: AkSizing.checkboxSize,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: active ? c.accent : (_hovered ? c.bgHover : Colors.transparent),
        border: Border.all(
          color: _focused && _enabled
              ? c.borderFocus
              : (active ? c.accent : (_hovered ? c.fgMuted : c.borderStrong)),
          width: _focused && _enabled ? 2 : 1.5,
        ),
        borderRadius: AkRadius.none,
      ),
      child: checked
          ? Icon(Icons.check, size: 12, color: c.accentFg)
          : indeterminate
          ? Container(width: 8, height: 2, color: c.accentFg)
          : null,
    );

    if (widget.label != null) {
      box = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          box,
          const SizedBox(width: 8),
          Text(
            widget.label!,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.md,
              color: _enabled ? c.fg : c.fgDisabled,
            ),
          ),
        ],
      );
    }
    if (!_enabled) box = Opacity(opacity: 0.45, child: box);

    return AkTouchTarget(
      child: Semantics(
        checked: checked,
        mixed: indeterminate,
        enabled: _enabled,
        label: widget.semanticLabel ?? widget.label,
        child: FocusableActionDetector(
          enabled: _enabled,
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
                _toggle();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _enabled ? _toggle : null,
            child: Padding(
              padding: EdgeInsets.all(AkSizing.touchExpandPad),
              child: box,
            ),
          ),
        ),
      ),
    );
  }
}

/// 16×16px 语义圆形单选钮（规范允许的有语义圆形）。
class AkRadio<T> extends StatelessWidget {
  const AkRadio({
    super.key,
    required this.value,
    required this.groupValue,
    required this.onChanged,
    this.label,
  });

  final T value;
  final T? groupValue;
  final ValueChanged<T>? onChanged;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final selected = value == groupValue;
    final enabled = onChanged != null;

    Widget dot = Container(
      width: AkSizing.radioSize,
      height: AkSizing.radioSize,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? c.accent : c.borderStrong,
          width: 1.5,
        ),
      ),
      child: selected
          ? Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: c.accent,
              ),
            )
          : null,
    );

    if (label != null) {
      dot = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          dot,
          const SizedBox(width: 8),
          Text(
            label!,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.md,
              color: enabled ? c.fg : c.fgDisabled,
            ),
          ),
        ],
      );
    }
    if (!enabled) dot = Opacity(opacity: 0.45, child: dot);

    return AkTouchTarget(
      child: Semantics(
        inMutuallyExclusiveGroup: true,
        checked: selected,
        enabled: enabled,
        label: label,
        child: MouseRegion(
          cursor: enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.forbidden,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: enabled ? () => onChanged!(value) : null,
            child: Padding(
              padding: EdgeInsets.all(AkSizing.touchExpandPad),
              child: dot,
            ),
          ),
        ),
      ),
    );
  }
}
