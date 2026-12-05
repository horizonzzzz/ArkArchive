import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../tokens/tokens.dart';

/// 在不改变父级排版尺寸的情况下扩大紧凑控件的命中区域。
class AkTouchTarget extends SingleChildRenderObjectWidget {
  const AkTouchTarget({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderAkTouchTarget(AkSizing.touchExpandPad);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderAkTouchTarget).padding = AkSizing.touchExpandPad;
  }
}

class _RenderAkTouchTarget extends RenderProxyBox {
  _RenderAkTouchTarget(this._padding);

  double _padding;
  double get padding => _padding;
  set padding(double value) {
    if (_padding == value) return;
    _padding = value;
    markNeedsLayout();
  }

  BoxConstraints _inflate(BoxConstraints constraints) {
    final inset = padding * 2;
    return constraints.copyWith(
      minWidth: constraints.minWidth + inset,
      maxWidth: constraints.maxWidth + inset,
      minHeight: constraints.minHeight + inset,
      maxHeight: constraints.maxHeight + inset,
    );
  }

  double _inflateDimension(double dimension) =>
      dimension.isFinite ? dimension + padding * 2 : dimension;

  double _deflateDimension(double dimension) =>
      math.max(0.0, dimension - padding * 2).toDouble();

  @override
  double computeMinIntrinsicWidth(double height) {
    if (child == null) return 0.0;
    return _deflateDimension(
      child!.getMinIntrinsicWidth(_inflateDimension(height)),
    );
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    if (child == null) return 0.0;
    return _deflateDimension(
      child!.getMaxIntrinsicWidth(_inflateDimension(height)),
    );
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    if (child == null) return 0.0;
    return _deflateDimension(
      child!.getMinIntrinsicHeight(_inflateDimension(width)),
    );
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    if (child == null) return 0.0;
    return _deflateDimension(
      child!.getMaxIntrinsicHeight(_inflateDimension(width)),
    );
  }

  @override
  void performLayout() {
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child!.layout(_inflate(constraints), parentUsesSize: true);
    size = constraints.constrain(
      Size(
        _deflateDimension(child!.size.width),
        _deflateDimension(child!.size.height),
      ),
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    if (child == null) return constraints.smallest;
    final childSize = child!.getDryLayout(_inflate(constraints));
    return constraints.constrain(
      Size(
        _deflateDimension(childSize.width),
        _deflateDimension(childSize.height),
      ),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) {
      context.paintChild(child!, offset - Offset(padding, padding));
    }
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.translateByDouble(-padding, -padding, 0, 1);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final hitBounds = Rect.fromLTWH(
      -padding,
      -padding,
      size.width + padding * 2,
      size.height + padding * 2,
    );
    if (!hitBounds.contains(position)) return false;
    final hit = hitTestChildren(
      result,
      position: position + Offset(padding, padding),
    );
    if (hit) result.add(BoxHitTestEntry(this, position));
    return hit;
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      child?.hitTest(result, position: position) ?? false;
}
