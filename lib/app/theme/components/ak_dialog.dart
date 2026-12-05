import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_button.dart';

/// 桌面端定宽弹窗 4 档尺寸。
enum AkDialogSize { sm, md, lg, xl }

/// 直角方舟风格弹窗：42px 带左侧 4px 青条标题栏 + 紧凑操作区。
///
/// 移动端自动收窄为 `min(92vw, 420px)`，按钮统一使用 `sm/md`。
class AkDialog extends StatelessWidget {
  const AkDialog({
    super.key,
    this.title,
    this.titleWidget,
    this.subtitle,
    this.content,
    this.actions = const [],
    this.size = AkDialogSize.md,
    this.showCloseButton = true,
    this.contentPadding = const EdgeInsets.all(AkSpacing.s4),
    this.accentColor,
    this.maxHeightFactor = 0.86,
  });

  final String? title;
  final Widget? titleWidget;
  final String? subtitle;
  final Widget? content;
  final List<Widget> actions;
  final AkDialogSize size;
  final bool showCloseButton;
  final EdgeInsetsGeometry contentPadding;
  final Color? accentColor;
  final double maxHeightFactor;

  double _targetWidth(double viewportWidth) {
    if (viewportWidth < AkSizing.compactBreakpoint) {
      return math.min(viewportWidth * 0.92, 420);
    }
    final desktop = switch (size) {
      AkDialogSize.sm => 360.0,
      AkDialogSize.md => 480.0,
      AkDialogSize.lg => 680.0,
      AkDialogSize.xl => 860.0,
    };
    return math.min(desktop, viewportWidth - 32);
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final mq = MediaQuery.sizeOf(context);
    final width = _targetWidth(mq.width);
    final maxHeight = mq.height * maxHeightFactor;
    final barColor = accentColor ?? c.accent;

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: math.min(280, width),
          maxWidth: width,
          maxHeight: maxHeight,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border.all(color: c.borderStrong),
            borderRadius: AkRadius.none,
            boxShadow: c.shadowLg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (title != null || titleWidget != null)
                Container(
                  constraints: const BoxConstraints(
                    minHeight: AkSizing.dialogHeaderHeight,
                  ),
                  decoration: BoxDecoration(
                    color: c.bgSurface2,
                    border: Border(
                      left: BorderSide(color: barColor, width: AkSpacing.barW),
                      bottom: BorderSide(color: c.border),
                    ),
                  ),
                  padding: const EdgeInsets.only(
                    left: AkSpacing.s3,
                    right: AkSpacing.s2,
                    top: 6,
                    bottom: 6,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child:
                            titleWidget ??
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  title!,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontFamily: AkTypography.sans,
                                    fontSize: AkTypography.base,
                                    fontWeight: FontWeight.w700,
                                    color: c.fg,
                                  ),
                                ),
                                if (subtitle != null &&
                                    subtitle!.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    subtitle!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontFamily: AkTypography.sans,
                                      fontSize: AkTypography.sm,
                                      color: c.fgMuted,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                      ),
                      if (showCloseButton) ...[
                        const SizedBox(width: 8),
                        AkIconButton(
                          icon: Icons.close,
                          size: AkControlSize.sm,
                          tooltip: '关闭',
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                      ],
                    ],
                  ),
                ),
              if (content != null)
                Flexible(
                  child: Padding(padding: contentPadding, child: content!),
                ),
              if (actions.isNotEmpty)
                Container(
                  decoration: BoxDecoration(
                    color: c.bgSurface2,
                    border: Border(top: BorderSide(color: c.borderSubtle)),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AkSpacing.s3,
                    vertical: AkSpacing.s2,
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: AkSpacing.s2,
                    runSpacing: AkSpacing.s2,
                    children: actions,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 弹出 [AkDialog]。
Future<T?> showAkDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
}) {
  final c = AkControlTheme.colorsOf(context);
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: barrierColor ?? c.bgOverlay,
    builder: builder,
  );
}

/// 移动端直角底部抽屉壳：顶部 2px 青线 + 紧凑拖柄 + 标题栏 + 安全区。
class AkBottomSheet extends StatelessWidget {
  const AkBottomSheet({
    super.key,
    this.title,
    this.trailing,
    required this.child,
    this.padding = const EdgeInsets.all(AkSpacing.s3),
    this.showDragHandle = true,
  });

  final String? title;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;
  final bool showDragHandle;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(
          top: BorderSide(color: c.accent, width: 2),
          left: BorderSide(color: c.border),
          right: BorderSide(color: c.border),
        ),
        borderRadius: AkRadius.none,
        boxShadow: c.shadowLg,
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showDragHandle)
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 6, bottom: 4),
                  width: 32,
                  height: 3,
                  color: c.borderStrong,
                ),
              ),
            if (title != null || trailing != null)
              Container(
                constraints: const BoxConstraints(minHeight: 38),
                padding: const EdgeInsets.symmetric(
                  horizontal: AkSpacing.s3,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: c.bgSurface2,
                  border: Border(bottom: BorderSide(color: c.borderSubtle)),
                ),
                child: Row(
                  children: [
                    if (title != null)
                      Expanded(
                        child: Text(
                          title!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.base,
                            fontWeight: FontWeight.w700,
                            color: c.fg,
                          ),
                        ),
                      ),
                    ?trailing,
                  ],
                ),
              ),
            Flexible(
              child: Padding(padding: padding, child: child),
            ),
          ],
        ),
      ),
    );
  }
}

/// 弹出直角底部抽屉（替代 M3 `showModalBottomSheet`）。
Future<T?> showAkBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
  bool useSafeArea = true,
  bool isDismissible = true,
  bool enableDrag = true,
}) {
  final c = AkControlTheme.colorsOf(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    backgroundColor: Colors.transparent,
    barrierColor: c.bgOverlay,
    elevation: 0,
    shape: const RoundedRectangleBorder(borderRadius: AkRadius.none),
    builder: builder,
  );
}
