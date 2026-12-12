import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/stage_state.dart';
import 'package:arknights_story_player/story_player/ui/stage_painter.dart';
import 'package:arknights_story_player/story_player/ui/story_text.dart';

import 'collections_model.dart';

/// 电影字幕拼接长图单次最多拼接句数，避免图片过长导致内存占用过高。
const int kMaxStageCinemaLines = 8;

/// 分享图生成样式。
enum QuoteShareStyle {
  /// 高还原舞台截图 / 电影字幕拼接长图（仅播放器内可用）。
  stageCinema,

  /// 方舟工业风暗色档案摘录卡片。
  archiveDark,

  /// 明亮纸感档案摘录卡片。
  archiveLight,
}

/// 播放器当前舞台快照，供离屏高还原渲染分享图。
class StageCaptureContext {
  const StageCaptureContext({
    required this.state,
    required this.catalog,
    required this.textures,
    this.slideMask,
    this.slideMaskShader,
    this.sprites = const {},
    this.fontFamily = 'StoryNotoSans',
  });

  final StageState state;
  final MediaCatalog catalog;
  final Map<Uri, ui.Image> textures;
  final ui.Image? slideMask;
  final ui.FragmentShader? slideMaskShader;
  final Map<String, ui.Image> sprites;
  final String fontFamily;
}

/// 分享图渲染选项。
class QuoteShareOptions {
  const QuoteShareOptions({
    required this.style,
    this.includeDialogue = true,
    this.showSource = true,
    this.showNote = true,
    this.showWatermark = true,
    this.pixelRatio = 1.0,
  });

  final QuoteShareStyle style;

  /// 仅单句舞台截图有效：关闭时输出纯净 16:9 舞台画面（适合壁纸）。
  final bool includeDialogue;
  final bool showSource;
  final bool showNote;
  final bool showWatermark;
  final double pixelRatio;

  QuoteShareOptions copyWith({
    QuoteShareStyle? style,
    bool? includeDialogue,
    bool? showSource,
    bool? showNote,
    bool? showWatermark,
    double? pixelRatio,
  }) => QuoteShareOptions(
    style: style ?? this.style,
    includeDialogue: includeDialogue ?? this.includeDialogue,
    showSource: showSource ?? this.showSource,
    showNote: showNote ?? this.showNote,
    showWatermark: showWatermark ?? this.showWatermark,
    pixelRatio: pixelRatio ?? this.pixelRatio,
  );
}

/// 离屏渲染高还原剧情截图或电影字幕拼接长图，输出 PNG 字节。
Future<Uint8List> renderStageShareCard({
  required StageCaptureContext capture,
  required List<QuoteLine> lines,
  required String sourceLabel,
  String note = '',
  List<String> tags = const [],
  String doctorName = '博士',
  QuoteShareOptions options = const QuoteShareOptions(
    style: QuoteShareStyle.stageCinema,
  ),
}) async {
  const stageW = StoryStageLayout.width;
  const stageH = StoryStageLayout.height;
  final ratio = options.pixelRatio.clamp(0.75, 2.0);
  final font = capture.fontFamily;
  final baseStyle = storyDialogueStyle(font);
  final normalizedLines = [
    for (final line in lines)
      QuoteLine(
        commandIndex: line.commandIndex,
        line: line.line,
        type: line.type,
        speaker: StoryEngine.replaceNickname(line.speaker, doctorName),
        text: StoryEngine.replaceNickname(line.text, doctorName),
      ),
  ];

  // 先离屏渲染一份无 HUD 的 1280×720 基础舞台画面，供首帧与电影字幕拼接条复用。
  final stageRecorder = ui.PictureRecorder();
  final stageCanvas = Canvas(
    stageRecorder,
    const Rect.fromLTWH(0, 0, stageW, stageH),
  );
  stageCanvas.drawRect(
    const Rect.fromLTWH(0, 0, stageW, stageH),
    Paint()..color = const Color(0xFF000000),
  );
  StagePainter(
    capture.state,
    capture.catalog,
    capture.textures,
    capture.slideMask,
    capture.slideMaskShader,
    capture.sprites,
    fontFamily: font,
  ).paint(stageCanvas, const Size(stageW, stageH));
  final stagePicture = stageRecorder.endRecording();
  final baseStageImage = await stagePicture.toImage(
    stageW.toInt(),
    stageH.toInt(),
  );
  stagePicture.dispose();

  try {
    final showCinemaStrips =
        options.includeDialogue && normalizedLines.length > 1;
    final extraLines = showCinemaStrips
        ? normalizedLines.sublist(1)
        : const <QuoteLine>[];

    // 预排后续每一句的字幕条高度。
    final stripLayouts = <_CinemaStripLayout>[];
    for (final line in extraLines) {
      final layout = _layoutDialogueStrip(line, baseStyle);
      stripLayouts.add(layout);
    }

    // 预排批注块与页脚高度。
    final trimmedNote = note.trim();
    final hasNote = options.showNote && trimmedNote.isNotEmpty;
    final hasTags = options.showNote && tags.isNotEmpty;
    TextPainter? notePainter;
    var noteBlockHeight = 0.0;
    if (hasNote || hasTags) {
      if (hasNote) {
        notePainter = TextPainter(
          text: TextSpan(
            text: trimmedNote,
            style: const TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: 22,
              color: Color(0xFFE2E6EC),
              height: 1.55,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: stageW - 116);
      }
      noteBlockHeight =
          36 +
          (hasTags ? 40 : 0) +
          (notePainter != null ? notePainter.height + 10 : 0) +
          18;
    }

    final hasFooter =
        (options.showSource && sourceLabel.trim().isNotEmpty) ||
        options.showWatermark;
    final footerHeight = hasFooter ? 58.0 : 0.0;

    final totalStripsHeight = stripLayouts.fold<double>(
      0,
      (sum, item) => sum + item.height,
    );
    final totalHeight =
        stageH + totalStripsHeight + noteBlockHeight + footerHeight;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, stageW * ratio, totalHeight * ratio),
    );
    canvas.scale(ratio, ratio);

    // 整体底色。
    canvas.drawRect(
      Rect.fromLTWH(0, 0, stageW, totalHeight),
      Paint()..color = const Color(0xFF0E1014),
    );

    // 1. 首帧完整舞台画面。
    canvas.drawImage(baseStageImage, Offset.zero, Paint());

    // 若开启对白框，在首帧底部绘制第一句（或当前舞台对白）。
    if (options.includeDialogue && normalizedLines.isNotEmpty) {
      _paintFirstFrameDialogue(
        canvas,
        normalizedLines.first,
        baseStyle,
        stageW,
        stageH,
      );
    }

    // 2. 电影字幕拼接条（第 2..N 句）。
    var y = stageH;
    for (final strip in stripLayouts) {
      final h = strip.height;
      // 从舞台底部裁切对应高度的氛围底图，营造电影截图拼接层次。
      final srcTop = (stageH - math.min(h, 190.0)).clamp(0.0, stageH - 1);
      final srcRect = Rect.fromLTWH(0, srcTop, stageW, stageH - srcTop);
      final dstRect = Rect.fromLTWH(0, y, stageW, h);
      canvas.drawImageRect(baseStageImage, srcRect, dstRect, Paint());

      // 深色暗幕渐变确保文字清晰可读。
      final overlayPaint = Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, y),
          Offset(0, y + h),
          [
            const Color(0xC20A0C10),
            const Color(0xEA07090C),
          ],
        );
      canvas.drawRect(dstRect, overlayPaint);

      // 顶部 1px 电影分帧线。
      canvas.drawLine(
        Offset(0, y + 0.5),
        Offset(stageW, y + 0.5),
        Paint()
          ..color = const Color(0x2EFFFFFF)
          ..strokeWidth = 1,
      );

      final textTop = y + (h - strip.messagePainter.height) / 2;
      if (strip.speakerPainter != null) {
        final speakerTop = y + math.max(24.0, (h - strip.speakerPainter!.height) / 2 - 4);
        strip.speakerPainter!.paint(
          canvas,
          Offset(
            StoryStageLayout.speakerLeft +
                StoryStageLayout.speakerWidth -
                strip.speakerPainter!.width,
            speakerTop,
          ),
        );
      }
      strip.messagePainter.paint(
        canvas,
        Offset(StoryStageLayout.messageLeft, textTop),
      );
      y += h;
    }

    // 3. 个人批注与标签栏（可选）。
    if (noteBlockHeight > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, y, stageW, noteBlockHeight),
        Paint()..color = const Color(0xFF151920),
      );
      canvas.drawLine(
        Offset(0, y + 0.5),
        Offset(stageW, y + 0.5),
        Paint()
          ..color = const Color(0xFF28303D)
          ..strokeWidth = 1,
      );
      // 左侧青色装饰竖条。
      canvas.drawRect(
        Rect.fromLTWH(38, y + 20, 4, noteBlockHeight - 40),
        Paint()..color = const Color(0xFF22BBFF),
      );

      var contentY = y + 20;
      if (hasTags) {
        var tagX = 62.0;
        for (final tag in tags) {
          final tp = TextPainter(
            text: TextSpan(
              text: '# $tag',
              style: const TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Color(0xFF6DD3FF),
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          final pillW = tp.width + 20;
          if (tagX + pillW > stageW - 44) {
            tp.dispose();
            break;
          }
          canvas.drawRect(
            Rect.fromLTWH(tagX, contentY, pillW, 28),
            Paint()..color = const Color(0xFF1E2A36),
          );
          tp.paint(canvas, Offset(tagX + 10, contentY + 4));
          tp.dispose();
          tagX += pillW + 10;
        }
        contentY += 40;
      }

      if (notePainter != null) {
        notePainter.paint(canvas, Offset(62, contentY));
        notePainter.dispose();
      }
      y += noteBlockHeight;
    }

    // 4. 出处与档案室水印栏（可选）。
    if (hasFooter) {
      canvas.drawRect(
        Rect.fromLTWH(0, y, stageW, footerHeight),
        Paint()..color = const Color(0xFF0E1117),
      );
      canvas.drawLine(
        Offset(0, y + 0.5),
        Offset(stageW, y + 0.5),
        Paint()
          ..color = const Color(0xFF232A35)
          ..strokeWidth = 1,
      );
      if (options.showSource && sourceLabel.trim().isNotEmpty) {
        final srcPainter = TextPainter(
          text: TextSpan(
            text: sourceLabel.trim(),
            style: const TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: 18,
              color: Color(0xFFAEB6C2),
            ),
          ),
          maxLines: 1,
          ellipsis: '…',
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: stageW - 360);
        srcPainter.paint(
          canvas,
          Offset(38, y + (footerHeight - srcPainter.height) / 2),
        );
        srcPainter.dispose();
      }
      if (options.showWatermark) {
        final markPainter = TextPainter(
          text: const TextSpan(
            text: 'ARKARCHIVE // 方舟档案室',
            style: TextStyle(
              fontFamily: AkTypography.bender,
              fontFamilyFallback: [AkTypography.sans],
              fontSize: 16,
              letterSpacing: 1.2,
              color: Color(0xFF6B7482),
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        markPainter.paint(
          canvas,
          Offset(
            stageW - 38 - markPainter.width,
            y + (footerHeight - markPainter.height) / 2,
          ),
        );
        markPainter.dispose();
      }
    }

    for (final strip in stripLayouts) {
      strip.dispose();
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(
      (stageW * ratio).round(),
      (totalHeight * ratio).round(),
    );
    picture.dispose();
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        throw StateError('无法编码 PNG 图片');
      }
      return byteData.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    baseStageImage.dispose();
  }
}

/// 离屏渲染方舟工业风「档案摘录长图卡片」（无需打开播放器或联网加载立绘）。
Future<Uint8List> renderArchiveQuoteCard({
  required List<QuoteLine> lines,
  required String sourceLabel,
  String note = '',
  List<String> tags = const [],
  String doctorName = '博士',
  QuoteShareOptions options = const QuoteShareOptions(
    style: QuoteShareStyle.archiveDark,
  ),
}) async {
  final isLight = options.style == QuoteShareStyle.archiveLight;
  const cardW = 1080.0;
  const padX = 64.0;
  final innerW = cardW - padX * 2;
  final ratio = options.pixelRatio.clamp(0.75, 2.0);

  final bgCanvas = isLight ? const Color(0xFFECEFF4) : const Color(0xFF0E1116);
  final bgCard = isLight ? const Color(0xFFFFFFFF) : const Color(0xFF161B23);
  final bgNote = isLight ? const Color(0xFFF3F6FA) : const Color(0xFF1D2430);
  final borderCol = isLight ? const Color(0xFFD2DAE5) : const Color(0xFF283140);
  final accentCol = isLight ? const Color(0xFF0284C7) : const Color(0xFF22BBFF);
  final fgPrimary = isLight ? const Color(0xFF151922) : const Color(0xFFF2F5F8);
  final fgSecondary = isLight
      ? const Color(0xFF475569)
      : const Color(0xFFAEB7C4);
  final fgMuted = isLight ? const Color(0xFF64748B) : const Color(0xFF7B8594);

  final normalizedLines = [
    for (final line in lines)
      QuoteLine(
        commandIndex: line.commandIndex,
        line: line.line,
        type: line.type,
        speaker: StoryEngine.replaceNickname(line.speaker, doctorName),
        text: StoryEngine.plainText(
          StoryEngine.replaceNickname(line.text, doctorName),
        ),
      ),
  ];

  // 预排头部出处。
  final headerTop = 56.0;
  TextPainter? sourcePainter;
  var headerHeight = 62.0;
  if (options.showSource && sourceLabel.trim().isNotEmpty) {
    sourcePainter = TextPainter(
      text: TextSpan(
        text: sourceLabel.trim(),
        style: TextStyle(
          fontFamily: AkTypography.sans,
          fontSize: 24,
          fontWeight: FontWeight.w600,
          color: fgSecondary,
          height: 1.4,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: innerW - 24);
    headerHeight += sourcePainter.height + 18;
  }

  // 预排正文台词流（单句使用更有呼吸感的大字号，多句使用对话流排布）。
  final singleLineMode = normalizedLines.length == 1;
  final bodyFontSize = singleLineMode ? 34.0 : 27.0;
  final linePainters = <_ArchiveLineLayout>[];
  var bodyHeight = 0.0;
  for (final line in normalizedLines) {
    TextPainter? sp;
    if (line.speaker.trim().isNotEmpty) {
      sp = TextPainter(
        text: TextSpan(
          text: line.speaker.trim(),
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: singleLineMode ? 24 : 21,
            fontWeight: FontWeight.w700,
            color: accentCol,
            height: 1.35,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: innerW);
    }
    final tp = TextPainter(
      text: TextSpan(
        text: line.text,
        style: TextStyle(
          fontFamily: AkTypography.sans,
          fontSize: bodyFontSize,
          color: fgPrimary,
          height: 1.65,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: innerW - (singleLineMode ? 0 : 12));
    final blockH =
        (sp != null ? sp.height + 8 : 0) +
        tp.height +
        (singleLineMode ? 12 : 28);
    linePainters.add(_ArchiveLineLayout(sp, tp, blockH));
    bodyHeight += blockH;
  }

  // 预排标签与批注。
  final trimmedNote = note.trim();
  final showNoteBlock =
      options.showNote && (trimmedNote.isNotEmpty || tags.isNotEmpty);
  TextPainter? notePainter;
  var noteSectionH = 0.0;
  if (showNoteBlock) {
    if (trimmedNote.isNotEmpty) {
      notePainter = TextPainter(
        text: TextSpan(
          text: trimmedNote,
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: 22,
            color: fgSecondary,
            height: 1.6,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: innerW - 56);
    }
    noteSectionH =
        28 +
        (tags.isNotEmpty ? 42 : 0) +
        (notePainter != null ? notePainter.height + 12 : 0) +
        24;
  }

  final footerH = options.showWatermark ? 66.0 : 26.0;
  final cardInnerHeight =
      48 + headerHeight + 24 + bodyHeight + (showNoteBlock ? noteSectionH + 24 : 0) + footerH;
  final totalHeight = headerTop + cardInnerHeight + 56;

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(
    recorder,
    Rect.fromLTWH(0, 0, cardW * ratio, totalHeight * ratio),
  );
  canvas.scale(ratio, ratio);

  // 背景。
  canvas.drawRect(
    Rect.fromLTWH(0, 0, cardW, totalHeight),
    Paint()..color = bgCanvas,
  );

  // 主卡片框架。
  final cardRect = Rect.fromLTWH(32, 32, cardW - 64, totalHeight - 64);
  canvas.drawRect(cardRect, Paint()..color = bgCard);
  canvas.drawRect(
    cardRect,
    Paint()
      ..color = borderCol
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2,
  );
  // 顶部青色工业饰条。
  canvas.drawRect(
    Rect.fromLTWH(cardRect.left, cardRect.top, 160, 5),
    Paint()..color = accentCol,
  );

  var y = cardRect.top + 44;

  // 档案眉标。
  final codePainter = TextPainter(
    text: TextSpan(
      text: 'EXCERPT // 台词摘录',
      style: TextStyle(
        fontFamily: AkTypography.bender,
        fontFamilyFallback: const [AkTypography.sans],
        fontSize: 18,
        letterSpacing: 1.5,
        fontWeight: FontWeight.w700,
        color: accentCol,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  codePainter.paint(canvas, Offset(padX, y));
  y += codePainter.height + 14;
  codePainter.dispose();

  if (sourcePainter != null) {
    sourcePainter.paint(canvas, Offset(padX, y));
    y += sourcePainter.height + 20;
    sourcePainter.dispose();
  }

  // 分隔线。
  canvas.drawLine(
    Offset(padX, y),
    Offset(cardW - padX, y),
    Paint()
      ..color = borderCol
      ..strokeWidth = 1.5,
  );
  y += 32;

  // 绘制对白内容。
  for (final item in linePainters) {
    if (item.speaker != null) {
      item.speaker!.paint(canvas, Offset(padX, y));
      y += item.speaker!.height + 8;
    }
    item.text.paint(canvas, Offset(padX + (singleLineMode ? 0 : 6), y));
    y += item.text.height + (singleLineMode ? 12 : 28);
    item.dispose();
  }

  // 绘制批注与标签块。
  if (showNoteBlock) {
    y += 12;
    final boxRect = Rect.fromLTWH(padX, y, innerW, noteSectionH);
    canvas.drawRect(boxRect, Paint()..color = bgNote);
    canvas.drawRect(
      Rect.fromLTWH(boxRect.left, boxRect.top, 4, boxRect.height),
      Paint()..color = accentCol,
    );
    var ny = boxRect.top + 20;
    if (tags.isNotEmpty) {
      var tx = boxRect.left + 24;
      for (final tag in tags) {
        final tp = TextPainter(
          text: TextSpan(
            text: '# $tag',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: accentCol,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final pillW = tp.width + 20;
        if (tx + pillW > boxRect.right - 20) {
          tp.dispose();
          break;
        }
        canvas.drawRect(
          Rect.fromLTWH(tx, ny, pillW, 30),
          Paint()..color = accentCol.withValues(alpha: isLight ? 0.12 : 0.18),
        );
        tp.paint(canvas, Offset(tx + 10, ny + 4));
        tp.dispose();
        tx += pillW + 10;
      }
      ny += 42;
    }
    if (notePainter != null) {
      notePainter.paint(canvas, Offset(boxRect.left + 24, ny));
      notePainter.dispose();
    }
    y += noteSectionH;
  }

  // 底部水印。
  if (options.showWatermark) {
    final footY = cardRect.bottom - 48;
    canvas.drawLine(
      Offset(padX, footY - 16),
      Offset(cardW - padX, footY - 16),
      Paint()
        ..color = borderCol
        ..strokeWidth = 1,
    );
    final mark = TextPainter(
      text: TextSpan(
        text: 'ARKARCHIVE // 方舟档案室',
        style: TextStyle(
          fontFamily: AkTypography.bender,
          fontFamilyFallback: const [AkTypography.sans],
          fontSize: 16,
          letterSpacing: 1.4,
          color: fgMuted,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    mark.paint(canvas, Offset(cardW - padX - mark.width, footY));
    mark.dispose();
  }

  final picture = recorder.endRecording();
  final image = await picture.toImage(
    (cardW * ratio).round(),
    (totalHeight * ratio).round(),
  );
  picture.dispose();
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) {
      throw StateError('无法编码 PNG 图片');
    }
    return byteData.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

void _paintFirstFrameDialogue(
  Canvas canvas,
  QuoteLine line,
  TextStyle base,
  double stageW,
  double stageH,
) {
  // 底部渐变遮罩，与 StoryStage 保持一致。
  final barRect = Rect.fromLTWH(
    0,
    stageH - StoryStageLayout.dialogueMaskHeight,
    stageW,
    StoryStageLayout.dialogueMaskHeight,
  );
  canvas.drawRect(
    barRect,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset(0, barRect.top),
        Offset(0, barRect.bottom),
        [
          Colors.transparent,
          Colors.black.withValues(alpha: StoryStageLayout.dialogueMaskAlpha),
        ],
        [0, StoryStageLayout.dialogueMaskStop],
      ),
  );
  final spans = storyTextSpans(line.text, line.text.runes.length, base);
  final messagePainter = TextPainter(
    text: TextSpan(children: spans),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: StoryStageLayout.messageWidth);
  final messageTop = StoryStageLayout.messageTopForHeight(
    messagePainter.height,
  );

  if (line.speaker.isNotEmpty) {
    final speakerPainter = _buildSpeakerPainter(line.speaker, base);
    speakerPainter.paint(
      canvas,
      Offset(
        StoryStageLayout.speakerLeft +
            StoryStageLayout.speakerWidth -
            speakerPainter.width,
        StoryStageLayout.speakerTop,
      ),
    );
    speakerPainter.dispose();
  }
  messagePainter.paint(canvas, Offset(StoryStageLayout.messageLeft, messageTop));
  messagePainter.dispose();
}

TextPainter _buildSpeakerPainter(String speaker, TextStyle base) {
  var nameSize = StoryStageLayout.speakerMaxFontSize;
  TextPainter? painter;
  while (nameSize >= StoryStageLayout.speakerMinFontSize) {
    painter?.dispose();
    painter = TextPainter(
      text: TextSpan(
        text: speaker,
        style: base.copyWith(
          fontSize: nameSize,
          color: StoryStageLayout.speakerColor,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    if (painter.width <= StoryStageLayout.speakerWidth ||
        nameSize == StoryStageLayout.speakerMinFontSize) {
      break;
    }
    nameSize--;
  }
  return painter!;
}

_CinemaStripLayout _layoutDialogueStrip(QuoteLine line, TextStyle base) {
  final spans = storyTextSpans(line.text, line.text.runes.length, base);
  final messagePainter = TextPainter(
    text: TextSpan(children: spans),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: StoryStageLayout.messageWidth);
  final speakerPainter = line.speaker.isNotEmpty
      ? _buildSpeakerPainter(line.speaker, base)
      : null;
  final contentHeight = math.max(
    messagePainter.height,
    speakerPainter?.height ?? 0,
  );
  final stripHeight = math.max(128.0, contentHeight + 52.0);
  return _CinemaStripLayout(speakerPainter, messagePainter, stripHeight);
}

class _CinemaStripLayout {
  const _CinemaStripLayout(this.speakerPainter, this.messagePainter, this.height);
  final TextPainter? speakerPainter;
  final TextPainter messagePainter;
  final double height;

  void dispose() {
    speakerPainter?.dispose();
    messagePainter.dispose();
  }
}

class _ArchiveLineLayout {
  const _ArchiveLineLayout(this.speaker, this.text, this.height);
  final TextPainter? speaker;
  final TextPainter text;
  final double height;

  void dispose() {
    speaker?.dispose();
    text.dispose();
  }
}
