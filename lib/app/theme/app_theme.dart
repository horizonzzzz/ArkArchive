import 'package:material_ui/material_ui.dart';

import 'tokens/tokens.dart';

export 'ak_control_theme.dart';
export 'components/components.dart';
export 'tokens/tokens.dart';

/// 构建底层 Material ThemeData：
/// 仅承载平台级基础设施（脚手架背景、字体、选区、滚动条、分割线、无水波纹反馈），
/// 交互控件视觉与状态矩阵由 `Ak*` 组件全量接管。
ThemeData buildAppTheme({bool light = false}) {
  final colors = light ? AkSemantic.light : AkSemantic.dark;
  final scheme = (light ? const ColorScheme.light() : const ColorScheme.dark())
      .copyWith(
        primary: colors.accent,
        onPrimary: colors.accentFg,
        secondary: colors.accent,
        onSecondary: colors.accentFg,
        surface: colors.bgSurface,
        onSurface: colors.fg,
        onSurfaceVariant: colors.fgSecondary,
        outline: colors.border,
        outlineVariant: colors.borderSubtle,
        error: colors.danger,
        onError: colors.accentFg,
      );
  const controlText = AkTypography.control;
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: colors.bgCanvas,
    fontFamily: AkTypography.sans,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    splashColor: Colors.transparent,
    hoverColor: colors.bgHover,
    focusColor: colors.accentSubtle,
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: colors.accent,
      selectionColor: colors.accentMuted,
      selectionHandleColor: colors.accent,
    ),
    textTheme: (light ? ThemeData.light() : ThemeData.dark()).textTheme.apply(
      fontFamily: AkTypography.sans,
      bodyColor: colors.fg,
      displayColor: colors.fg,
    ),
    dividerColor: colors.borderSubtle,
    dividerTheme: DividerThemeData(
      color: colors.borderSubtle,
      thickness: 1,
      space: 1,
    ),
    scrollbarTheme: ScrollbarThemeData(
      radius: Radius.zero,
      thickness: const WidgetStatePropertyAll(6),
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.dragged)) return colors.accent;
        if (states.contains(WidgetState.hovered)) return colors.borderStrong;
        return colors.border;
      }),
    ),
    appBarTheme: AppBarTheme(
      toolbarHeight: AkSizing.appBarHeight,
      backgroundColor: colors.bgSurface,
      foregroundColor: colors.fg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: colors.bgInset,
      hintStyle: TextStyle(
        fontFamily: AkTypography.sans,
        color: colors.fgSubtle,
        fontSize: AkTypography.md,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      border: const OutlineInputBorder(borderRadius: AkRadius.input),
      enabledBorder: OutlineInputBorder(
        borderRadius: AkRadius.input,
        borderSide: BorderSide(color: colors.borderStrong),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: AkRadius.input,
        borderSide: BorderSide(color: colors.borderFocus, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: AkRadius.input,
        borderSide: BorderSide(color: colors.danger),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.bgSurface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: AkRadius.none,
        side: BorderSide(color: colors.borderStrong),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: colors.bgSurface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: AkRadius.none),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 450),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: colors.bgInverse,
        borderRadius: AkRadius.none,
      ),
      textStyle: controlText.copyWith(
        fontSize: AkTypography.sm,
        color: colors.fgInverse,
      ),
    ),
  );
}
