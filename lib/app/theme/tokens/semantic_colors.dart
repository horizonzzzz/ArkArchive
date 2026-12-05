import 'package:flutter/painting.dart';

import 'primitive_colors.dart';

/// ArkArchive 语义颜色令牌（Semantic Tokens）。
///
/// 组件唯一许可引用的色彩层，包含三套作用域：
/// - [dark]：终端暗黑主题（纯中性灰 + 官网青 `#18D1FF`）
/// - [light]：自主定义档案明亮主题（冷白纸面 + 游戏蓝 `#0098DC` + 白底对比度校准状态色）
/// - [hudOverlay]：舞台悬浮 HUD 专用作用域（亮色主题下也固定为深底高对比）
class AkSemantic {
  const AkSemantic._({
    required this.isLight,
    required this.isHudOverlay,
    required this.bgCanvas,
    required this.bgSurface,
    required this.bgSurface2,
    required this.bgSurface3,
    required this.bgInset,
    required this.bgHover,
    required this.bgActive,
    required this.bgInverse,
    required this.bgOverlay,
    required this.fg,
    required this.fgSecondary,
    required this.fgMuted,
    required this.fgSubtle,
    required this.fgDisabled,
    required this.fgInverse,
    required this.accent,
    required this.accentHover,
    required this.accentFg,
    required this.accentSubtle,
    required this.accentMuted,
    required this.accent2,
    required this.accent2Fg,
    required this.toggleOn,
    required this.link,
    required this.linkHover,
    required this.linkVisited,
    required this.linkNew,
    required this.border,
    required this.borderSubtle,
    required this.borderStrong,
    required this.borderFocus,
    required this.info,
    required this.infoBg,
    required this.success,
    required this.successBg,
    required this.warning,
    required this.warningBg,
    required this.danger,
    required this.dangerBg,
    required this.dangerSolid,
    required this.dangerSolidHover,
    required this.badgeNew,
    required this.stripeColor,
    required this.shadowMd,
    required this.shadowLg,
    required this.shadowAccent,
  });

  final bool isLight;
  final bool isHudOverlay;

  // ── 表面阶梯 ──
  final Color bgCanvas;
  final Color bgSurface;
  final Color bgSurface2;
  final Color bgSurface3;
  final Color bgInset;
  final Color bgHover;
  final Color bgActive;
  final Color bgInverse;
  final Color bgOverlay;

  // ── 文本 5 级 + 反相 ──
  final Color fg;
  final Color fgSecondary;
  final Color fgMuted;
  final Color fgSubtle;
  final Color fgDisabled;
  final Color fgInverse;

  // ── 主/次强调 ──
  final Color accent;
  final Color accentHover;
  final Color accentFg;
  final Color accentSubtle;
  final Color accentMuted;
  final Color accent2;
  final Color accent2Fg;
  final Color toggleOn;

  // ── 链接 4 态 ──
  final Color link;
  final Color linkHover;
  final Color linkVisited;
  final Color linkNew;

  // ── 边框 3 级 + 焦点 ──
  final Color border;
  final Color borderSubtle;
  final Color borderStrong;
  final Color borderFocus;

  // ── 状态 4 组 + 危险实底 + NEW 徽标 ──
  final Color info;
  final Color infoBg;
  final Color success;
  final Color successBg;
  final Color warning;
  final Color warningBg;
  final Color danger;
  final Color dangerBg;
  final Color dangerSolid;
  final Color dangerSolidHover;
  final Color badgeNew;

  // ── 装饰与投影 ──
  final Color stripeColor;
  final List<BoxShadow> shadowMd;
  final List<BoxShadow> shadowLg;
  final List<BoxShadow> shadowAccent;

  /// 终端（暗黑）主题：纯中性灰 + `#18D1FF`。
  static const dark = AkSemantic._(
    isLight: false,
    isHudOverlay: false,
    bgCanvas: AkPrimitive.darkCanvas,
    bgSurface: AkPrimitive.darkSurface,
    bgSurface2: AkPrimitive.darkSurface2,
    bgSurface3: AkPrimitive.darkSurface3,
    bgInset: AkPrimitive.darkInset,
    bgHover: Color(0x0FFFFFFF), // rgba(255,255,255,.06)
    bgActive: Color(0x1CFFFFFF), // rgba(255,255,255,.11)
    bgInverse: AkPrimitive.white,
    bgOverlay: Color(0xB3000000), // rgba(0,0,0,.70)
    fg: AkPrimitive.darkFg,
    fgSecondary: AkPrimitive.darkFgSecondary,
    fgMuted: AkPrimitive.darkFgMuted,
    fgSubtle: AkPrimitive.darkFgSubtle,
    fgDisabled: AkPrimitive.darkFgDisabled,
    fgInverse: AkPrimitive.darkInverseFg,
    accent: AkPrimitive.cyan500,
    accentHover: AkPrimitive.cyan300,
    accentFg: AkPrimitive.black,
    accentSubtle: Color(0x1A18D1FF), // rgba(24,209,255,.10)
    accentMuted: Color(0x4D18D1FF), // rgba(24,209,255,.30)
    accent2: AkPrimitive.yellow500,
    accent2Fg: AkPrimitive.black,
    toggleOn: AkPrimitive.blue600,
    link: AkPrimitive.cyan400,
    linkHover: AkPrimitive.cyan300,
    linkVisited: AkPrimitive.cyan700,
    linkNew: AkPrimitive.red500,
    border: AkPrimitive.darkBorder,
    borderSubtle: AkPrimitive.darkBorderSubtle,
    borderStrong: AkPrimitive.darkBorderStrong,
    borderFocus: AkPrimitive.cyan500,
    info: AkPrimitive.cyan400,
    infoBg: Color(0x1A18D1FF),
    success: AkPrimitive.green400,
    successBg: Color(0x242FAC78),
    warning: AkPrimitive.amber400,
    warningBg: Color(0x24F49800),
    danger: AkPrimitive.red400,
    dangerBg: Color(0x24D83C3C),
    dangerSolid: AkPrimitive.red800,
    dangerSolidHover: AkPrimitive.red700,
    badgeNew: AkPrimitive.red600,
    stripeColor: Color(0x12FFFFFF), // rgba(255,255,255,.07)
    shadowMd: [
      BoxShadow(color: Color(0x80000000), offset: Offset(0, 4), blurRadius: 14),
      BoxShadow(color: Color(0x66000000), offset: Offset(0, 1), blurRadius: 3),
    ],
    shadowLg: [
      BoxShadow(color: Color(0x99000000), offset: Offset(0, 16), blurRadius: 40),
      BoxShadow(color: Color(0x66000000), offset: Offset(0, 2), blurRadius: 6),
    ],
    shadowAccent: [
      BoxShadow(color: Color(0x1A18D1FF), spreadRadius: 3, blurRadius: 0),
    ],
  );

  /// 档案（明亮）主题：冷白纸面基底 + `#0098DC` + 自主校准状态色。
  static const light = AkSemantic._(
    isLight: true,
    isHudOverlay: false,
    bgCanvas: AkPrimitive.gray50,
    bgSurface: AkPrimitive.white,
    bgSurface2: AkPrimitive.paper100,
    bgSurface3: AkPrimitive.paper200,
    bgInset: AkPrimitive.paperInset,
    bgHover: Color(0x0D000000), // rgba(0,0,0,.05)
    bgActive: Color(0x17000000), // rgba(0,0,0,.09)
    bgInverse: AkPrimitive.lightInverseBg,
    bgOverlay: Color(0x8C0F0F10), // rgba(15,15,16,.55)
    fg: AkPrimitive.ink900,
    fgSecondary: AkPrimitive.ink700,
    fgMuted: AkPrimitive.ink600,
    fgSubtle: AkPrimitive.ink500,
    fgDisabled: AkPrimitive.ink300,
    fgInverse: AkPrimitive.white,
    accent: AkPrimitive.blue500,
    accentHover: AkPrimitive.blue600,
    accentFg: AkPrimitive.white,
    accentSubtle: Color(0x1A0098DC), // rgba(0,152,220,.10)
    accentMuted: Color(0x470098DC), // rgba(0,152,220,.28)
    accent2: AkPrimitive.yellow500,
    accent2Fg: AkPrimitive.lightInverseBg,
    toggleOn: AkPrimitive.blue600,
    link: AkPrimitive.blue700,
    linkHover: AkPrimitive.blue800,
    linkVisited: AkPrimitive.blueVisited,
    linkNew: AkPrimitive.red600,
    border: AkPrimitive.line300,
    borderSubtle: AkPrimitive.line200,
    borderStrong: AkPrimitive.line400,
    borderFocus: AkPrimitive.blue500,
    info: AkPrimitive.blue700,
    infoBg: Color(0x1A0098DC),
    success: AkPrimitive.green700,
    successBg: Color(0x1C2A7F4E),
    warning: AkPrimitive.amber700,
    warningBg: Color(0x1C9A6000),
    danger: AkPrimitive.red650,
    dangerBg: Color(0x1AC82A36),
    dangerSolid: AkPrimitive.red800,
    dangerSolidHover: AkPrimitive.red700,
    badgeNew: AkPrimitive.red600,
    stripeColor: Color(0x12000000), // rgba(0,0,0,.07)
    shadowMd: [
      BoxShadow(color: Color(0x1418252C), offset: Offset(0, 3), blurRadius: 10),
      BoxShadow(color: Color(0x0D18252C), offset: Offset(0, 1), blurRadius: 3),
    ],
    shadowLg: [
      BoxShadow(color: Color(0x1F18252C), offset: Offset(0, 10), blurRadius: 26),
      BoxShadow(color: Color(0x1218252C), offset: Offset(0, 2), blurRadius: 6),
    ],
    shadowAccent: [
      BoxShadow(color: Color(0x1A0098DC), spreadRadius: 3, blurRadius: 0),
    ],
  );

  /// 舞台悬浮 HUD 例外作用域：
  /// 供播放器浮层控件、编辑器舞台缩放条/对象胶囊/参考线使用，在亮色主题下亦固定深底高对比。
  static const hudOverlay = AkSemantic._(
    isLight: false,
    isHudOverlay: true,
    bgCanvas: Color(0xCC0F0F10),
    bgSurface: Color(0xD9141516),
    bgSurface2: Color(0xCC1A1B1C),
    bgSurface3: Color(0xE6232425),
    bgInset: Color(0x990F0F10),
    bgHover: Color(0x1FFFFFFF),
    bgActive: Color(0x33FFFFFF),
    bgInverse: AkPrimitive.white,
    bgOverlay: Color(0xC9000000),
    fg: AkPrimitive.darkFg,
    fgSecondary: AkPrimitive.darkFgSecondary,
    fgMuted: AkPrimitive.darkFgMuted,
    fgSubtle: AkPrimitive.darkFgSubtle,
    fgDisabled: AkPrimitive.darkFgDisabled,
    fgInverse: AkPrimitive.darkInverseFg,
    accent: AkPrimitive.cyan500,
    accentHover: AkPrimitive.cyan300,
    accentFg: AkPrimitive.black,
    accentSubtle: Color(0x2418D1FF),
    accentMuted: Color(0x5918D1FF),
    accent2: AkPrimitive.yellow500,
    accent2Fg: AkPrimitive.black,
    toggleOn: AkPrimitive.blue600,
    link: AkPrimitive.cyan400,
    linkHover: AkPrimitive.cyan300,
    linkVisited: AkPrimitive.cyan700,
    linkNew: AkPrimitive.red500,
    border: Color(0x59FFFFFF),
    borderSubtle: Color(0x33FFFFFF),
    borderStrong: Color(0x80FFFFFF),
    borderFocus: AkPrimitive.cyan500,
    info: AkPrimitive.cyan400,
    infoBg: Color(0x2418D1FF),
    success: AkPrimitive.green400,
    successBg: Color(0x2E2FAC78),
    warning: AkPrimitive.amber400,
    warningBg: Color(0x2EF49800),
    danger: AkPrimitive.red400,
    dangerBg: Color(0x2ED83C3C),
    dangerSolid: AkPrimitive.red800,
    dangerSolidHover: AkPrimitive.red700,
    badgeNew: AkPrimitive.red600,
    stripeColor: Color(0x1AFFFFFF),
    shadowMd: [
      BoxShadow(color: Color(0x80000000), offset: Offset(0, 4), blurRadius: 14),
    ],
    shadowLg: [
      BoxShadow(color: Color(0x99000000), offset: Offset(0, 12), blurRadius: 28),
    ],
    shadowAccent: [
      BoxShadow(color: Color(0x2418D1FF), spreadRadius: 3, blurRadius: 0),
    ],
  );
}
