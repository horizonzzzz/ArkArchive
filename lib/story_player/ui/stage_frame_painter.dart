import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/tokens/tokens.dart';

import '../data/media_catalog.dart';
import '../runtime/story_engine.dart';
import '../script.dart';
import '../stage_state.dart';
import 'stage_painter.dart';
import 'story_text.dart';

/// 视频导出画幅布局模式。
enum VideoCanvasLayout {
  /// 标准 16:9 横屏（适配 B 站等横屏平台）。
  landscape16x9,

  /// 9:16 竖屏包装（适配小红书 / 抖音短视频）。
  portrait9x16,

  /// 3:4 竖屏包装（适配小红书图文信息流）。
  portrait3x4,
}

/// 舞台通用内置资源（滑动遮罩、着色器、界面装饰图与剧情字体），供离线帧渲染复用。
class StageBundleResources {
  StageBundleResources({
    required this.sprites,
    this.slideMask,
    this.slideMaskShader,
    this.fontFamily = defaultFontFamily,
  });

  static const defaultFontFamily = 'StoryNotoSans';

  static const spriteAssetPaths = <String, String>{
    'stamp_back_shadow': 'assets/images/prts_ui/stamp_back_shadow.png',
    'stamp_back_gradient': 'assets/images/prts_ui/stamp_back_gradient.png',
    'stamp_frame_outer': 'assets/images/prts_ui/stamp_frame_outer.png',
    'stamp_frame_inner': 'assets/images/prts_ui/stamp_frame_inner.png',
    'stamp_icon_back': 'assets/images/prts_ui/icon_back.png',
    'stamp_icon_comps': 'assets/images/prts_ui/stamp_icon_comps.png',
    'stamp_icon_start': 'assets/images/prts_ui/stamp_icon_start.png',
    'interlude_icon_back': 'assets/images/prts_ui/icon_back.png',
    'interlude_common_frame':
        'assets/images/prts_ui/interlude_common_frame.png',
    'interlude_gradient_v': 'assets/images/prts_ui/interlude_gradient_v.png',
    'showitem_photo_frame': 'assets/images/prts_ui/showitem_photo_frame.png',
    'showitem_cutin_header': 'assets/images/prts_ui/showitem_cutin_header.png',
  };

  final Map<String, ui.Image> sprites;
  final ui.Image? slideMask;
  final ui.FragmentShader? slideMaskShader;
  final String fontFamily;

  /// 加载随包内置的舞台装饰贴图、滑动遮罩着色器与剧情字体。
  /// 单项缺失时忽略而不中断主流程，与实时播放器降级行为一致。
  static Future<StageBundleResources> load({
    void Function(String warning)? onWarning,
  }) async {
    ui.FragmentShader? shader;
    ui.Image? mask;
    try {
      shader = (await ui.FragmentProgram.fromAsset(
        'assets/shaders/slide_mask.frag',
      )).fragmentShader();
      final data = await rootBundle.load(MediaCatalog.slideMaskAsset);
      final codec = await ui.instantiateImageCodec(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      try {
        mask = (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } catch (e) {
      onWarning?.call('滑动遮罩加载失败：$e');
    }

    final sprites = <String, ui.Image>{};
    for (final entry in spriteAssetPaths.entries) {
      try {
        final data = await rootBundle.load(entry.value);
        final codec = await ui.instantiateImageCodec(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        try {
          sprites[entry.key] = (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      } catch (e) {
        onWarning?.call('界面贴图加载失败：${entry.key}：$e');
      }
    }

    try {
      await (FontLoader(
        defaultFontFamily,
      )..addFont(rootBundle.load(MediaCatalog.fontAsset))).load();
    } catch (e) {
      onWarning?.call('剧情字体加载失败：$e');
    }

    return StageBundleResources(
      sprites: sprites,
      slideMask: mask,
      slideMaskShader: shader,
    );
  }

  void dispose() {
    slideMaskShader?.dispose();
    slideMask?.dispose();
    for (final image in sprites.values) {
      image.dispose();
    }
    sprites.clear();
  }
}

/// 离屏整帧渲染器：在纯 [Canvas] 上完整绘制 1280×720 舞台、对白、浮层与选项，
/// 并支持按 16:9 / 9:16 / 3:4 画幅合成视频帧 RGBA 字节。
class StageFramePainter {
  const StageFramePainter({
    required this.catalog,
    required this.textures,
    this.slideMask,
    this.slideMaskShader,
    this.sprites = const {},
    this.fontFamily = StageBundleResources.defaultFontFamily,
  });

  final MediaCatalog catalog;
  final Map<Uri, ui.Image> textures;
  final ui.Image? slideMask;
  final ui.FragmentShader? slideMaskShader;
  final Map<String, ui.Image> sprites;
  final String fontFamily;

  /// 在 1280×720 逻辑坐标系下绘制完整剧情帧（含底部对白、旁白/贴纸、计时器与选项）。
  void paintStageFrame(
    Canvas canvas,
    StageState state, {
    bool showDialogue = true,
    bool isTyping = false,
    String? highlightedChoiceValue,
  }) {
    const stageSize = Size(StoryStageLayout.width, StoryStageLayout.height);
    StagePainter(
      state,
      catalog,
      textures,
      slideMask,
      slideMaskShader,
      sprites,
      fontFamily: fontFamily,
    ).paint(canvas, stageSize);

    final base = storyDialogueStyle(fontFamily);

    if (showDialogue && state.dialogueVisible) {
      _paintDialogue(canvas, state, base, isTyping: isTyping);
    }

    final overlays = <OverlayText>[
      if (state.subtitle != null) state.subtitle!,
      ...state.stickers.values,
    ];
    for (final overlay in overlays) {
      if (overlay.visible && overlay.text.isNotEmpty) {
        _paintOverlayText(canvas, overlay, base);
      }
    }

    final timer = state.timer;
    if (timer != null && timer.visible) {
      _paintTimer(canvas, timer, base);
    }

    if (state.choices.isNotEmpty) {
      _paintChoices(
        canvas,
        state.choices,
        base,
        highlightedChoiceValue: highlightedChoiceValue,
      );
    }
  }

  /// 将当前舞台状态离屏渲染为指定分辨率的未压缩 RGBA 原始字节流（行优先，4 字节/像素）。
  Future<Uint8List> renderFrameRgba({
    required StageState state,
    required int width,
    required int height,
    required VideoCanvasLayout layout,
    bool showDialogue = true,
    bool isTyping = false,
    String? highlightedChoiceValue,
    String headerTitle = '',
    String headerSubtitle = '',
    bool showFanmadeNotice = false,
    double fadeOutAlpha = 0,
  }) async {
    assert(width > 0 && height > 0);
    if (layout == VideoCanvasLayout.landscape16x9) {
      return _renderLandscapeRgba(
        state: state,
        width: width,
        height: height,
        showDialogue: showDialogue,
        isTyping: isTyping,
        highlightedChoiceValue: highlightedChoiceValue,
        showFanmadeNotice: showFanmadeNotice,
        fadeOutAlpha: fadeOutAlpha,
      );
    }
    return _renderPortraitRgba(
      state: state,
      width: width,
      height: height,
      layout: layout,
      showDialogue: showDialogue,
      isTyping: isTyping,
      highlightedChoiceValue: highlightedChoiceValue,
      headerTitle: headerTitle,
      headerSubtitle: headerSubtitle,
      showFanmadeNotice: showFanmadeNotice,
      fadeOutAlpha: fadeOutAlpha,
    );
  }

  Future<Uint8List> _renderLandscapeRgba({
    required StageState state,
    required int width,
    required int height,
    required bool showDialogue,
    required bool isTyping,
    required String? highlightedChoiceValue,
    required bool showFanmadeNotice,
    required double fadeOutAlpha,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    );
    final sx = width / StoryStageLayout.width;
    final sy = height / StoryStageLayout.height;
    canvas.scale(sx, sy);
    paintStageFrame(
      canvas,
      state,
      showDialogue: showDialogue,
      isTyping: isTyping,
      highlightedChoiceValue: highlightedChoiceValue,
    );
    if (showFanmadeNotice) {
      _paintFanmadeNotice(
        canvas,
        const Size(StoryStageLayout.width, StoryStageLayout.height),
        bottomPadding: 14,
      );
    }
    if (fadeOutAlpha > 0) {
      canvas.drawRect(
        const Rect.fromLTWH(
          0,
          0,
          StoryStageLayout.width,
          StoryStageLayout.height,
        ),
        Paint()
          ..color = Colors.black.withValues(alpha: fadeOutAlpha.clamp(0, 1)),
      );
    }
    final picture = recorder.endRecording();
    ui.Image? image;
    try {
      image = await picture.toImage(width, height);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) {
        throw StateError('无法读取离屏帧 RGBA 像素数据');
      }
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image?.dispose();
      picture.dispose();
    }
  }

  Future<Uint8List> _renderPortraitRgba({
    required StageState state,
    required int width,
    required int height,
    required VideoCanvasLayout layout,
    required bool showDialogue,
    required bool isTyping,
    required String? highlightedChoiceValue,
    required String headerTitle,
    required String headerSubtitle,
    required bool showFanmadeNotice,
    required double fadeOutAlpha,
  }) async {
    // 先将标准 1280×720 舞台光栅化为中间 ui.Image（不读回 CPU 像素），
    // 供竖屏上下高斯模糊氛围底图与居中主舞台复用，避免对复杂立绘/Shader 重复录制两遍；
    // 全流程仅对最终合成的 finalImage 执行一次 toByteData，且静止帧在外层由 frameKey 复用跳过。
    final stageRecorder = ui.PictureRecorder();
    final stageCanvas = Canvas(
      stageRecorder,
      const Rect.fromLTWH(
        0,
        0,
        StoryStageLayout.width,
        StoryStageLayout.height,
      ),
    );
    paintStageFrame(
      stageCanvas,
      state,
      showDialogue: showDialogue,
      isTyping: isTyping,
      highlightedChoiceValue: highlightedChoiceValue,
    );
    final stagePicture = stageRecorder.endRecording();
    ui.Image? stageImage;
    ui.Picture? finalPicture;
    ui.Image? finalImage;
    try {
      stageImage = await stagePicture.toImage(
        StoryStageLayout.width.toInt(),
        StoryStageLayout.height.toInt(),
      );

      final w = width.toDouble();
      final h = height.toDouble();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, w, h));

      // 1. 暗色底 + 高斯模糊舞台氛围延伸，消除纯黑上下边框割裂感。
      canvas.drawRect(
        Rect.fromLTWH(0, 0, w, h),
        Paint()..color = const Color(0xFF0A0C10),
      );
      final bgScale = math.max(
        w / StoryStageLayout.width,
        h / StoryStageLayout.height,
      );
      final bgW = StoryStageLayout.width * bgScale;
      final bgH = StoryStageLayout.height * bgScale;
      final bgDst = Rect.fromLTWH((w - bgW) / 2, (h - bgH) / 2, bgW, bgH);
      canvas.saveLayer(
        Rect.fromLTWH(0, 0, w, h),
        Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28),
      );
      canvas.drawImageRect(
        stageImage,
        const Rect.fromLTWH(
          0,
          0,
          StoryStageLayout.width,
          StoryStageLayout.height,
        ),
        bgDst,
        Paint()..filterQuality = FilterQuality.low,
      );
      canvas.restore();
      canvas.drawRect(
        Rect.fromLTWH(0, 0, w, h),
        Paint()
          ..shader = ui.Gradient.linear(
            Offset.zero,
            Offset(0, h),
            const [Color(0xCC090B0F), Color(0x9E090B0F), Color(0xD8090B0F)],
            const [0.0, 0.5, 1.0],
          ),
      );

      // 2. 16:9 完整剧情主舞台：在 9:16 画面中略偏上以避开短视频底部文案区。
      final stageDstW = w;
      final stageDstH = w * 9 / 16;
      final stageTop = layout == VideoCanvasLayout.portrait9x16
          ? (h - stageDstH) * 0.44
          : (h - stageDstH) * 0.50;
      final stageDst = Rect.fromLTWH(0, stageTop, stageDstW, stageDstH);

      canvas.drawRect(
        stageDst.inflate(2),
        Paint()..color = const Color(0xFF000000),
      );
      canvas.drawImageRect(
        stageImage,
        const Rect.fromLTWH(
          0,
          0,
          StoryStageLayout.width,
          StoryStageLayout.height,
        ),
        stageDst,
        Paint()..filterQuality = FilterQuality.high,
      );
      final borderPaint = Paint()
        ..color = const Color(0x3DFFFFFF)
        ..strokeWidth = math.max(1.0, w / 720);
      canvas.drawLine(Offset(0, stageTop), Offset(w, stageTop), borderPaint);
      canvas.drawLine(
        Offset(0, stageTop + stageDstH),
        Offset(w, stageTop + stageDstH),
        borderPaint,
      );

      // 3. 顶部作品标题与幕名区（工业风青色强调条）。
      final title = headerTitle.trim();
      final subtitle = headerSubtitle.trim();
      if (title.isNotEmpty || subtitle.isNotEmpty) {
        final padX = w * 0.065;
        final headerBottom = stageTop - h * 0.035;
        final titleSize = (w * 0.037).clamp(24.0, 44.0);
        final subSize = (w * 0.022).clamp(16.0, 26.0);
        TextPainter? subPainter;
        if (subtitle.isNotEmpty) {
          subPainter = TextPainter(
            text: TextSpan(
              text: subtitle,
              style: TextStyle(
                fontFamily: fontFamily,
                fontSize: subSize,
                fontWeight: FontWeight.w500,
                color: const Color(0xCCCFD6E0),
                letterSpacing: 0.6,
              ),
            ),
            maxLines: 1,
            ellipsis: '…',
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: w - padX * 2 - 18);
        }
        TextPainter? titlePainter;
        if (title.isNotEmpty) {
          titlePainter = TextPainter(
            text: TextSpan(
              text: title,
              style: TextStyle(
                fontFamily: fontFamily,
                fontSize: titleSize,
                fontWeight: FontWeight.w700,
                color: const Color(0xFFF4F7FB),
                height: 1.25,
              ),
            ),
            maxLines: 2,
            ellipsis: '…',
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: w - padX * 2 - 18);
        }
        final blockH =
            (titlePainter?.height ?? 0) +
            (titlePainter != null && subPainter != null ? 8.0 : 0.0) +
            (subPainter?.height ?? 0);
        final blockTop = math.max(h * 0.08, headerBottom - blockH);
        canvas.drawRect(
          Rect.fromLTWH(padX, blockTop + 4, 4, math.max(20, blockH - 6)),
          Paint()..color = const Color(0xFF22BBFF),
        );
        var curY = blockTop;
        if (titlePainter != null) {
          titlePainter.paint(canvas, Offset(padX + 16, curY));
          curY += titlePainter.height + 8;
          titlePainter.dispose();
        }
        if (subPainter != null) {
          subPainter.paint(canvas, Offset(padX + 16, curY));
          subPainter.dispose();
        }
      }

      if (showFanmadeNotice) {
        _paintFanmadeNotice(
          canvas,
          Size(w, h),
          bottomPadding: layout == VideoCanvasLayout.portrait9x16
              ? h * 0.14
              : h * 0.05,
        );
      }

      if (fadeOutAlpha > 0) {
        canvas.drawRect(
          Rect.fromLTWH(0, 0, w, h),
          Paint()
            ..color = Colors.black.withValues(alpha: fadeOutAlpha.clamp(0, 1)),
        );
      }

      finalPicture = recorder.endRecording();
      finalImage = await finalPicture.toImage(width, height);
      final data = await finalImage.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (data == null) {
        throw StateError('无法读取竖屏离屏帧 RGBA 像素数据');
      }
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      finalImage?.dispose();
      finalPicture?.dispose();
      stageImage?.dispose();
      stagePicture.dispose();
    }
  }

  void _paintDialogue(
    Canvas canvas,
    StageState state,
    TextStyle base, {
    required bool isTyping,
  }) {
    final alpha = state.dialogueAlpha.clamp(0.0, 1.0);
    if (alpha <= 0) return;

    final needsLayer = alpha < 0.999;
    if (needsLayer) {
      canvas.saveLayer(
        const Rect.fromLTWH(
          0,
          0,
          StoryStageLayout.width,
          StoryStageLayout.height,
        ),
        Paint()..color = Color.fromRGBO(255, 255, 255, alpha),
      );
    }

    final maskTop =
        StoryStageLayout.height - StoryStageLayout.dialogueMaskHeight;
    final maskRect = Rect.fromLTWH(
      0,
      maskTop,
      StoryStageLayout.width,
      StoryStageLayout.dialogueMaskHeight,
    );
    canvas.drawRect(
      maskRect,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, maskTop),
          const Offset(0, StoryStageLayout.height),
          [
            Colors.transparent,
            Colors.black.withValues(alpha: StoryStageLayout.dialogueMaskAlpha),
          ],
          const [0.0, StoryStageLayout.dialogueMaskStop],
        ),
    );

    if (state.speaker.isNotEmpty) {
      var nameSize = StoryStageLayout.speakerMaxFontSize;
      TextPainter? speakerPainter;
      while (nameSize >= StoryStageLayout.speakerMinFontSize) {
        speakerPainter?.dispose();
        speakerPainter = TextPainter(
          text: TextSpan(
            text: state.speaker,
            style: base.copyWith(
              fontSize: nameSize,
              color: StoryStageLayout.speakerColor,
            ),
          ),
          textAlign: TextAlign.right,
          textDirection: TextDirection.ltr,
        )..layout();
        if (speakerPainter.width <= StoryStageLayout.speakerWidth ||
            nameSize <= StoryStageLayout.speakerMinFontSize) {
          break;
        }
        nameSize -= 1;
      }
      if (speakerPainter != null) {
        final dx =
            StoryStageLayout.speakerLeft +
            StoryStageLayout.speakerWidth -
            speakerPainter.width;
        speakerPainter.paint(canvas, Offset(dx, StoryStageLayout.speakerTop));
        speakerPainter.dispose();
      }
    }

    final messagePainter = _layoutMessage(state, base, state.revealed);
    final messageTop = StoryStageLayout.messageTopForHeight(
      messagePainter.height,
    );
    messagePainter.paint(
      canvas,
      Offset(StoryStageLayout.messageLeft, messageTop),
    );
    messagePainter.dispose();

    // 打字完成后的右下角继续三角，与 StoryStage 中 Icons.arrow_drop_down 位置对齐。
    if (!isTyping) {
      const cx = StoryStageLayout.width - 80 - 13;
      const cy = StoryStageLayout.height - 25 - 13;
      final path = Path()
        ..moveTo(cx - 6, cy - 3)
        ..lineTo(cx + 6, cy - 3)
        ..lineTo(cx, cy + 4)
        ..close();
      canvas.drawPath(path, Paint()..color = Colors.white70);
    }

    if (needsLayer) {
      canvas.restore();
    }
  }

  void _paintOverlayText(Canvas canvas, OverlayText overlay, TextStyle base) {
    final alpha = overlay.alpha.clamp(0.0, 1.0);
    if (alpha <= 0) return;

    final painter = _layoutOverlay(overlay, base, overlay.revealed);

    canvas.save();
    if (alpha < 0.999) {
      canvas.saveLayer(
        const Rect.fromLTWH(
          0,
          0,
          StoryStageLayout.width,
          StoryStageLayout.height,
        ),
        Paint()..color = Color.fromRGBO(255, 255, 255, alpha),
      );
    }
    final cx = overlay.x + overlay.width / 2;
    final cy = overlay.y + painter.height / 2;
    if (overlay.rotation != 0) {
      canvas.translate(cx, cy);
      canvas.rotate(overlay.rotation * math.pi / 180);
      canvas.translate(-cx, -cy);
    }
    painter.paint(canvas, Offset(overlay.x, overlay.y));
    if (alpha < 0.999) {
      canvas.restore();
    }
    canvas.restore();
    painter.dispose();
  }

  static TextPainter _layoutMessage(
    StageState state,
    TextStyle base,
    int revealed,
  ) => TextPainter(
    text: TextSpan(children: storyTextSpans(state.text, revealed, base)),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: StoryStageLayout.messageWidth);

  static TextPainter _layoutOverlay(
    OverlayText overlay,
    TextStyle base,
    int revealed,
  ) => TextPainter(
    text: TextSpan(
      children: storyTextSpans(
        overlay.text,
        revealed,
        base.copyWith(fontSize: overlay.size.clamp(8.0, 100.0)),
      ),
    ),
    textAlign: switch (overlay.alignment) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      _ => TextAlign.left,
    },
    textDirection: TextDirection.ltr,
  )..layout(minWidth: overlay.width, maxWidth: overlay.width);

  /// 检查完整显示时的字幕与对白正文排版区域。旋转字幕留给截图复核。
  static bool subtitleIntersectsDialogue(
    StageState state, {
    String fontFamily = StageBundleResources.defaultFontFamily,
  }) {
    final subtitle = state.subtitle;
    if (!state.dialogueVisible ||
        state.dialogueAlpha <= 0.1 ||
        state.text.trim().isEmpty ||
        subtitle == null ||
        !subtitle.visible ||
        subtitle.alpha <= 0.1 ||
        subtitle.width <= 0 ||
        subtitle.rotation != 0 ||
        subtitle.text.trim().isEmpty) {
      return false;
    }
    final base = storyDialogueStyle(fontFamily);
    final body = _layoutMessage(state, base, state.text.length);
    final overlay = _layoutOverlay(subtitle, base, subtitle.text.length);
    try {
      final bodyBounds = _lineBounds(
        body,
        StoryStageLayout.messageLeft,
        StoryStageLayout.messageTopForHeight(body.height),
      ).toList();
      return _lineBounds(
        overlay,
        subtitle.x,
        subtitle.y,
      ).any((line) => bodyBounds.any(line.overlaps));
    } finally {
      body.dispose();
      overlay.dispose();
    }
  }

  static Iterable<Rect> _lineBounds(
    TextPainter text,
    double x,
    double y,
  ) sync* {
    for (final line in text.computeLineMetrics()) {
      if (line.width <= 0) continue;
      yield Rect.fromLTWH(
        x + line.left,
        y + line.baseline - line.ascent,
        line.width,
        line.ascent + line.descent,
      );
    }
  }

  void _paintTimer(Canvas canvas, TimerSticker timer, TextStyle base) {
    final alpha = timer.alpha.clamp(0.0, 1.0);
    if (alpha <= 0) return;
    final seconds = timer.elapsedSeconds < 0 ? 0 : timer.elapsedSeconds;
    final h = (seconds ~/ 3600) % 24;
    final m = (seconds % 3600) ~/ 60;
    final s = seconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    final text = '${two(h)}:${two(m)}:${two(s)}';
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: base.copyWith(
          fontSize: timer.size.clamp(8.0, 100.0),
          color: Colors.white.withValues(alpha: alpha),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: timer.width);
    painter.paint(canvas, Offset(timer.x, timer.y));
    painter.dispose();
  }

  void _paintChoices(
    Canvas canvas,
    List<Choice> choices,
    TextStyle base, {
    String? highlightedChoiceValue,
  }) {
    const buttonWidth = 760.0;
    const buttonHeight = 64.0;
    const spacing = 16.0;
    final totalHeight =
        choices.length * buttonHeight +
        math.max(0, choices.length - 1) * spacing;
    final left = (StoryStageLayout.width - buttonWidth) / 2;
    var top = (StoryStageLayout.height - totalHeight) / 2;

    for (final choice in choices) {
      final selected =
          highlightedChoiceValue != null &&
          !choice.disabled &&
          choice.value == highlightedChoiceValue;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, buttonWidth, buttonHeight),
        const Radius.circular(4),
      );
      final bgColor = choice.disabled
          ? const Color(0xE01C1C1C)
          : selected
          ? const Color(0xF0204C66)
          : const Color(0xE8303030);
      canvas.drawRRect(rect, Paint()..color = bgColor);
      canvas.drawRRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = selected ? 2.5 : 1.0
          ..color = selected
              ? const Color(0xFF22BBFF)
              : const Color(0x55FFFFFF),
      );

      final labelPainter = TextPainter(
        text: TextSpan(
          text: choice.label,
          style: base.copyWith(
            fontSize: 20,
            color: choice.disabled ? const Color(0xFF8C8C8C) : Colors.white,
          ),
        ),
        textAlign: TextAlign.center,
        maxLines: 2,
        ellipsis: '…',
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: buttonWidth - 40);
      labelPainter.paint(
        canvas,
        Offset(
          left + (buttonWidth - labelPainter.width) / 2,
          top + (buttonHeight - labelPainter.height) / 2,
        ),
      );
      labelPainter.dispose();
      top += buttonHeight + spacing;
    }
  }

  void _paintFanmadeNotice(
    Canvas canvas,
    Size canvasSize, {
    required double bottomPadding,
  }) {
    final fontSize = (canvasSize.width * 0.0125).clamp(13.0, 22.0);
    final painter = TextPainter(
      text: TextSpan(
        text: '同人二创演出 · 非官方剧情',
        style: TextStyle(
          fontFamily: AkTypography.sans,
          fontSize: fontSize,
          fontWeight: FontWeight.w500,
          color: const Color(0xB8E6EDF5),
          shadows: const [Shadow(color: Color(0xCC000000), blurRadius: 4)],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final padX = canvasSize.width * 0.022;
    painter.paint(
      canvas,
      Offset(
        canvasSize.width - painter.width - padX,
        canvasSize.height - painter.height - bottomPadding,
      ),
    );
    painter.dispose();
  }
}

/// 从编译后的脚本中提取全部分支选项指令，供导出配置页展示路线选择器。
List<StoryDecisionPrompt> collectStoryDecisions(
  StoryScript script, {
  String doctorName = '博士',
}) {
  final result = <StoryDecisionPrompt>[];
  for (var i = 0; i < script.commands.length; i++) {
    final c = script.commands[i];
    if (c.tag != 'decision') continue;
    final rawOptions = c.value('options');
    if (rawOptions.isEmpty) continue;
    final options = rawOptions.split(';');
    final values = c
        .value('values')
        .split(';')
        .map((s) => s.trim())
        .toList(growable: false);
    final choices = <Choice>[];
    for (var j = 0; j < options.length; j++) {
      final raw = options[j];
      final disabled = raw.startsWith('&');
      final label = StoryEngine.replaceNickname(
        disabled ? raw.substring(1) : raw,
        doctorName,
      );
      final value = j < values.length && values[j].isNotEmpty ? values[j] : '0';
      choices.add(Choice(label, value, disabled: disabled));
    }
    if (choices.isNotEmpty) {
      result.add(
        StoryDecisionPrompt(commandIndex: i, line: c.line, choices: choices),
      );
    }
  }
  return result;
}

/// 脚本中的单个分支决策点摘要。
class StoryDecisionPrompt {
  const StoryDecisionPrompt({
    required this.commandIndex,
    required this.line,
    required this.choices,
  });

  final int commandIndex;
  final int line;
  final List<Choice> choices;

  /// 默认选择第一个未禁用的选项值。
  String get defaultChoiceValue {
    for (final choice in choices) {
      if (!choice.disabled) return choice.value;
    }
    return choices.first.value;
  }
}
