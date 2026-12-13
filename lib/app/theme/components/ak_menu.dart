import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_dialog.dart';
import 'ak_touch_target.dart';

/// 菜单条目定义（供 [AkMenuButton]、[AkContextMenuRegion]、[showAkMenu] 与 [AkSelect] 共用）。
class AkMenuEntry<T> {
  const AkMenuEntry({
    required this.value,
    required this.label,
    this.icon,
    this.shortcutLabel,
    this.selected = false,
    this.danger = false,
    this.enabled = true,
  }) : isDivider = false,
       isHeader = false;

  const AkMenuEntry.divider()
    : value = null,
      label = '',
      icon = null,
      shortcutLabel = null,
      selected = false,
      danger = false,
      enabled = false,
      isDivider = true,
      isHeader = false;

  /// 不可交互的分组小标题，用于区分上下文菜单内的功能区块。
  const AkMenuEntry.header(this.label)
    : value = null,
      icon = null,
      shortcutLabel = null,
      selected = false,
      danger = false,
      enabled = false,
      isDivider = false,
      isHeader = true;

  final T? value;
  final String label;
  final IconData? icon;
  final String? shortcutLabel;
  final bool selected;
  final bool danger;
  final bool enabled;
  final bool isDivider;
  final bool isHeader;

  bool get isInteractive => !isDivider && !isHeader && enabled;
}

/// 弹出双端自适应菜单：
/// - 桌面端或短列表：32px 行高直角锚点浮层（左边线高亮，贴底/贴右自动翻转）
/// - 移动端且长列表（默认 ≥ 6 项或 [preferBottomSheetOnMobile]）：直角底部抽屉 [AkBottomSheet]
Future<T?> showAkMenu<T>({
  required BuildContext context,
  required List<AkMenuEntry<T>> entries,
  Offset? anchorOffset,
  Size anchorSize = Size.zero,
  String? mobileSheetTitle,
  bool preferBottomSheetOnMobile = false,
}) async {
  final mq = MediaQuery.sizeOf(context);
  final isMobile = mq.width < AkSizing.compactBreakpoint;
  final c = AkControlTheme.colorsOf(context);
  final defaultSize = AkControlTheme.defaultSizeOf(context);
  final actionCount = entries.where((e) => !e.isDivider && !e.isHeader).length;
  var autofocusIndex = entries.indexWhere(
    (entry) => entry.isInteractive && entry.selected,
  );
  if (autofocusIndex == -1) {
    autofocusIndex = entries.indexWhere((entry) => entry.isInteractive);
  }
  if (isMobile && (preferBottomSheetOnMobile || actionCount >= 6)) {
    final leadHeader = entries.isNotEmpty && entries.first.isHeader
        ? entries.first.label
        : null;
    final effectiveTitle = mobileSheetTitle ?? leadHeader;
    final skipHeader =
        leadHeader != null &&
        (mobileSheetTitle == null || leadHeader == mobileSheetTitle);
    return showAkBottomSheet<T>(
      context: context,
      builder: (sheetContext) => AkControlTheme(
        colors: c,
        defaultSize: defaultSize,
        child: AkBottomSheet(
          title: effectiveTitle,
          padding: const EdgeInsets.symmetric(vertical: AkSpacing.s1),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: mq.height * 0.65),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = skipHeader ? 1 : 0; i < entries.length; i++)
                    if (entries[i].isDivider)
                      Divider(height: 1, color: c.borderSubtle)
                    else if (entries[i].isHeader)
                      _AkMenuHeader(label: entries[i].label)
                    else
                      _AkMenuRow<T>(
                        entry: entries[i],
                        height: 40,
                        showShortcut: false,
                        autofocus: i == autofocusIndex,
                        onSelected: (v) => Navigator.of(sheetContext).pop(v),
                      ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭菜单',
    barrierColor: Colors.transparent,
    transitionDuration: AkMotion.duration(context, AkMotion.instant),
    pageBuilder: (dialogContext, _, _) => AkControlTheme(
      colors: c,
      defaultSize: defaultSize,
      child: LayoutBuilder(
        builder: (layoutContext, constraints) {
          final vw = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : mq.width;
          final vh = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : mq.height;
          final pos = anchorOffset ?? Offset(vw / 2 - 95, vh / 2 - 80);
          const menuMinWidth = 176.0;
          final horizontalInset = math.min(8.0, vw / 2);
          final verticalInset = math.min(8.0, vh / 2);
          final maxAllowedWidth = math.max(0.0, vw - horizontalInset * 2);
          final effectiveMaxWidth = math.min(
            maxAllowedWidth,
            math.max(320.0, anchorSize.width),
          );
          final effectiveMinWidth = math.min(
            effectiveMaxWidth,
            math.max(menuMinWidth, anchorSize.width),
          );
          final maxAllowedHeight = vh - verticalInset * 2;
          return FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: Focus(
              autofocus: autofocusIndex == -1,
              skipTraversal: true,
              onKeyEvent: (node, event) {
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
                      onSecondaryTapDown: (_) =>
                          Navigator.of(dialogContext).pop(),
                    ),
                  ),
                  CustomSingleChildLayout(
                    delegate: _AkMenuPositionDelegate(
                      anchorOffset: pos,
                      anchorSize: anchorSize,
                      horizontalInset: horizontalInset,
                      verticalInset: verticalInset,
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minWidth: effectiveMinWidth,
                          maxWidth: effectiveMaxWidth,
                          maxHeight: maxAllowedHeight,
                        ),
                        child: Container(
                          decoration: BoxDecoration(
                            color: c.bgSurface,
                            border: Border.all(color: c.borderStrong),
                            borderRadius: AkRadius.none,
                            boxShadow: c.shadowLg,
                          ),
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: IntrinsicWidth(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  for (var i = 0; i < entries.length; i++)
                                    if (entries[i].isDivider)
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 3,
                                        ),
                                        child: Divider(
                                          height: 1,
                                          color: c.border,
                                        ),
                                      )
                                    else if (entries[i].isHeader)
                                      _AkMenuHeader(label: entries[i].label)
                                    else
                                      _AkMenuRow<T>(
                                        entry: entries[i],
                                        height: AkSizing.menuItemHeight,
                                        autofocus: i == autofocusIndex,
                                        onSelected: (v) =>
                                            Navigator.of(dialogContext).pop(v),
                                      ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _AkMenuPositionDelegate extends SingleChildLayoutDelegate {
  _AkMenuPositionDelegate({
    required this.anchorOffset,
    required this.anchorSize,
    required this.horizontalInset,
    required this.verticalInset,
  });

  final Offset anchorOffset;
  final Size anchorSize;
  final double horizontalInset;
  final double verticalInset;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(constraints.biggest);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final hasAnchorBox = anchorSize != Size.zero;
    final gap = hasAnchorBox ? 4.0 : 0.0;

    // 水平方向：优先从锚点左侧对齐展开；指针锚点贴近右缘时自动向左翻转。
    double left = anchorOffset.dx;
    if (left + childSize.width > size.width - horizontalInset) {
      if (!hasAnchorBox &&
          anchorOffset.dx - childSize.width >= horizontalInset) {
        left = anchorOffset.dx - childSize.width;
      } else {
        left = size.width - childSize.width - horizontalInset;
      }
    }
    left = left.clamp(
      horizontalInset,
      math.max(horizontalInset, size.width - childSize.width - horizontalInset),
    );

    // 垂直方向：优先向下展开；贴近底边时自动翻转至锚点上方，仍超高则钳位在视口内。
    final belowTop = anchorOffset.dy + anchorSize.height + gap;
    final aboveTop = anchorOffset.dy - gap - childSize.height;
    double top;
    if (belowTop + childSize.height <= size.height - verticalInset) {
      top = belowTop;
    } else if (aboveTop >= verticalInset) {
      top = aboveTop;
    } else {
      top = size.height - childSize.height - verticalInset;
    }
    top = top.clamp(
      verticalInset,
      math.max(verticalInset, size.height - childSize.height - verticalInset),
    );

    return Offset(left, top);
  }

  @override
  bool shouldRelayout(covariant _AkMenuPositionDelegate oldDelegate) =>
      anchorOffset != oldDelegate.anchorOffset ||
      anchorSize != oldDelegate.anchorSize ||
      horizontalInset != oldDelegate.horizontalInset ||
      verticalInset != oldDelegate.verticalInset;
}

class _AkMenuHeader extends StatelessWidget {
  const _AkMenuHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 3),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: AkTypography.sans,
          fontSize: AkTypography.overline,
          fontWeight: FontWeight.w700,
          color: c.fgMuted,
        ),
      ),
    );
  }
}

class _AkMenuRow<T> extends StatefulWidget {
  const _AkMenuRow({
    required this.entry,
    required this.height,
    required this.onSelected,
    this.autofocus = false,
    this.showShortcut = true,
  });

  final AkMenuEntry<T> entry;
  final double height;
  final ValueChanged<T?> onSelected;
  final bool autofocus;
  final bool showShortcut;

  @override
  State<_AkMenuRow<T>> createState() => _AkMenuRowState<T>();
}

class _AkMenuRowState<T> extends State<_AkMenuRow<T>> {
  bool _hovered = false;
  bool _focused = false;

  KeyEventResult _handleKeyEvent(BuildContext context, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        FocusScope.of(context).nextFocus();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        FocusScope.of(context).previousFocus();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.space:
        if (widget.entry.enabled) widget.onSelected(widget.entry.value);
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final e = widget.entry;
    final fg = !e.enabled
        ? c.fgDisabled
        : e.danger
        ? c.danger
        : (e.selected ? c.accent : c.fg);
    final active = _hovered || _focused;
    final showLeftBar = e.enabled && (e.selected || active);
    final shortcut = widget.showShortcut ? e.shortcutLabel : null;

    return Focus(
      autofocus: widget.autofocus,
      canRequestFocus: e.enabled,
      skipTraversal: !e.enabled,
      onFocusChange: (value) {
        if (_focused != value) setState(() => _focused = value);
      },
      onKeyEvent: (node, event) => _handleKeyEvent(context, event),
      child: MouseRegion(
        cursor: e.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.forbidden,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: e.enabled ? () => widget.onSelected(e.value) : null,
          child: Container(
            constraints: BoxConstraints(minHeight: widget.height),
            decoration: BoxDecoration(
              color: active && e.enabled ? c.bgHover : Colors.transparent,
              border: Border(
                left: BorderSide(
                  color: showLeftBar
                      ? (e.danger ? c.danger : c.accent)
                      : Colors.transparent,
                  width: 2,
                ),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.max,
              children: [
                if (e.icon != null) ...[
                  Icon(e.icon, size: 15, color: fg),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    e.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.md,
                      fontWeight: e.selected
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: fg,
                    ),
                  ),
                ),
                if (shortcut != null && shortcut.isNotEmpty) ...[
                  const SizedBox(width: 16),
                  Text(
                    shortcut,
                    maxLines: 1,
                    style: AkTypography.tabular.copyWith(
                      fontSize: AkTypography.overline,
                      color: e.enabled ? c.fgMuted : c.fgDisabled,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Web 端按悬停引用计数抑制浏览器原生右键菜单，避免双层菜单重叠；
/// 离开自定义右键区域后恢复原生菜单（保留输入框等区域默认行为）。
class _AkWebContextMenuGuard {
  static int _activeHoverCount = 0;

  static void enter() {
    if (!kIsWeb) return;
    _activeHoverCount++;
    if (_activeHoverCount == 1) {
      unawaited(BrowserContextMenu.disableContextMenu());
    }
  }

  static void exit() {
    if (!kIsWeb || _activeHoverCount == 0) return;
    _activeHoverCount--;
    if (_activeHoverCount == 0) {
      unawaited(BrowserContextMenu.enableContextMenu());
    }
  }
}

/// 统一上下文菜单交互容器：
/// - 桌面端响应鼠标右键（`onSecondaryTapUp`，嵌套时仅最内层命中区胜出）
/// - 移动端按需开启长按（[enableLongPress]，带触觉反馈并走 [showAkMenu] 底部抽屉）
/// - Web 端悬停期间自动屏蔽浏览器原生右键菜单
class AkContextMenuRegion<T> extends StatefulWidget {
  const AkContextMenuRegion({
    super.key,
    required this.child,
    required this.itemBuilder,
    required this.onSelected,
    this.onBeforeOpen,
    this.enabled = true,
    this.enableLongPress = false,
    this.mobileSheetTitle,
    this.preferBottomSheetOnMobile = false,
    this.behavior = HitTestBehavior.translucent,
  });

  final Widget child;
  final List<AkMenuEntry<T>> Function(
    BuildContext context,
    Offset globalPosition,
  )
  itemBuilder;
  final ValueChanged<T> onSelected;

  /// 菜单打开前同步触发（例如将未选中条目设为选中或同步播放头位置）。
  final void Function(Offset globalPosition)? onBeforeOpen;
  final bool enabled;
  final bool enableLongPress;
  final String? mobileSheetTitle;
  final bool preferBottomSheetOnMobile;
  final HitTestBehavior behavior;

  @override
  State<AkContextMenuRegion<T>> createState() => _AkContextMenuRegionState<T>();
}

class _AkContextMenuRegionState<T> extends State<AkContextMenuRegion<T>> {
  bool _hovered = false;

  void _setHovered(bool value) {
    if (_hovered == value) return;
    _hovered = value;
    if (value) {
      _AkWebContextMenuGuard.enter();
    } else {
      _AkWebContextMenuGuard.exit();
    }
  }

  @override
  void didUpdateWidget(covariant AkContextMenuRegion<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _hovered) {
      _setHovered(false);
    }
  }

  @override
  void dispose() {
    _setHovered(false);
    super.dispose();
  }

  Future<void> _openAt(
    Offset globalPosition, {
    required bool fromLongPress,
  }) async {
    if (!widget.enabled || !mounted) return;
    if (fromLongPress) {
      unawaited(HapticFeedback.mediumImpact());
    }
    widget.onBeforeOpen?.call(globalPosition);
    final entries = widget.itemBuilder(context, globalPosition);
    if (entries.where((e) => !e.isDivider && !e.isHeader).isEmpty) return;
    // 同步播放头会重建区域，操作必须使用打开菜单时捕获的点击列。
    final onSelected = widget.onSelected;
    final picked = await showAkMenu<T>(
      context: context,
      entries: entries,
      anchorOffset: globalPosition,
      mobileSheetTitle: widget.mobileSheetTitle,
      preferBottomSheetOnMobile:
          fromLongPress || widget.preferBottomSheetOnMobile,
    );
    if (mounted && picked != null) {
      onSelected(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return MouseRegion(
      opaque: false,
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: GestureDetector(
        behavior: widget.behavior,
        onSecondaryTapUp: (details) =>
            unawaited(_openAt(details.globalPosition, fromLongPress: false)),
        onLongPressStart: widget.enableLongPress
            ? (details) => unawaited(
                _openAt(details.globalPosition, fromLongPress: true),
              )
            : null,
        child: widget.child,
      ),
    );
  }
}

/// 弹出菜单触发器（替代 M3 `PopupMenuButton`）。
class AkMenuButton<T> extends StatefulWidget {
  const AkMenuButton({
    super.key,
    required this.itemBuilder,
    required this.onSelected,
    this.icon = Icons.more_vert,
    this.tooltip,
    this.mobileSheetTitle,
    this.size = AkControlSize.sm,
    this.child,
  });

  final List<AkMenuEntry<T>> Function(BuildContext context) itemBuilder;
  final ValueChanged<T> onSelected;
  final IconData icon;
  final String? tooltip;
  final String? mobileSheetTitle;
  final AkControlSize size;
  final Widget? child;

  @override
  State<AkMenuButton<T>> createState() => _AkMenuButtonState<T>();
}

class _AkMenuButtonState<T> extends State<AkMenuButton<T>> {
  bool _focused = false;

  Future<void> _open(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox?;
    final offset = box?.localToGlobal(Offset.zero);
    final picked = await showAkMenu<T>(
      context: context,
      entries: widget.itemBuilder(context),
      anchorOffset: offset,
      anchorSize: box?.size ?? Size.zero,
      mobileSheetTitle: widget.mobileSheetTitle ?? widget.tooltip,
    );
    if (mounted && picked != null) widget.onSelected(picked);
  }

  KeyEventResult _handleKeyEvent(BuildContext context, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.space ||
        event.logicalKey == LogicalKeyboardKey.arrowDown) {
      unawaited(_open(context));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final trigger =
        widget.child ??
        Container(
          width: AkSizing.iconButtonSize(widget.size),
          height: AkSizing.iconButtonSize(widget.size),
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: AkSizing.buttonIconSize(widget.size),
            color: c.fgSecondary,
          ),
        );

    Widget result = Focus(
      onFocusChange: (value) {
        if (_focused != value) setState(() => _focused = value);
      },
      onKeyEvent: (node, event) => _handleKeyEvent(context, event),
      child: Semantics(
        button: true,
        focusable: true,
        label: widget.tooltip ?? '更多操作',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _open(context),
            child: Padding(
              padding: EdgeInsets.all(AkSizing.touchExpandPad),
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: Border.all(
                    color: _focused ? c.borderFocus : Colors.transparent,
                  ),
                ),
                child: trigger,
              ),
            ),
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

/// 紧凑下拉选择器（替代 M3 `DropdownButton` / `DropdownButtonFormField`）。
class AkSelect<T> extends StatefulWidget {
  const AkSelect({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.placeholder = '请选择',
    this.size = AkControlSize.md,
    this.expand = false,
    this.mobileSheetTitle,
  });

  final T? value;
  final List<AkMenuEntry<T>> items;
  final ValueChanged<T?>? onChanged;
  final String placeholder;
  final AkControlSize size;
  final bool expand;
  final String? mobileSheetTitle;

  @override
  State<AkSelect<T>> createState() => _AkSelectState<T>();
}

class _AkSelectState<T> extends State<AkSelect<T>> {
  bool _hovered = false;
  bool _focused = false;

  bool get _enabled => widget.onChanged != null;

  Future<void> _open() async {
    if (!_enabled) return;
    final box = context.findRenderObject() as RenderBox?;
    final offset = box?.localToGlobal(Offset.zero);
    final entries = [
      for (final item in widget.items)
        item.isDivider || item.isHeader
            ? item
            : AkMenuEntry<T>(
                value: item.value,
                label: item.label,
                icon: item.icon,
                shortcutLabel: item.shortcutLabel,
                selected: item.value == widget.value,
                danger: item.danger,
                enabled: item.enabled,
              ),
    ];
    final picked = await showAkMenu<T>(
      context: context,
      entries: entries,
      anchorOffset: offset,
      anchorSize: box?.size ?? Size.zero,
      mobileSheetTitle: widget.mobileSheetTitle,
    );
    if (picked != null || widget.items.any((e) => e.value == picked)) {
      if (picked != null) widget.onChanged?.call(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final height =
        widget.size == AkControlSize.sm || widget.size == AkControlSize.xs
        ? AkSizing.inputSm
        : AkSizing.inputMd;
    String? currentLabel;
    for (final item in widget.items) {
      if (!item.isDivider && !item.isHeader && item.value == widget.value) {
        currentLabel = item.label;
        break;
      }
    }

    Widget box = Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: c.bgInset,
        border: Border.all(
          color: _hovered && _enabled ? c.accent : c.borderStrong,
        ),
        borderRadius: AkRadius.input,
      ),
      child: Row(
        mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          Flexible(
            fit: widget.expand ? FlexFit.tight : FlexFit.loose,
            child: Text(
              currentLabel ?? widget.placeholder,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.md,
                color: currentLabel == null ? c.fgSubtle : c.fg,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Icon(Icons.arrow_drop_down, size: 18, color: c.fgMuted),
        ],
      ),
    );
    if (!_enabled) box = Opacity(opacity: 0.45, child: box);

    return AkTouchTarget(
      child: Focus(
        canRequestFocus: _enabled,
        skipTraversal: !_enabled,
        onFocusChange: (value) {
          if (_focused != value) setState(() => _focused = value);
        },
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent || !_enabled) {
            return KeyEventResult.ignored;
          }
          if (event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.space ||
              event.logicalKey == LogicalKeyboardKey.arrowDown) {
            unawaited(_open());
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: MouseRegion(
          cursor: _enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.forbidden,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _enabled ? _open : null,
            child: Padding(
              padding: EdgeInsets.all(AkSizing.touchExpandPad),
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: Border.all(
                    color: _focused ? c.borderFocus : Colors.transparent,
                  ),
                ),
                child: box,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
