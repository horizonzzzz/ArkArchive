import 'package:flutter/painting.dart';

/// ArkArchive 字体与 11 档字号阶梯。
///
/// 正文使用思源黑体（ArchiveSans），装饰大写/编号/HUD 数值使用 Bender。
abstract final class AkTypography {
  static const bender = 'Bender';
  static const sans = 'ArchiveSans';

  // ── 11 档字号阶梯 ──
  static const double overline = 11.0;
  static const double xs = 11.5;
  static const double sm = 12.0;
  static const double md = 13.0;
  static const double base = 14.0;
  static const double body = 15.0;
  static const double lg = 16.0;
  static const double xl = 18.0;
  static const double title = 22.0;
  static const double displaySm = 26.0;
  static const double displayLg = 40.0;
  static const double displayXl = 56.0;

  // ── 3 档行高 ──
  static const double lhTight = 1.05;
  static const double lhHeading = 1.25;
  static const double lhBody = 1.7;

  // ── 预设样式 ──
  static const tacticalCode = TextStyle(
    fontFamily: bender,
    fontFamilyFallback: [sans],
    fontWeight: FontWeight.w700,
    letterSpacing: 0.6,
  );

  static const overlineStyle = TextStyle(
    fontFamily: bender,
    fontFamilyFallback: [sans],
    fontSize: overline,
    fontWeight: FontWeight.w700,
    letterSpacing: 1.5, // ~0.14em
    height: lhTight,
  );

  static const control = TextStyle(
    fontFamily: sans,
    fontSize: md,
    fontWeight: FontWeight.w600,
    height: 1.2,
  );

  static const tabular = TextStyle(
    fontFamily: sans,
    fontFeatures: [FontFeature.tabularFigures()],
  );
}
