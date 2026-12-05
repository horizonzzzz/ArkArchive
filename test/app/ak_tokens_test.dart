import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:arknights_story_player/app/theme/tokens/tokens.dart';

double _relativeLuminance(Color c) {
  double linear(double channel) => channel <= 0.03928
      ? channel / 12.92
      : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b);
}

double _contrastRatio(Color a, Color b) {
  final la = _relativeLuminance(a);
  final lb = _relativeLuminance(b);
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  group('AkSemantic 双主题对比度与色值定稿校验', () {
    test('暗色终端主题对齐中性灰与官网亮青', () {
      const s = AkSemantic.dark;
      expect(s.isLight, isFalse);
      expect(s.bgCanvas, const Color(0xFF0F0F10));
      expect(s.bgSurface, const Color(0xFF1A1B1C));
      expect(s.bgSurface2, const Color(0xFF232425));
      expect(s.bgSurface3, const Color(0xFF2D2E30));
      expect(s.accent, const Color(0xFF18D1FF));
      expect(s.accentHover, const Color(0xFF7EE5FF));
      expect(s.accentFg, const Color(0xFF000000));
    });

    test('亮色档案主题保留冷白纸面基底与游戏内蓝', () {
      const s = AkSemantic.light;
      expect(s.isLight, isTrue);
      expect(s.bgCanvas, const Color(0xFFF5F5F5));
      expect(s.bgSurface, const Color(0xFFFFFFFF));
      expect(s.bgSurface2, const Color(0xFFEEF1F3));
      expect(s.bgSurface3, const Color(0xFFE3E7EA));
      expect(s.accent, const Color(0xFF0098DC));
      expect(s.accentHover, const Color(0xFF0075A9));
      expect(s.accentFg, const Color(0xFFFFFFFF));
      expect(s.link, const Color(0xFF0072A8));
    });

    for (final entry in {
      'dark': AkSemantic.dark,
      'light': AkSemantic.light,
    }.entries) {
      test('${entry.key} 主题正文与状态色在表面上满足 WCAG AA 对比度', () {
        final s = entry.value;
        // 主文与二级正文在所有常规表面上 >= 4.5:1
        for (final bg in [s.bgCanvas, s.bgSurface, s.bgSurface2]) {
          expect(_contrastRatio(s.fg, bg), greaterThanOrEqualTo(4.5));
          expect(_contrastRatio(s.fgSecondary, bg), greaterThanOrEqualTo(4.5));
          expect(_contrastRatio(s.fgMuted, bg), greaterThanOrEqualTo(4.5));
        }
        // 链接与状态文字在主表面上 >= 4.5:1
        expect(_contrastRatio(s.link, s.bgSurface), greaterThanOrEqualTo(4.5));
        expect(_contrastRatio(s.info, s.bgSurface), greaterThanOrEqualTo(4.5));
        expect(
          _contrastRatio(s.success, s.bgSurface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(s.warning, s.bgSurface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(s.danger, s.bgSurface),
          greaterThanOrEqualTo(4.5),
        );
        // 反相按钮、主按钮（大控件 >= 3:1）、次强调黄、危险实底对比度
        expect(
          _contrastRatio(s.fgInverse, s.bgInverse),
          greaterThanOrEqualTo(10.0),
        );
        expect(
          _contrastRatio(s.accentFg, s.accent),
          greaterThanOrEqualTo(3.0),
        );
        expect(
          _contrastRatio(s.accent2Fg, s.accent2),
          greaterThanOrEqualTo(10.0),
        );
        expect(
          _contrastRatio(const Color(0xFFFFFFFF), s.dangerSolid),
          greaterThanOrEqualTo(7.0),
        );
      });
    }

    test('全平台按钮视觉高度上限 <= 38px', () {
      expect(AkSizing.buttonXs, 24);
      expect(AkSizing.buttonSm, 28);
      expect(AkSizing.buttonMd, 32);
      expect(AkSizing.buttonLg, lessThanOrEqualTo(38));
      expect(AkSizing.bottomNavHeight, 52);
    });
  });
}
