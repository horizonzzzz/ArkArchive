import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_button.dart';
import 'ak_decor.dart';

/// 46px 紧凑直角顶栏（替代 M3 `AppBar`）。
class AkAppBar extends StatelessWidget implements PreferredSizeWidget {
  const AkAppBar({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.actions = const [],
    this.showBackButton = true,
    this.bottom,
    this.bottomHeight = 0,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final List<Widget> actions;
  final bool showBackButton;
  final Widget? bottom;
  final double bottomHeight;

  @override
  Size get preferredSize =>
      Size.fromHeight(AkSizing.appBarHeight + bottomHeight);

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final canPop = Navigator.of(context).canPop();
    final effectiveLeading =
        leading ??
        (showBackButton && canPop
            ? AkIconButton(
                icon: Icons.arrow_back,
                size: AkControlSize.sm,
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                onPressed: () => Navigator.of(context).maybePop(),
              )
            : null);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: AkSizing.appBarHeight,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AkSpacing.s3),
                child: Row(
                  children: [
                    if (effectiveLeading != null) ...[
                      effectiveLeading,
                      const SizedBox(width: AkSpacing.s2),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: AkTypography.sans,
                              fontSize: AkTypography.lg,
                              fontWeight: FontWeight.w700,
                              color: c.fg,
                            ),
                          ),
                          if (subtitle != null && subtitle!.isNotEmpty)
                            Text(
                              subtitle!,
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
                    for (int i = 0; i < actions.length; i++) ...[
                      const SizedBox(width: 6),
                      actions[i],
                    ],
                  ],
                ),
              ),
            ),
            ?bottom,
          ],
        ),
      ),
    );
  }
}

/// 带左侧 4px 青条的章节/页头标题（替代 `ArchiveHeading`）。
class AkHeading extends StatelessWidget {
  const AkHeading(
    this.title, {
    super.key,
    this.subtitle = '',
    this.leading,
    this.trailing,
    this.showBar = true,
  });

  final String title;
  final String subtitle;
  final Widget? leading;
  final Widget? trailing;
  final bool showBar;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (leading != null) ...[leading!, const SizedBox(width: AkSpacing.s3)],
        Expanded(
          child: Container(
            decoration: showBar
                ? BoxDecoration(
                    border: Border(
                      left: BorderSide(color: c.accent, width: AkSpacing.barW),
                    ),
                  )
                : null,
            padding: showBar
                ? const EdgeInsets.only(left: AkSpacing.s3)
                : EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.title,
                    fontWeight: FontWeight.w700,
                    color: c.fg,
                    height: AkTypography.lhHeading,
                  ),
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      color: c.fgMuted,
                      height: 1.45,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: AkSpacing.s3),
          trailing!,
        ],
      ],
    );
  }
}

/// 独立于列表滚动的页面头部区（替代 `ArchivePageHeader`）。
class AkPageHeader extends StatelessWidget {
  const AkPageHeader({
    super.key,
    required this.title,
    this.titleWidget,
    this.subtitle = '',
    this.leading,
    this.trailing,
    this.bottom,
    this.maxWidth = double.infinity,
  });

  final String title;
  final Widget? titleWidget;
  final String subtitle;
  final Widget? leading;
  final Widget? trailing;
  final Widget? bottom;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgCanvas,
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (titleWidget != null)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (leading != null) ...[
                        leading!,
                        const SizedBox(width: 8),
                      ],
                      Expanded(child: titleWidget!),
                      if (trailing != null) ...[
                        const SizedBox(width: 8),
                        trailing!,
                      ],
                    ],
                  )
                else
                  AkHeading(
                    title,
                    subtitle: subtitle,
                    leading: leading,
                    trailing: trailing,
                  ),
                if (!MediaQuery.disableAnimationsOf(context))
                  AnimatedSize(
                    duration: AkMotion.fast,
                    curve: AkMotion.ease,
                    alignment: Alignment.topCenter,
                    child: bottom == null
                        ? const SizedBox(width: double.infinity)
                        : Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: bottom!,
                          ),
                  )
                else if (bottom != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: bottom!,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 直角信息面板（替代 `ArchivePanel`），可选左侧 4px 青条标题头。
class AkPanel extends StatelessWidget {
  const AkPanel({
    super.key,
    required this.child,
    this.title,
    this.titleTrailing,
    this.padding = const EdgeInsets.all(AkSpacing.s4),
    this.backgroundColor,
    this.borderColor,
  });

  final Widget child;
  final String? title;
  final Widget? titleTrailing;
  final EdgeInsetsGeometry padding;
  final Color? backgroundColor;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: backgroundColor ?? c.bgSurface,
        border: Border.all(color: borderColor ?? c.border),
        borderRadius: AkRadius.none,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null)
            Container(
              constraints: const BoxConstraints(minHeight: 36),
              padding: const EdgeInsets.symmetric(
                horizontal: AkSpacing.s3,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: c.bgSurface2,
                border: Border(
                  left: BorderSide(color: c.accent, width: AkSpacing.barW),
                  bottom: BorderSide(color: c.border),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title!,
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.md,
                        fontWeight: FontWeight.w700,
                        color: c.fg,
                      ),
                    ),
                  ),
                  ?titleTrailing,
                ],
              ),
            ),
          Padding(padding: padding, child: child),
        ],
      ),
    );
  }
}

/// 可选中的直角卡片，支持左上角标三角（10px）与悬停边框高亮。
class AkCard extends StatefulWidget {
  const AkCard({
    super.key,
    required this.child,
    this.selected = false,
    this.onTap,
    this.padding = const EdgeInsets.all(AkSpacing.s3),
    this.backgroundColor,
  });

  final Widget child;
  final bool selected;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final Color? backgroundColor;

  @override
  State<AkCard> createState() => _AkCardState();
}

class _AkCardState extends State<AkCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final interactive = widget.onTap != null;
    final border = widget.selected
        ? c.accent
        : (_hovered && interactive ? c.borderStrong : c.border);

    Widget box = AnimatedContainer(
      duration: AkMotion.duration(context, AkMotion.fast),
      decoration: BoxDecoration(
        color: widget.backgroundColor ?? c.bgSurface,
        border: Border.all(color: border),
        borderRadius: AkRadius.none,
      ),
      child: Stack(
        children: [
          Padding(padding: widget.padding, child: widget.child),
          if (widget.selected)
            Positioned(
              left: 0,
              top: 0,
              child: AkCornerMark(size: 10, color: c.accent),
            ),
        ],
      ),
    );

    if (!interactive) return box;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: box,
      ),
    );
  }
}

/// 提示横幅语义色阶。
enum AkNoticeTone { info, success, warning, danger }

/// 左侧 4px 色条提示横幅（替代 `PreviewNotice`）。
class AkNotice extends StatelessWidget {
  const AkNotice({
    super.key,
    required this.text,
    this.tone = AkNoticeTone.warning,
    this.icon,
    this.trailing,
  });

  final String text;
  final AkNoticeTone tone;
  final IconData? icon;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final (accent, bg, defaultIcon) = switch (tone) {
      AkNoticeTone.info => (c.info, c.infoBg, Icons.info_outline),
      AkNoticeTone.success => (c.success, c.successBg, Icons.check_circle_outline),
      AkNoticeTone.warning => (c.warning, c.warningBg, Icons.warning_amber_outlined),
      AkNoticeTone.danger => (c.danger, c.dangerBg, Icons.error_outline),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        border: Border(
          top: BorderSide(color: c.borderSubtle),
          right: BorderSide(color: c.borderSubtle),
          bottom: BorderSide(color: c.borderSubtle),
          left: BorderSide(color: accent, width: AkSpacing.barW),
        ),
        borderRadius: AkRadius.none,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon ?? defaultIcon, size: 16, color: accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                color: c.fg,
                height: 1.55,
              ),
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 10), trailing!],
        ],
      ),
    );
  }
}

/// 空状态占位区（替代 `ArchiveEmpty`）。
class AkEmpty extends StatelessWidget {
  const AkEmpty({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 38, color: c.fgSubtle),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.lg,
                  fontWeight: FontWeight.w700,
                  color: c.fg,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.md,
                  color: c.fgSecondary,
                  height: 1.65,
                ),
              ),
              if (action != null)
                Padding(padding: const EdgeInsets.only(top: 16), child: action),
            ],
          ),
        ),
      ),
    );
  }
}

/// 1px 分割线（支持水平/垂直及可选分段标签）。
class AkDivider extends StatelessWidget {
  const AkDivider({
    super.key,
    this.vertical = false,
    this.label,
    this.spacing = 0,
    this.color,
  });

  final bool vertical;
  final String? label;
  final double spacing;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final lineColor = color ?? c.borderSubtle;
    if (vertical) {
      return Container(
        width: 1,
        margin: EdgeInsets.symmetric(horizontal: spacing),
        color: lineColor,
      );
    }
    if (label == null || label!.isEmpty) {
      return Container(
        height: 1,
        margin: EdgeInsets.symmetric(vertical: spacing),
        color: lineColor,
      );
    }
    return Padding(
      padding: EdgeInsets.symmetric(vertical: spacing),
      child: Row(
        children: [
          Container(width: 12, height: 1, color: lineColor),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              label!,
              style: AkTypography.overlineStyle.copyWith(color: c.fgSubtle),
            ),
          ),
          Expanded(child: Container(height: 1, color: lineColor)),
        ],
      ),
    );
  }
}
