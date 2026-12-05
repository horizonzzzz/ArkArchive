import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_button.dart';

/// 编辑器桌面端 30px 面包屑路径与前进/后退历史栏。
class AkBreadcrumbBar extends StatelessWidget {
  const AkBreadcrumbBar({
    super.key,
    required this.items,
    this.canBack = false,
    this.canForward = false,
    this.onBack,
    this.onForward,
    this.trailing,
  });

  final List<({String label, VoidCallback? onTap})> items;
  final bool canBack;
  final bool canForward;
  final VoidCallback? onBack;
  final VoidCallback? onForward;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      height: 30,
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: AkSpacing.s2),
      child: Row(
        children: [
          if (onBack != null)
            AkIconButton(
              icon: Icons.chevron_left,
              size: AkControlSize.xs,
              tooltip: '后退',
              onPressed: canBack ? onBack : null,
            ),
          if (onForward != null)
            AkIconButton(
              icon: Icons.chevron_right,
              size: AkControlSize.xs,
              tooltip: '前进',
              onPressed: canForward ? onForward : null,
            ),
          if (onBack != null || onForward != null)
            Container(
              width: 1,
              height: 16,
              margin: const EdgeInsets.symmetric(horizontal: 6),
              color: c.borderSubtle,
            ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (int i = 0; i < items.length; i++) ...[
                    if (i > 0)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          '/',
                          style: TextStyle(
                            fontSize: AkTypography.sm,
                            color: c.fgSubtle,
                          ),
                        ),
                      ),
                    _BreadcrumbCrumb(
                      label: items[i].label,
                      isCurrent: i == items.length - 1,
                      onTap: items[i].onTap,
                    ),
                  ],
                ],
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _BreadcrumbCrumb extends StatelessWidget {
  const _BreadcrumbCrumb({
    required this.label,
    required this.isCurrent,
    required this.onTap,
  });

  final String label;
  final bool isCurrent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final text = Text(
      label,
      style: TextStyle(
        fontFamily: AkTypography.sans,
        fontSize: AkTypography.sm,
        fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
        color: isCurrent ? c.accent : c.fgSecondary,
      ),
    );
    if (onTap == null || isCurrent) return text;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(onTap: onTap, child: text),
    );
  }
}

/// 编辑器走带控制条壳（直角边框 + 紧凑高度）。
class AkTransportBar extends StatelessWidget {
  const AkTransportBar({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(top: BorderSide(color: c.border)),
      ),
      padding: padding,
      child: child,
    );
  }
}

/// 编辑器多选批量操作条（顶部 2px 青线 + 紧凑排版）。
class AkBatchActionBar extends StatelessWidget {
  const AkBatchActionBar({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border(
          top: BorderSide(color: c.accent, width: 2),
          bottom: BorderSide(color: c.border),
        ),
      ),
      padding: padding,
      child: child,
    );
  }
}

/// 素材拖放青框高亮装饰（用于时间轴/检查器拖放目标）。
class AkDragHighlight extends StatelessWidget {
  const AkDragHighlight({
    super.key,
    required this.active,
    required this.child,
  });

  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return AnimatedContainer(
      duration: AkMotion.duration(context, AkMotion.instant),
      decoration: BoxDecoration(
        color: active ? c.accentSubtle : Colors.transparent,
        border: Border.all(
          color: active ? c.accent : Colors.transparent,
          width: 1.5,
        ),
        borderRadius: AkRadius.none,
      ),
      child: child,
    );
  }
}
