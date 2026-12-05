import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_decor.dart';

/// 标签视觉语义。
enum AkTagTone {
  subtle,
  outline,
  accent,
  accentSoft,
  yellow,
  successSoft,
  warningSoft,
  dangerSoft,
  newBadge,
  inverse,
}

/// 20px 紧凑直角标签（替代 `ArchiveTag` 与编辑器能力角标）。
class AkTag extends StatelessWidget {
  const AkTag(
    this.label, {
    super.key,
    this.tone = AkTagTone.subtle,
    this.color,
    this.icon,
    this.tactical = false,
  });

  final String label;
  final AkTagTone tone;
  final Color? color;
  final IconData? icon;
  final bool tactical;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    Color bg;
    Color fg;
    Color border = Colors.transparent;

    if (color != null) {
      bg = color!.withValues(alpha: 0.14);
      fg = color!;
      border = color!.withValues(alpha: 0.35);
    } else {
      switch (tone) {
        case AkTagTone.subtle:
          bg = c.bgSurface2;
          fg = c.fgSecondary;
          border = c.border;
        case AkTagTone.outline:
          bg = Colors.transparent;
          fg = c.fgSecondary;
          border = c.borderStrong;
        case AkTagTone.accent:
          bg = c.accent;
          fg = c.accentFg;
        case AkTagTone.accentSoft:
          bg = c.accentSubtle;
          fg = c.accent;
          border = c.accentMuted;
        case AkTagTone.yellow:
          bg = c.accent2;
          fg = c.accent2Fg;
        case AkTagTone.successSoft:
          bg = c.successBg;
          fg = c.success;
        case AkTagTone.warningSoft:
          bg = c.warningBg;
          fg = c.warning;
        case AkTagTone.dangerSoft:
          bg = c.dangerBg;
          fg = c.danger;
        case AkTagTone.newBadge:
          bg = c.badgeNew;
          fg = const Color(0xFFFFFFFF);
        case AkTagTone.inverse:
          bg = c.bgInverse;
          fg = c.fgInverse;
      }
    }

    return Container(
      constraints: const BoxConstraints(minHeight: AkSizing.tagHeight),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: border),
        borderRadius: AkRadius.none,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: (tactical ? AkTypography.tacticalCode : const TextStyle())
                  .copyWith(
                    fontFamily: tactical ? AkTypography.bender : AkTypography.sans,
                    fontSize: AkTypography.overline,
                    fontWeight: FontWeight.w600,
                    color: fg,
                    height: 1.2,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 26px 交互筛选/选择芯片（替代 M3 `ChoiceChip` / `FilterChip` / `ActionChip`）。
class AkChip extends StatefulWidget {
  const AkChip({
    super.key,
    required this.label,
    this.icon,
    this.selected = false,
    this.onTap,
    this.onDeleted,
    this.tooltip,
  });

  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onDeleted;
  final String? tooltip;

  @override
  State<AkChip> createState() => _AkChipState();
}

class _AkChipState extends State<AkChip> {
  bool _hovered = false;

  bool get _enabled => widget.onTap != null;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final selected = widget.selected;
    final bg = selected
        ? c.accent
        : (_hovered && _enabled ? c.bgSurface3 : c.bgSurface2);
    final fg = selected ? c.accentFg : (_hovered ? c.fg : c.fgSecondary);
    final border = selected
        ? c.accent
        : (_hovered && _enabled ? c.fgMuted : c.borderStrong);

    Widget chip = Semantics(
      button: _enabled,
      selected: selected,
      label: widget.label,
      child: MouseRegion(
        cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AkMotion.duration(context, AkMotion.fast),
            constraints: const BoxConstraints(minHeight: AkSizing.chipHeight),
            decoration: BoxDecoration(
              color: bg,
              border: Border.all(color: border),
              borderRadius: AkRadius.none,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (selected)
                  Positioned(
                    left: 0,
                    top: 0,
                    child: AkCornerMark(size: 5, color: c.accentFg),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.icon != null) ...[
                        Icon(widget.icon, size: 13, color: fg),
                        const SizedBox(width: 4),
                      ],
                      Flexible(
                        child: Text(
                          widget.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.sm,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: fg,
                            height: 1.15,
                          ),
                        ),
                      ),
                      if (widget.onDeleted != null) ...[
                        const SizedBox(width: 4),
                        GestureDetector(
                          onTap: widget.onDeleted,
                          child: Icon(Icons.close, size: 13, color: fg),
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

    if (widget.tooltip != null) {
      chip = Tooltip(message: widget.tooltip!, child: chip);
    }
    return chip;
  }
}

/// 计数徽标（黄色次强调实底，语义圆形用于单数字）。
class AkBadge extends StatelessWidget {
  const AkBadge({
    super.key,
    required this.label,
    this.danger = false,
  });

  final String label;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final isSingleChar = label.length <= 1;
    return Container(
      constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
      padding: EdgeInsets.symmetric(horizontal: isSingleChar ? 0 : 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: danger ? c.badgeNew : c.accent2,
        borderRadius: isSingleChar ? AkRadius.pill : AkRadius.none,
      ),
      child: Text(
        label,
        style: AkTypography.tacticalCode.copyWith(
          fontSize: 10.5,
          color: danger ? const Color(0xFFFFFFFF) : c.accent2Fg,
        ),
      ),
    );
  }
}
