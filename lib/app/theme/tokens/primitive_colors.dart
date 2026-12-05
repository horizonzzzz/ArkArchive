import 'dart:ui';

/// ArkArchive 原始色板（Primitive Palette）。
///
/// 组件层禁止直接引用此类，必须通过 [AkSemantic] 语义令牌消费颜色。
/// 每个色值均标注出处（PRTS Design 官网/游戏解包采样或自主明亮档案校准）。
abstract final class AkPrimitive {
  // ── 纯黑白 ──
  static const white = Color(0xFFFFFFFF);
  static const black = Color(0xFF000000);

  // ── 暗色中性灰（PRTS Design 终端正典）──
  static const darkCanvas = Color(0xFF0F0F10); // 暗色主画布
  static const darkInset = Color(0xFF141516); // 暗色凹陷输入/代码底
  static const darkInverseFg = Color(0xFF181818); // 游戏深底 / 暗色反相文字
  static const darkSurface = Color(0xFF1A1B1C); // 暗色一级面板
  static const darkSurface2 = Color(0xFF232425); // 暗色二级表面
  static const darkSurface3 = Color(0xFF2D2E30); // 暗色三级表面 / 悬停底
  static const darkBorderSubtle = Color(0xFF262729); // 暗色弱分割线
  static const darkBorder = Color(0xFF2F3133); // 暗色标准边框
  static const darkBorderStrong = Color(0xFF4A4C4F); // 暗色强边框
  static const darkFgDisabled = Color(0xFF4A4B4C); // 暗色禁用文字
  static const darkFgSubtle = Color(0xFF6F7071); // 暗色弱辅助文字
  static const darkFgMuted = Color(0xFF8D8D8D); // 暗色次要提示文字
  static const darkFgSecondary = Color(0xFFC9C9C9); // 暗色二级正文
  static const darkFg = Color(0xFFF0F0F0); // 暗色主文字
  static const gray800 = Color(0xFF313131); // 游戏标准按钮灰

  // ── 亮色档案纸面与深青石炭文字（自主定义档案明亮基底）──
  static const gray50 = Color(0xFFF5F5F5); // 游戏亮色面板 / 亮色画布
  static const paper100 = Color(0xFFEEF1F3); // 亮色二级冷白表面
  static const paper200 = Color(0xFFE3E7EA); // 亮色三级表面
  static const paperInset = Color(0xFFE8ECEF); // 亮色输入框凹陷底
  static const line200 = Color(0xFFE2E6E9); // 亮色弱分割线
  static const line300 = Color(0xFFCFD6DB); // 亮色标准边框
  static const line400 = Color(0xFF9AA7B0); // 亮色强边框
  static const ink300 = Color(0xFFA5B0B7); // 亮色禁用文字
  static const ink500 = Color(0xFF6D7F8A); // 亮色弱辅助文字
  static const ink600 = Color(0xFF526772); // 亮色次要提示文字
  static const ink700 = Color(0xFF394B55); // 亮色二级正文
  static const ink900 = Color(0xFF18252C); // 亮色主文字
  static const lightInverseBg = Color(0xFF1D1F20); // 亮色反相底（游戏 btn_on）

  // ── 品牌青蓝 ──
  static const cyan300 = Color(0xFF7EE5FF); // 暗色 accentHover / linkHover
  static const cyan400 = Color(0xFF5DDCFF); // 暗色 link / info
  static const cyan500 = Color(0xFF18D1FF); // 官网 CSS 42 处：暗色主强调
  static const cyan700 = Color(0xFF3F8EA4); // 暗色 linkVisited
  static const blue500 = Color(0xFF0098DC); // 游戏 selected_back：亮色主强调
  static const blue600 = Color(0xFF0075A9); // 游戏 toggle_on / 亮色 accentHover
  static const blue700 = Color(0xFF0072A8); // 亮色 link / info（白底 AA 校准）
  static const blue800 = Color(0xFF005A82); // 亮色 linkHover
  static const blueVisited = Color(0xFF2C6B88); // 亮色 linkVisited

  // ── 黄 / 琥珀 ──
  static const yellow500 = Color(0xFFFFD800); // 游戏内黄色（次强调）
  static const yellowStar = Color(0xFFFFDE00); // 稀有度星标
  static const amber400 = Color(0xFFFFB340); // 暗色 warning
  static const amber700 = Color(0xFF9A6000); // 亮色 warning（白底 AA 压深）

  // ── 绿 ──
  static const green400 = Color(0xFF4FD18F); // 暗色 success
  static const green700 = Color(0xFF2A7F4E); // 亮色 success（白底 AA 压深）

  // ── 红 ──
  static const red400 = Color(0xFFFF5C5C); // 暗色 danger
  static const red500 = Color(0xFFFF6B6B); // 暗色 linkNew
  static const red600 = Color(0xFFC82A36); // NEW 标记 / 亮色 linkNew
  static const red650 = Color(0xFFC8102E); // 亮色 danger（白底 AA 压深）
  static const red700 = Color(0xFFA40000); // BREAKING / dangerSolidHover
  static const red800 = Color(0xFF711111); // 游戏确认危险按钮实底
}
