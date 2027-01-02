import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_decor.dart';

/// 桌面端侧栏主导航下的二级子频道条目。
class AkNavSubItem {
  const AkNavSubItem({
    this.key,
    required this.id,
    required this.label,
    this.icon,
  });

  final Key? key;
  final String id;
  final String label;
  final IconData? icon;
}

/// 主导航目的地定义，桌面端 [AkSideNav] 与移动端 [AkBottomNav] 共享。
class AkNavDestination {
  const AkNavDestination({
    required this.icon,
    this.selectedIcon,
    required this.label,
    this.code,
    this.badgeCount = 0,
    this.subItems = const <AkNavSubItem>[],
  });

  final IconData icon;
  final IconData? selectedIcon;
  final String label;
  final String? code;
  final int badgeCount;
  final List<AkNavSubItem> subItems;
}

/// 桌面端左侧固定边栏（216px 宽，左边线 + 右上角标三角选中，支持主项下二级子菜单）。
class AkSideNav extends StatelessWidget {
  const AkSideNav({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
    this.selectedSubId,
    this.onSubSelected,
    this.header,
    this.footer,
    this.width = AkSizing.sideNavWidth,
  });

  final List<AkNavDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final String? selectedSubId;
  final ValueChanged<String>? onSubSelected;
  final Widget? header;
  final Widget? footer;
  final double width;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(right: BorderSide(color: c.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?header,
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(
                horizontal: AkSpacing.s2,
                vertical: AkSpacing.s2,
              ),
              itemCount: destinations.length,
              itemBuilder: (context, index) {
                final item = destinations[index];
                final isSelected = index == selectedIndex;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _AkSideNavItem(
                        destination: item,
                        selected: isSelected,
                        onTap: () => onSelected(index),
                      ),
                      if (item.subItems.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.fromLTRB(18, 2, 0, 4),
                          padding: const EdgeInsets.only(left: 8),
                          decoration: BoxDecoration(
                            border: Border(
                              left: BorderSide(color: c.borderSubtle),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final sub in item.subItems)
                                _AkSideNavSubItem(
                                  key: sub.key,
                                  item: sub,
                                  selected:
                                      isSelected && selectedSubId == sub.id,
                                  onTap: () => onSubSelected?.call(sub.id),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
          if (footer != null) ...[
            Divider(height: 1, color: c.borderSubtle),
            footer!,
          ],
        ],
      ),
    );
  }
}

class _AkSideNavSubItem extends StatefulWidget {
  const _AkSideNavSubItem({
    super.key,
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final AkNavSubItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_AkSideNavSubItem> createState() => _AkSideNavSubItemState();
}

class _AkSideNavSubItemState extends State<_AkSideNavSubItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final selected = widget.selected;
    final bg = selected
        ? c.accentSubtle
        : (_hovered ? c.bgHover : Colors.transparent);
    final fg = selected ? c.accent : (_hovered ? c.fg : c.fgMuted);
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
            height: 32,
            margin: const EdgeInsets.only(bottom: 2),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: bg,
              border: Border(
                left: BorderSide(
                  color: selected ? c.accent : Colors.transparent,
                  width: 2,
                ),
              ),
            ),
            child: Row(
              children: [
                if (widget.item.icon != null) ...[
                  Icon(widget.item.icon, size: 15, color: fg),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    widget.item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: fg,
                    ),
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

class _AkSideNavItem extends StatefulWidget {
  const _AkSideNavItem({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final AkNavDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_AkSideNavItem> createState() => _AkSideNavItemState();
}

class _AkSideNavItemState extends State<_AkSideNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final selected = widget.selected;
    final bg = selected
        ? c.bgSurface2
        : (_hovered ? c.bgHover : Colors.transparent);
    final fg = selected ? c.accent : (_hovered ? c.fg : c.fgMuted);

    return Semantics(
      button: true,
      selected: selected,
      label: widget.destination.label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AkMotion.duration(context, AkMotion.fast),
            height: 38,
            decoration: BoxDecoration(
              color: bg,
              border: Border(
                left: BorderSide(
                  color: selected ? c.accent : Colors.transparent,
                  width: 3,
                ),
              ),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (selected)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: AkCornerMark(
                      size: 7,
                      color: c.accent,
                      alignment: Alignment.topRight,
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      Icon(
                        selected
                            ? (widget.destination.selectedIcon ??
                                  widget.destination.icon)
                            : widget.destination.icon,
                        size: 17,
                        color: fg,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          widget.destination.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.md,
                            height: 1.2,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: selected ? c.fg : fg,
                          ),
                        ),
                      ),
                      if (widget.destination.badgeCount > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          color: c.accent2,
                          child: Text(
                            '${widget.destination.badgeCount}',
                            style: AkTypography.tacticalCode.copyWith(
                              fontSize: 10,
                              color: c.accent2Fg,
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
    );
  }
}

/// 移动端底部导航栏（52px 紧凑高，顶部 2px 指示条，取消 M3 72px 底栏与胶囊块）。
class AkBottomNav extends StatelessWidget {
  const AkBottomNav({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
    this.backgroundColor,
  });

  final List<AkNavDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: backgroundColor ?? c.bgSurface,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: AkSizing.bottomNavHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (int i = 0; i < destinations.length; i++)
                Expanded(
                  child: _AkBottomNavItem(
                    destination: destinations[i],
                    selected: i == selectedIndex,
                    onTap: () => onSelected(i),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AkBottomNavItem extends StatelessWidget {
  const _AkBottomNavItem({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final AkNavDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final fg = selected ? c.accent : c.fgMuted;
    return Semantics(
      button: true,
      selected: selected,
      label: destination.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: AkMotion.duration(context, AkMotion.fast),
          decoration: BoxDecoration(
            color: selected ? c.bgHover : Colors.transparent,
            border: Border(
              top: BorderSide(
                color: selected ? c.accent : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                selected
                    ? (destination.selectedIcon ?? destination.icon)
                    : destination.icon,
                size: 18,
                color: fg,
              ),
              const SizedBox(height: 2),
              Text(
                destination.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.overline,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: fg,
                  height: 1.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
