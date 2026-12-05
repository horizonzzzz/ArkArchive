import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_controls.dart';

/// 紧凑列表项（替代 M3 `ListTile` / `SwitchListTile` / `CheckboxListTile`）。
///
/// 单行 38–42px，双行 52–56px；hover 半透明叠加，选中态显示左侧青色边线。
class AkListItem extends StatefulWidget {
  const AkListItem({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.selected = false,
    this.enabled = true,
    this.dense = false,
    this.padding,
    this.backgroundColor,
    this.showBottomBorder = false,
  });

  /// 开关组合行（替代 M3 `SwitchListTile`）。
  factory AkListItem.switchTile({
    Key? key,
    required String title,
    String? subtitle,
    Widget? leading,
    required bool value,
    required ValueChanged<bool>? onChanged,
    bool compact = false,
    EdgeInsetsGeometry? padding,
    bool showBottomBorder = false,
  }) => AkListItem(
    key: key,
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    leading: leading,
    trailing: AkSwitch(
      value: value,
      onChanged: onChanged,
      compact: compact,
      semanticLabel: title,
    ),
    enabled: onChanged != null,
    onTap: onChanged == null ? null : () => onChanged(!value),
    padding: padding,
    showBottomBorder: showBottomBorder,
  );

  /// 勾选组合行（替代 M3 `CheckboxListTile`）。
  factory AkListItem.checkboxTile({
    Key? key,
    required String title,
    String? subtitle,
    Widget? trailing,
    required bool? value,
    required ValueChanged<bool?>? onChanged,
    bool tristate = false,
    EdgeInsetsGeometry? padding,
    bool showBottomBorder = false,
  }) => AkListItem(
    key: key,
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    leading: AkCheckbox(
      value: value,
      onChanged: onChanged,
      tristate: tristate,
      semanticLabel: title,
    ),
    trailing: trailing,
    enabled: onChanged != null,
    onTap: onChanged == null
        ? null
        : () {
            if (tristate) {
              onChanged(switch (value) {
                false => true,
                true => null,
                null => false,
              });
            } else {
              onChanged(!(value ?? false));
            }
          },
    padding: padding,
    showBottomBorder: showBottomBorder,
  );

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected;
  final bool enabled;
  final bool dense;
  final EdgeInsetsGeometry? padding;
  final Color? backgroundColor;
  final bool showBottomBorder;

  @override
  State<AkListItem> createState() => _AkListItemState();
}

class _AkListItemState extends State<AkListItem> {
  bool _hovered = false;

  bool get _interactive =>
      widget.enabled && (widget.onTap != null || widget.onLongPress != null);

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final hasSubtitle = widget.subtitle != null;
    final minHeight = widget.dense
        ? (hasSubtitle ? 46.0 : 34.0)
        : (hasSubtitle ? AkSizing.listItemDouble : AkSizing.listItemSingle);
    final bg = widget.selected
        ? c.accentSubtle
        : (_hovered && _interactive
              ? c.bgHover
              : (widget.backgroundColor ?? Colors.transparent));

    Widget row = AnimatedContainer(
      duration: AkMotion.duration(context, AkMotion.instant),
      constraints: BoxConstraints(minHeight: minHeight),
      decoration: BoxDecoration(
        color: bg,
        border: Border(
          left: BorderSide(
            color: widget.selected ? c.accent : Colors.transparent,
            width: 3,
          ),
          bottom: widget.showBottomBorder
              ? BorderSide(color: c.borderSubtle)
              : BorderSide.none,
        ),
      ),
      padding:
          widget.padding ??
          EdgeInsets.symmetric(
            horizontal: AkSpacing.s3,
            vertical: hasSubtitle ? 7 : 6,
          ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (widget.leading != null) ...[
            IconTheme.merge(
              data: IconThemeData(
                size: 18,
                color: widget.selected ? c.accent : c.fgSecondary,
              ),
              child: widget.leading!,
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                DefaultTextStyle.merge(
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.md,
                    fontWeight: widget.selected
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: widget.enabled
                        ? (widget.selected ? c.accent : c.fg)
                        : c.fgDisabled,
                    height: 1.3,
                  ),
                  child: widget.title,
                ),
                if (widget.subtitle != null) ...[
                  const SizedBox(height: 2),
                  DefaultTextStyle.merge(
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      color: widget.enabled ? c.fgMuted : c.fgDisabled,
                      height: 1.4,
                    ),
                    child: widget.subtitle!,
                  ),
                ],
              ],
            ),
          ),
          if (widget.trailing != null) ...[
            const SizedBox(width: 10),
            widget.trailing!,
          ],
        ],
      ),
    );

    if (!widget.enabled) row = Opacity(opacity: 0.45, child: row);

    return MouseRegion(
      cursor: _interactive
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onTap : null,
        onLongPress: widget.enabled ? widget.onLongPress : null,
        child: row,
      ),
    );
  }
}
