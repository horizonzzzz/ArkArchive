import 'package:flutter/painting.dart';

import 'semantic_colors.dart';

/// 剧情编辑器时间轴 5 类轨道色板（双主题可读性校准）。
class AkTrackPalette {
  const AkTrackPalette._({
    required this.cg,
    required this.character,
    required this.subtitle,
    required this.audio,
    required this.effect,
    required this.clipFg,
  });

  final Color cg;
  final Color character;
  final Color subtitle;
  final Color audio;
  final Color effect;
  final Color clipFg;

  static const dark = AkTrackPalette._(
    cg: Color(0xFF5D4B8A),
    character: Color(0xFF346657),
    subtitle: Color(0xFF8A5D2E),
    audio: Color(0xFF2B6378),
    effect: Color(0xFF87454D),
    clipFg: Color(0xFFF0F0F0),
  );

  /// 亮色主题采用高对比饱和压深底色 + 纯白字，保证白底轨道区清晰可辨。
  static const light = AkTrackPalette._(
    cg: Color(0xFF5A458F),
    character: Color(0xFF286956),
    subtitle: Color(0xFF8C5A20),
    audio: Color(0xFF1F637D),
    effect: Color(0xFF8F3842),
    clipFg: Color(0xFFFFFFFF),
  );

  static AkTrackPalette of(AkSemantic colors) => colors.isLight ? light : dark;

  /// 为不同说话人生成稳定且高对比的暗底色（双主题通用白字可读）。
  static Color speakerColor(String name, {required bool isLight}) {
    var hash = 0;
    for (final code in name.codeUnits) {
      hash = (hash * 31 + code) & 0x7fffffff;
    }
    final hue = (hash % 360).toDouble();
    return HSLColor.fromAHSL(1, hue, isLight ? 0.42 : 0.34, isLight ? 0.36 : 0.32)
        .toColor();
  }
}

/// 剧情编辑器分镜/指令 5 色标记点（双主题校准）。
abstract final class AkMarkerColors {
  static const _darkMap = <String, Color>{
    'amber': Color(0xFFFFB340),
    'red': Color(0xFFFF5C5C),
    'cyan': Color(0xFF18D1FF),
    'green': Color(0xFF4FD18F),
    'purple': Color(0xFFC678DD),
  };

  static const _lightMap = <String, Color>{
    'amber': Color(0xFF9A6000),
    'red': Color(0xFFC8102E),
    'cyan': Color(0xFF0072A8),
    'green': Color(0xFF2A7F4E),
    'purple': Color(0xFF7B3FA0),
  };

  static Color resolve(String key, AkSemantic colors) {
    final map = colors.isLight ? _lightMap : _darkMap;
    return map[key] ?? colors.accent;
  }

  static Map<String, Color> all(AkSemantic colors) =>
      colors.isLight ? _lightMap : _darkMap;
}

/// 编辑器舞台与分镜卡片固定暗底令牌（独立于应用亮暗主题）。
abstract final class AkEditorStageTokens {
  static const stageBackdrop = Color(0xFF0F0F10);
  static const stageFrame = Color(0xFF1A1B1C);
  static const cardBg = Color(0xFF141516);
  static const cardBgEmpty = Color(0xFF1D1F22);
  static const cardBgImage = Color(0xFF182832);
  static const snapGuide = Color(0xCC18D1FF);
  static const inheritedHighlight = Color(0xCCFFB340);
}
