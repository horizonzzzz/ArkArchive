import 'package:material_ui/material_ui.dart';

/// 1280×720 原版剧情舞台与底部对白区的共享排版规格，供播放器与离屏分享图同源复用。
abstract final class StoryStageLayout {
  static const double width = 1280.0;
  static const double height = 720.0;

  static const double dialogueMaskHeight = 182.0;
  static const double dialogueMaskAlpha = 0.85;
  static const double dialogueMaskStop = 0.6;

  static const double speakerLeft = 20.75;
  static const double speakerWidth = 312.3;
  static const double speakerTop = 622.9;
  static const double speakerMaxFontSize = 30.0;
  static const double speakerMinFontSize = 25.0;
  static const Color speakerColor = Color(0xff929292);

  static const double messageLeft = 382.28;
  static const double messageWidth = 735.0;
  static const double messageBaseTop = 626.5;
  static const double messageBaseHeight = 89.0;

  /// 根据对白正文排版高度计算顶边坐标，超出基准高度时向上抬升。
  static double messageTopForHeight(double height) =>
      messageBaseTop - (height - messageBaseHeight).clamp(0.0, double.infinity);
}

TextStyle storyDialogueStyle(String fontFamily) => TextStyle(
  fontFamily: fontFamily,
  fontSize: 24,
  fontWeight: FontWeight.w500,
  color: Colors.white,
  shadows: const [Shadow(color: Color(0xe6404040), blurRadius: 4)],
);

/// 未显示的字仍参与排版，避免打字机输出时整行跳动。
/// [colorTransform] 用于剧本纯文本阅读等浅色背景场景校正高亮度内联字色。
List<InlineSpan> storyTextSpans(
  String text,
  int revealed,
  TextStyle base, {
  Color Function(Color)? colorTransform,
}) {
  final result = <InlineSpan>[];
  final styles = <TextStyle>[base];
  var left = revealed;
  void append(String value) {
    final chars = value.runes.toList();
    final count = left.clamp(0, chars.length);
    if (count > 0) {
      result.add(
        TextSpan(
          text: String.fromCharCodes(chars.take(count)),
          style: styles.last,
        ),
      );
    }
    if (count < chars.length) {
      result.add(
        TextSpan(
          text: String.fromCharCodes(chars.skip(count)),
          style: styles.last.copyWith(
            color: Colors.transparent,
            shadows: const [],
          ),
        ),
      );
    }
    left -= count;
  }

  var start = 0;
  for (final match in RegExp(
    r'</?(?:color|b|i|size)(?:=[^>]*)?>',
    caseSensitive: false,
  ).allMatches(text)) {
    append(text.substring(start, match.start));
    final tag = match[0]!;
    if (tag.startsWith('</')) {
      if (styles.length > 1) styles.removeLast();
    } else {
      var style = styles.last;
      final lower = tag.toLowerCase();
      if (lower == '<b>') style = style.copyWith(fontWeight: FontWeight.bold);
      if (lower == '<i>') style = style.copyWith(fontStyle: FontStyle.italic);
      if (lower.startsWith('<color=')) {
        var hex = tag.substring(7, tag.length - 1).replaceFirst('#', '');
        if (hex.length == 6) hex = 'ff$hex';
        final value = int.tryParse(hex, radix: 16);
        if (value != null && hex.length == 8) {
          final raw = Color(value);
          style = style.copyWith(
            color: colorTransform != null ? colorTransform(raw) : raw,
          );
        }
      }
      if (lower.startsWith('<size=')) {
        final size = double.tryParse(tag.substring(6, tag.length - 1));
        if (size != null && size.isFinite) {
          style = style.copyWith(fontSize: size.clamp(8, 100));
        }
      }
      styles.add(style);
    }
    start = match.end;
  }
  append(text.substring(start));
  return result;
}
