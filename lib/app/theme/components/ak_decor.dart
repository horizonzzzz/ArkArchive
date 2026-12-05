import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';

/// 选中角标三角（45° 直角三角形）。
///
/// 全局唯一选中记号，用于 Tab（6px）、Card（10px）、Chip（5px）、SideNav（6px）等。
class AkCornerMark extends StatelessWidget {
  const AkCornerMark({
    super.key,
    this.size = 8,
    this.color,
    this.alignment = Alignment.topLeft,
  });

  final double size;
  final Color? color;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final c = color ?? AkControlTheme.colorsOf(context).accent;
    return IgnorePointer(
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _CornerMarkPainter(color: c, alignment: alignment),
        ),
      ),
    );
  }
}

class _CornerMarkPainter extends CustomPainter {
  const _CornerMarkPainter({required this.color, required this.alignment});

  final Color color;
  final Alignment alignment;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final path = Path();
    if (alignment == Alignment.topRight) {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, 0)
        ..lineTo(size.width, size.height)
        ..close();
    } else if (alignment == Alignment.bottomRight) {
      path
        ..moveTo(size.width, 0)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
    } else if (alignment == Alignment.bottomLeft) {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
    } else {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, 0)
        ..lineTo(0, size.height)
        ..close();
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_CornerMarkPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.alignment != alignment;
}

/// 共享斜纹画笔（-45° 间隔条纹）。
///
/// 兼顾 danger 按钮/施工横幅与编辑器时间轴 Clip 的「跨镜继承 / 素材缺失」状态。
class AkHatchPainter extends CustomPainter {
  const AkHatchPainter({
    required this.color,
    this.stripeWidth = 6,
    this.gap = 8,
  });

  final Color color;
  final double stripeWidth;
  final double gap;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final paint = Paint()
      ..color = color
      ..strokeWidth = stripeWidth
      ..style = PaintingStyle.stroke;
    final step = stripeWidth + gap;
    final span = size.width + size.height;
    for (double x = -size.height; x < span; x += step) {
      canvas.drawLine(
        Offset(x, size.height),
        Offset(x + size.height, 0),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(AkHatchPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.stripeWidth != stripeWidth ||
      oldDelegate.gap != gap;
}

/// 6px 半调网点装饰画笔，仅用于大型封面或页头右侧低密度装饰。
class AkHalftonePainter extends CustomPainter {
  const AkHalftonePainter({
    required this.color,
    this.spacing = 6,
    this.dotRadius = 1.0,
  });

  final Color color;
  final double spacing;
  final double dotRadius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    for (double y = spacing / 2; y < size.height; y += spacing) {
      for (double x = spacing / 2; x < size.width; x += spacing) {
        canvas.drawCircle(Offset(x, y), dotRadius, paint);
      }
    }
  }

  @override
  bool shouldRepaint(AkHalftonePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.spacing != spacing ||
      oldDelegate.dotRadius != dotRadius;
}

/// 菱形母题（源石）：仅用于列表符号、Spinner 与节点指示。
class AkDiamondBullet extends StatelessWidget {
  const AkDiamondBullet({
    super.key,
    this.size = 6,
    this.color,
    this.filled = true,
  });

  final double size;
  final Color? color;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final c = color ?? AkControlTheme.colorsOf(context).accent;
    return Transform.rotate(
      angle: math.pi / 4,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: filled ? c : Colors.transparent,
          border: filled ? null : Border.all(color: c, width: 1.5),
        ),
      ),
    );
  }
}
