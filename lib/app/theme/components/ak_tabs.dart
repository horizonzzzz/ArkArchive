import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_decor.dart';

/// Tab 视觉形态。
enum AkTabStyle {
  /// 34px 下划线形态（选中项左上角标三角 + 底部 3px 青线）。
  underline,

  /// 28px 黑白反转块形态（底部 2px 前景线）。
  block,

  /// 紧凑胶囊/标签形态。
  pill,
}

/// Tab 条目定义。
class AkTabItem {
  const AkTabItem({
    this.key,
    required this.label,
    this.icon,
    this.badge,
  });

  final Key? key;
  final String label;
  final IconData? icon;
  final String? badge;
}

/// 自实现 TabBar（替代 M3 `TabBar`）。
class AkTabs extends StatelessWidget {
  const AkTabs({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
    this.style = AkTabStyle.underline,
    this.scrollable = true,
    this.expand = false,
  });

  final List<AkTabItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final AkTabStyle style;
  final bool scrollable;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final isBlock = style == AkTabStyle.block;
    final height = isBlock
        ? AkSizing.tabBlockHeight
        : AkSizing.tabUnderlineHeight;

    final children = <Widget>[
      for (int i = 0; i < items.length; i++)
        _AkTabButton(
          key: items[i].key,
          item: items[i],
          selected: i == selectedIndex,
          style: style,
          height: height,
          onTap: () => onSelected(i),
        ),
    ];

    Widget row;
    if (expand && !scrollable) {
      row = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final child in children) Expanded(child: child)],
      );
    } else if (scrollable) {
      row = SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (int i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(width: 2),
              children[i],
            ],
          ],
        ),
      );
    } else {
      row = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(width: 2),
            children[i],
          ],
        ],
      );
    }

    return Container(
      constraints: BoxConstraints(minHeight: height),
      decoration: BoxDecoration(
        border: style == AkTabStyle.pill
            ? null
            : Border(
                bottom: BorderSide(
                  color: isBlock ? c.fg : c.border,
                  width: isBlock ? 2 : 1,
                ),
              ),
      ),
      child: row,
    );
  }
}

class _AkTabButton extends StatefulWidget {
  const _AkTabButton({
    super.key,
    required this.item,
    required this.selected,
    required this.style,
    required this.height,
    required this.onTap,
  });

  final AkTabItem item;
  final bool selected;
  final AkTabStyle style;
  final double height;
  final VoidCallback onTap;

  @override
  State<_AkTabButton> createState() => _AkTabButtonState();
}

class _AkTabButtonState extends State<_AkTabButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final selected = widget.selected;

    Color bg;
    Color fg;
    Border? border;
    switch (widget.style) {
      case AkTabStyle.underline:
        bg = _hovered ? c.bgHover : Colors.transparent;
        fg = selected ? c.accent : (_hovered ? c.fg : c.fgMuted);
        border = Border(
          bottom: BorderSide(
            color: selected ? c.accent : Colors.transparent,
            width: 3,
          ),
        );
      case AkTabStyle.block:
        bg = selected
            ? c.bgInverse
            : (_hovered ? c.bgSurface3 : c.bgSurface2);
        fg = selected ? c.fgInverse : c.fgSecondary;
        border = null;
      case AkTabStyle.pill:
        bg = selected
            ? c.accent
            : (_hovered ? c.bgHover : c.bgSurface2);
        fg = selected ? c.accentFg : c.fgSecondary;
        border = Border.all(
          color: selected ? c.accent : c.border,
        );
    }

    return Semantics(
      button: true,
      selected: selected,
      label: widget.item.label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AkMotion.duration(context, AkMotion.fast),
            constraints: BoxConstraints(minHeight: widget.height),
            decoration: BoxDecoration(
              color: bg,
              border: border,
              borderRadius: AkRadius.none,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (selected && widget.style == AkTabStyle.underline)
                  Positioned(
                    left: 0,
                    top: 0,
                    child: AkCornerMark(size: 6, color: c.accent),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.item.icon != null) ...[
                        Icon(widget.item.icon, size: 15, color: fg),
                        const SizedBox(width: 5),
                      ],
                      Text(
                        widget.item.label,
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: widget.style == AkTabStyle.block
                              ? AkTypography.sm
                              : AkTypography.md,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w600,
                          color: fg,
                        ),
                      ),
                      if (widget.item.badge != null) ...[
                        const SizedBox(width: 5),
                        Text(
                          widget.item.badge!,
                          style: AkTypography.tacticalCode.copyWith(
                            fontSize: 10,
                            color: selected ? fg : c.fgMuted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 分段选项定义。
class AkSegment<T> {
  const AkSegment({
    required this.value,
    required this.label,
    this.key,
    this.icon,
    this.tooltip,
    this.trailing,
  });

  final T value;
  final String label;
  final Key? key;
  final IconData? icon;
  final String? tooltip;
  final Widget? trailing;
}

/// 30px 细框直角分段控件（替代 M3 `SegmentedButton`）。
class AkSegmentedControl<T> extends StatelessWidget {
  const AkSegmentedControl({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.height = AkSizing.segmentedHeight,
    this.expand = false,
  });

  final List<AkSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onChanged;
  final double height;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final items = <Widget>[
      for (int i = 0; i < segments.length; i++)
        _AkSegmentTile<T>(
          key: segments[i].key,
          segment: segments[i],
          selected: segments[i].value == selected,
          showLeftBorder: i > 0,
          height: height,
          onTap: () => onChanged(segments[i].value),
        ),
    ];

    return Container(
      constraints: BoxConstraints(minHeight: height),
      decoration: BoxDecoration(
        border: Border.all(color: c.borderStrong),
        borderRadius: AkRadius.none,
      ),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: expand
            ? [for (final item in items) Expanded(child: item)]
            : items,
      ),
    );
  }
}

class _AkSegmentTile<T> extends StatefulWidget {
  const _AkSegmentTile({
    super.key,
    required this.segment,
    required this.selected,
    required this.showLeftBorder,
    required this.height,
    required this.onTap,
  });

  final AkSegment<T> segment;
  final bool selected;
  final bool showLeftBorder;
  final double height;
  final VoidCallback onTap;

  @override
  State<_AkSegmentTile<T>> createState() => _AkSegmentTileState<T>();
}

class _AkSegmentTileState<T> extends State<_AkSegmentTile<T>> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final selected = widget.selected;
    final bg = selected
        ? c.accent
        : (_hovered ? c.bgHover : Colors.transparent);
    final fg = selected ? c.accentFg : (_hovered ? c.fg : c.fgMuted);

    Widget tile = Semantics(
      button: true,
      selected: selected,
      label: widget.segment.label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AkMotion.duration(context, AkMotion.fast),
            height: widget.height,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bg,
              border: widget.showLeftBorder
                  ? Border(left: BorderSide(color: c.border))
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.segment.icon != null) ...[
                  Icon(widget.segment.icon, size: 14, color: fg),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    widget.segment.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      fontWeight: FontWeight.w600,
                      color: fg,
                      height: 1.1,
                    ),
                  ),
                ),
                if (widget.segment.trailing != null) ...[
                  const SizedBox(width: 6),
                  widget.segment.trailing!,
                ],
              ],
            ),
          ),
        ),
      ),
    );
    if (widget.segment.tooltip != null) {
      tile = Tooltip(message: widget.segment.tooltip!, child: tile);
    }
    return tile;
  }
}
