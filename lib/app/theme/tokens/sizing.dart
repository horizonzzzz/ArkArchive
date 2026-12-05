/// 全平台紧凑控件尺寸档位。
///
/// 废除 M3 48×48px 最小尺寸，桌面与移动端统一采用紧凑视觉阶梯：
/// `xs 24 / sm 28 / md 32（默认）/ lg 38（封顶）`。
enum AkControlSize { xs, sm, md, lg }

/// 全平台紧凑控件尺寸常量与响应式断点。
abstract final class AkSizing {
  // ── 按钮高度（全平台视觉上限 38px）──
  static const double buttonXs = 24;
  static const double buttonSm = 28;
  static const double buttonMd = 32;
  static const double buttonLg = 38;

  static double buttonHeight(AkControlSize size) => switch (size) {
    AkControlSize.xs => buttonXs,
    AkControlSize.sm => buttonSm,
    AkControlSize.md => buttonMd,
    AkControlSize.lg => buttonLg,
  };

  static double buttonHorizontalPadding(AkControlSize size) => switch (size) {
    AkControlSize.xs => 8,
    AkControlSize.sm => 10,
    AkControlSize.md => 14,
    AkControlSize.lg => 18,
  };

  static double buttonFontSize(AkControlSize size) => switch (size) {
    AkControlSize.xs => 11.5,
    AkControlSize.sm => 12,
    AkControlSize.md => 13,
    AkControlSize.lg => 14,
  };

  static double buttonIconSize(AkControlSize size) => switch (size) {
    AkControlSize.xs => 14,
    AkControlSize.sm => 15,
    AkControlSize.md => 16,
    AkControlSize.lg => 18,
  };

  // ── 图标按钮（方形）──
  static double iconButtonSize(AkControlSize size) => switch (size) {
    AkControlSize.xs => 24,
    AkControlSize.sm => 28,
    AkControlSize.md => 32,
    AkControlSize.lg => 36,
  };

  // ── 开关 / 勾选 / 单选 ──
  static const double switchWidthMd = 34;
  static const double switchHeightMd = 18;
  static const double switchKnobMd = 12;
  static const double switchWidthSm = 28;
  static const double switchHeightSm = 16;
  static const double switchKnobSm = 10;
  static const double checkboxSize = 16;
  static const double radioSize = 16;

  // ── 输入框 / 下拉 / 搜索 ──
  static const double inputSm = 28;
  static const double inputMd = 32;
  static const double inputMax = 36;

  // ── 菜单项 / 列表项 ──
  static const double menuItemHeight = 32;
  static const double listItemSingle = 40;
  static const double listItemDouble = 54;

  // ── Tab / 分段控件 ──
  static const double tabUnderlineHeight = 34;
  static const double tabBlockHeight = 28;
  static const double segmentedHeight = 30;

  // ── Tag / Chip / Badge ──
  static const double tagHeight = 20;
  static const double chipHeight = 26;

  // ── 导航栏 / 顶栏 / 对话框 ──
  static const double sideNavWidth = 216;
  static const double bottomNavHeight = 52;
  static const double appBarHeight = 46;
  static const double dialogHeaderHeight = 42;

  // ── 隐形触控热区外扩（不占排版尺寸）──
  static const double touchExpandPad = 4;

  // ── 响应式断点 ──
  /// 主导航与编辑器三栏工作台断点。
  static const double desktopBreakpoint = 1100;

  /// 操作条与导出页双端断点。
  static const double compactBreakpoint = 700;

  /// 编辑器窄屏断点。
  static const double editorCompactBreakpoint = 690;
}
