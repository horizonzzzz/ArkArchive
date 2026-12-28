import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/story_editor/agent/sprite_matting.dart';
import 'package:material_ui/material_ui.dart';

/// 去底对话框的最终选择。
class SpriteMattingResult {
  const SpriteMattingResult.useOriginal() : original = true, matting = null;

  const SpriteMattingResult.matting(MattingResult this.matting)
    : original = false;

  /// 用户选择保留原图，不应用去底结果。
  final bool original;
  final MattingResult? matting;
}

/// 立绘边缘纯色去底对话框。
///
/// 所有像素计算在 `sprite_matting.dart` 中完成；本组件只负责容差/羽化交互、
/// 棋盘格对比预览和结果选择。
class SpriteMattingDialog extends StatefulWidget {
  const SpriteMattingDialog({
    super.key,
    required this.rgba,
    required this.width,
    required this.height,
    this.initialTolerance = 24,
    this.initialFeather = 10,
  });

  final Uint8List rgba;
  final int width;
  final int height;
  final double initialTolerance;
  final double initialFeather;

  @override
  State<SpriteMattingDialog> createState() => _SpriteMattingDialogState();
}

enum _PreviewMode { compare, original, result }

class _SpriteMattingDialogState extends State<SpriteMattingDialog> {
  late SolidBackgroundDetection _detection;
  late MattingResult _result;
  late double _tolerance;
  late double _feather;
  _PreviewMode _mode = _PreviewMode.compare;

  ui.Image? _originalImage;
  ui.Image? _resultImage;
  int _decodeToken = 0;
  Timer? _recomputeTimer;

  @override
  void initState() {
    super.initState();
    _tolerance = widget.initialTolerance.clamp(0, 100).toDouble();
    _feather = widget.initialFeather.clamp(0, 32).toDouble();
    _detection = detectSolidBackground(
      widget.rgba,
      widget.width,
      widget.height,
    );
    _result = _computeMatting();
    _decodeOriginal();
    _decodeResult();
  }

  @override
  void dispose() {
    _recomputeTimer?.cancel();
    _originalImage?.dispose();
    _resultImage?.dispose();
    super.dispose();
  }

  MattingResult _computeMatting() {
    return removeEdgeConnectedBackground(
      widget.rgba,
      widget.width,
      widget.height,
      bgR: _detection.hasSolidBackground ? _detection.bgR : null,
      bgG: _detection.hasSolidBackground ? _detection.bgG : null,
      bgB: _detection.hasSolidBackground ? _detection.bgB : null,
      tolerance: _tolerance,
      feather: _feather,
    );
  }

  void _decodeOriginal() {
    _decode(widget.rgba, (image) {
      _originalImage?.dispose();
      _originalImage = image;
    });
  }

  void _decodeResult() {
    final token = ++_decodeToken;
    final pixels = Uint8List.fromList(_result.rgba);
    ui.decodeImageFromPixels(
      pixels,
      widget.width,
      widget.height,
      ui.PixelFormat.rgba8888,
      (image) {
        if (!mounted || token != _decodeToken) {
          image.dispose();
          return;
        }
        _resultImage?.dispose();
        setState(() => _resultImage = image);
      },
    );
  }

  void _decode(Uint8List rgba, void Function(ui.Image) onReady) {
    ui.decodeImageFromPixels(
      Uint8List.fromList(rgba),
      widget.width,
      widget.height,
      ui.PixelFormat.rgba8888,
      (image) {
        if (!mounted) {
          image.dispose();
          return;
        }
        onReady(image);
        setState(() {});
      },
    );
  }

  void _recompute() {
    _result = _computeMatting();
    _decodeResult();
    setState(() {});
  }

  void _scheduleRecompute() {
    _recomputeTimer?.cancel();
    _recomputeTimer = Timer(const Duration(milliseconds: 120), () {
      _recomputeTimer = null;
      if (!mounted) return;
      _recompute();
    });
  }

  void _resetToOriginal() {
    _recomputeTimer?.cancel();
    _recomputeTimer = null;
    _tolerance = 0;
    _feather = 0;
    _recompute();
  }

  String get _detectionNote {
    if (_detection.hasSolidBackground) {
      final ratio = (_detection.edgeUniformityRatio * 100).round();
      return '检测到纯色背景（RGB ${_detection.bgR}, ${_detection.bgG}, '
          '${_detection.bgB}，边缘一致度 $ratio%）。';
    }
    if (_detection.hasTransparentEdge) {
      return '边缘已有透明区域，无需去底也能保持透明。';
    }
    return '未检测到稳定的纯色背景；仍可手动调整容差尝试边缘去底。';
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return AkDialog(
      title: '边缘纯色去底',
      subtitle: '${widget.width} × ${widget.height}',
      size: AkDialogSize.lg,
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AkNotice(
              text: '检测说明：$_detectionNote',
              tone: _detection.hasSolidBackground
                  ? AkNoticeTone.success
                  : _detection.hasTransparentEdge
                  ? AkNoticeTone.info
                  : AkNoticeTone.warning,
              icon: Icons.center_focus_strong_outlined,
            ),
            const SizedBox(height: AkSpacing.s2),
            const AkNotice(
              text: '仅从边缘连通区域抠除，保护主体内部白色细节；被主体包围的白色区域不会被触碰。',
              tone: AkNoticeTone.info,
              icon: Icons.shield_outlined,
            ),
            const SizedBox(height: AkSpacing.s3),
            AkSegmentedControl<_PreviewMode>(
              expand: true,
              selected: _mode,
              onChanged: (value) => setState(() => _mode = value),
              segments: const [
                AkSegment(value: _PreviewMode.compare, label: '对比视图'),
                AkSegment(value: _PreviewMode.original, label: '原图'),
                AkSegment(value: _PreviewMode.result, label: '去底结果'),
              ],
            ),
            const SizedBox(height: AkSpacing.s3),
            Container(
              height: 240,
              decoration: BoxDecoration(
                border: Border.all(color: c.borderStrong),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CustomPaint(
                    painter: _MattingPreviewPainter(
                      original: _originalImage,
                      result: _resultImage,
                      mode: _mode,
                      light: c.bgCanvas.computeLuminance() < 0.5,
                      dividerColor: c.accent,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AkSpacing.s2),
            Text(
              '已抠除 ${_result.removedPixels} 像素 · 羽化 ${_result.featheredPixels} 像素',
              key: const Key('sprite-matting-stats'),
              style: TextStyle(color: c.fgSecondary, fontSize: 12),
            ),
            const SizedBox(height: AkSpacing.s3),
            _SliderRow(
              label: '容差',
              readout: '${_tolerance.round()}',
              child: AkSlider(
                key: const Key('sprite-matting-tolerance'),
                value: _tolerance,
                min: 0,
                max: 100,
                divisions: 100,
                readout: '${_tolerance.round()}',
                onChanged: (value) {
                  setState(() => _tolerance = value);
                  _scheduleRecompute();
                },
              ),
            ),
            _SliderRow(
              label: '羽化宽度',
              readout: '${_feather.round()} px',
              child: AkSlider(
                key: const Key('sprite-matting-feather'),
                value: _feather,
                min: 0,
                max: 32,
                divisions: 32,
                readout: '${_feather.round()} px',
                onChanged: (value) {
                  setState(() => _feather = value);
                  _scheduleRecompute();
                },
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: AkButton(
                key: const Key('sprite-matting-reset'),
                label: '还原原图（撤销去底）',
                icon: Icons.restore,
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: _resetToOriginal,
              ),
            ),
          ],
        ),
      ),
      actions: [
        AkButton(
          key: const Key('sprite-matting-cancel'),
          label: '取消',
          variant: AkButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        AkButton(
          key: const Key('sprite-matting-original'),
          label: '原样采用',
          onPressed: () =>
              Navigator.of(context)
                  .pop(const SpriteMattingResult.useOriginal()),
        ),
        AkButton(
          key: const Key('sprite-matting-apply'),
          label: '采用去底结果',
          variant: AkButtonVariant.primary,
          icon: Icons.check,
          onPressed: () {
            if (_recomputeTimer != null) {
              _recomputeTimer?.cancel();
              _recomputeTimer = null;
              _result = _computeMatting();
            }
            Navigator.of(context).pop(SpriteMattingResult.matting(_result));
          },
        ),
      ],
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.readout,
    required this.child,
  });

  final String label;
  final String readout;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AkSpacing.s2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(label, style: TextStyle(color: c.fg, fontSize: 13)),
              const Spacer(),
              Text(
                readout,
                style: TextStyle(color: c.fgSecondary, fontSize: 12),
              ),
            ],
          ),
          child,
        ],
      ),
    );
  }
}

class _MattingPreviewPainter extends CustomPainter {
  const _MattingPreviewPainter({
    required this.original,
    required this.result,
    required this.mode,
    required this.light,
    required this.dividerColor,
  });

  final ui.Image? original;
  final ui.Image? result;
  final _PreviewMode mode;
  final bool light;
  final Color dividerColor;

  @override
  void paint(Canvas canvas, Size size) {
    final checkerLight = light
        ? const Color(0xFFD9D9D9)
        : const Color(0xFF3A3D42);
    final checkerDark = light
        ? const Color(0xFFBFC2C6)
        : const Color(0xFF2A2D31);
    const cell = 12.0;
    final bgPaint = Paint();
    for (double y = 0; y < size.height; y += cell) {
      for (double x = 0; x < size.width; x += cell) {
        final even = ((x / cell).floor() + (y / cell).floor()).isEven;
        bgPaint.color = even ? checkerLight : checkerDark;
        canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), bgPaint);
      }
    }

    final imageForFit = result ?? original;
    if (imageForFit == null) return;
    final imageRect = _containRect(
      Size(imageForFit.width.toDouble(), imageForFit.height.toDouble()),
      size,
    );
    final paint = Paint()..filterQuality = FilterQuality.medium;

    switch (mode) {
      case _PreviewMode.original:
        final img = original;
        if (img != null) {
          canvas.drawImageRect(img, _fullRect(img), imageRect, paint);
        }
      case _PreviewMode.result:
        final img = result;
        if (img != null) {
          canvas.drawImageRect(img, _fullRect(img), imageRect, paint);
        }
      case _PreviewMode.compare:
        final mid = imageRect.center.dx;
        final leftClip = Rect.fromLTRB(
          imageRect.left,
          imageRect.top,
          mid,
          imageRect.bottom,
        );
        final rightClip = Rect.fromLTRB(
          mid,
          imageRect.top,
          imageRect.right,
          imageRect.bottom,
        );
        canvas.save();
        canvas.clipRect(leftClip);
        final orig = original;
        if (orig != null) {
          canvas.drawImageRect(orig, _fullRect(orig), imageRect, paint);
        }
        canvas.restore();
        canvas.save();
        canvas.clipRect(rightClip);
        final res = result;
        if (res != null) {
          canvas.drawImageRect(res, _fullRect(res), imageRect, paint);
        }
        canvas.restore();
        final divider = Paint()
          ..color = dividerColor
          ..strokeWidth = 2;
        canvas.drawLine(
          Offset(mid, imageRect.top),
          Offset(mid, imageRect.bottom),
          divider,
        );
        final tagBg = Paint()..color = const Color(0xAA000000);
        canvas.drawRect(
          Rect.fromLTWH(imageRect.left, imageRect.top, 56, 20),
          tagBg,
        );
        canvas.drawRect(
          Rect.fromLTWH(imageRect.right - 56, imageRect.top, 56, 20),
          tagBg,
        );
        _paintLabel(
          canvas,
          '原图',
          Offset(imageRect.left + 10, imageRect.top + 4),
        );
        _paintLabel(
          canvas,
          '去底',
          Offset(imageRect.right - 46, imageRect.top + 4),
        );
    }
  }

  void _paintLabel(Canvas canvas, String text, Offset offset) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 11),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, offset);
  }

  Rect _fullRect(ui.Image image) =>
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());

  Rect _containRect(Size source, Size target) {
    if (source.width <= 0 || source.height <= 0) {
      return Offset.zero & target;
    }
    final scale = math.min(
      target.width / source.width,
      target.height / source.height,
    );
    final width = source.width * scale;
    final height = source.height * scale;
    return Rect.fromLTWH(
      (target.width - width) / 2,
      (target.height - height) / 2,
      width,
      height,
    );
  }

  @override
  bool shouldRepaint(covariant _MattingPreviewPainter oldDelegate) {
    return oldDelegate.original != original ||
        oldDelegate.result != result ||
        oldDelegate.mode != mode ||
        oldDelegate.light != light ||
        oldDelegate.dividerColor != dividerColor;
  }
}

/// 弹出去底对话框；取消或点击遮罩返回 `null`。
Future<SpriteMattingResult?> showSpriteMattingDialog(
  BuildContext context, {
  required Uint8List rgba,
  required int width,
  required int height,
  double initialTolerance = 24,
  double initialFeather = 10,
  bool barrierDismissible = true,
}) {
  return showAkDialog<SpriteMattingResult>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (context) => SpriteMattingDialog(
      rgba: rgba,
      width: width,
      height: height,
      initialTolerance: initialTolerance,
      initialFeather: initialFeather,
    ),
  );
}
