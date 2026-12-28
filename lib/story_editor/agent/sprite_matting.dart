import 'dart:math' as math;
import 'dart:typed_data';

/// 纯色背景检测结果。
class SolidBackgroundDetection {
  const SolidBackgroundDetection({
    required this.hasSolidBackground,
    required this.hasTransparentEdge,
    required this.bgR,
    required this.bgG,
    required this.bgB,
    required this.edgeUniformityRatio,
  });

  final bool hasSolidBackground;
  final bool hasTransparentEdge;
  final int bgR;
  final int bgG;
  final int bgB;
  final double edgeUniformityRatio;
}

/// 立绘去底结果；[rgba] 始终是新的缓冲区，不修改输入。
class MattingResult {
  const MattingResult({
    required this.rgba,
    required this.width,
    required this.height,
    required this.removedPixels,
    required this.featheredPixels,
    required this.bgR,
    required this.bgG,
    required this.bgB,
  });

  final Uint8List rgba;
  final int width;
  final int height;
  final int removedPixels;
  final int featheredPixels;
  final int bgR;
  final int bgG;
  final int bgB;
}

/// 检测外框是否已有透明边缘，或是否由高一致性的纯色背景包围。
SolidBackgroundDetection detectSolidBackground(
  Uint8List rgba,
  int width,
  int height, {
  double cornerTolerance = 18,
}) {
  if (!_hasValidRgba(rgba, width, height)) {
    return const SolidBackgroundDetection(
      hasSolidBackground: false,
      hasTransparentEdge: false,
      bgR: 0,
      bgG: 0,
      bgB: 0,
      edgeUniformityRatio: 0,
    );
  }

  final borderIndices = _borderPixelIndices(width, height);
  var transparentCount = 0;
  for (final index in borderIndices) {
    if (rgba[index * 4 + 3] < 250) transparentCount++;
  }
  if (transparentCount / borderIndices.length >= 0.05) {
    return SolidBackgroundDetection(
      hasSolidBackground: false,
      hasTransparentEdge: true,
      bgR: 0,
      bgG: 0,
      bgB: 0,
      edgeUniformityRatio: 0,
    );
  }

  final reds = <int>[];
  final greens = <int>[];
  final blues = <int>[];
  for (final index in borderIndices) {
    final offset = index * 4;
    reds.add(rgba[offset]);
    greens.add(rgba[offset + 1]);
    blues.add(rgba[offset + 2]);
  }
  final bgR = _median(reds);
  final bgG = _median(greens);
  final bgB = _median(blues);

  var matching = 0;
  final toleranceSquared = cornerTolerance * cornerTolerance;
  for (final index in borderIndices) {
    final offset = index * 4;
    final dr = rgba[offset] - bgR;
    final dg = rgba[offset + 1] - bgG;
    final db = rgba[offset + 2] - bgB;
    if (dr * dr + dg * dg + db * db <= toleranceSquared) {
      matching++;
    }
  }
  final ratio = matching / borderIndices.length;
  final hasSolidBackground = ratio > 0.8;
  return SolidBackgroundDetection(
    hasSolidBackground: hasSolidBackground,
    hasTransparentEdge: false,
    bgR: hasSolidBackground ? bgR : 0,
    bgG: hasSolidBackground ? bgG : 0,
    bgB: hasSolidBackground ? bgB : 0,
    edgeUniformityRatio: ratio,
  );
}

/// 从画布四条边缘做 4-连通泛洪，仅移除与边缘连通的背景色像素。
///
/// 距离不超过 [tolerance] 的像素完全透明并继续扩展；距离在
/// `tolerance` 到 `tolerance + feather` 之间的像素线性羽化但不继续扩展。
/// 被非背景轮廓包围的主体内部纯色区域不会被触及。
MattingResult removeEdgeConnectedBackground(
  Uint8List rgba,
  int width,
  int height, {
  int? bgR,
  int? bgG,
  int? bgB,
  double tolerance = 24,
  double feather = 10,
}) {
  final output = Uint8List.fromList(rgba);
  if (!_hasValidRgba(rgba, width, height)) {
    return MattingResult(
      rgba: output,
      width: width,
      height: height,
      removedPixels: 0,
      featheredPixels: 0,
      bgR: bgR ?? 0,
      bgG: bgG ?? 0,
      bgB: bgB ?? 0,
    );
  }

  int resolvedR;
  int resolvedG;
  int resolvedB;
  if (bgR != null && bgG != null && bgB != null) {
    resolvedR = bgR;
    resolvedG = bgG;
    resolvedB = bgB;
  } else {
    final detection = detectSolidBackground(rgba, width, height);
    if (!detection.hasSolidBackground) {
      return MattingResult(
        rgba: output,
        width: width,
        height: height,
        removedPixels: 0,
        featheredPixels: 0,
        bgR: detection.bgR,
        bgG: detection.bgG,
        bgB: detection.bgB,
      );
    }
    resolvedR = bgR ?? detection.bgR;
    resolvedG = bgG ?? detection.bgG;
    resolvedB = bgB ?? detection.bgB;
  }

  final safeTolerance = tolerance < 0 ? 0.0 : tolerance;
  final safeFeather = feather < 0 ? 0.0 : feather;
  final upperBound = safeTolerance + safeFeather;
  final upperSquared = upperBound * upperBound;

  final visited = Uint8List(width * height);
  final queue = <int>[];
  final border = _borderPixelIndices(width, height);
  for (final index in border) {
    if (visited[index] != 0) continue;
    visited[index] = 1;
    queue.add(index);
  }

  var removedPixels = 0;
  var featheredPixels = 0;
  var head = 0;
  while (head < queue.length) {
    final index = queue[head++];
    final x = index % width;
    final y = index ~/ width;
    final offset = index * 4;
    final dr = output[offset] - resolvedR;
    final dg = output[offset + 1] - resolvedG;
    final db = output[offset + 2] - resolvedB;
    final distanceSquared = dr * dr + dg * dg + db * db;
    if (distanceSquared > upperSquared) continue;

    if (distanceSquared <= safeTolerance * safeTolerance) {
      if (output[offset + 3] != 0) {
        output[offset + 3] = 0;
        removedPixels++;
      }
      if (x > 0) _enqueue(index - 1, visited, queue);
      if (x + 1 < width) _enqueue(index + 1, visited, queue);
      if (y > 0) _enqueue(index - width, visited, queue);
      if (y + 1 < height) _enqueue(index + width, visited, queue);
      continue;
    }

    final originalAlpha = output[offset + 3];
    final ratio = safeFeather <= 0
        ? 0.0
        : ((math.sqrt(distanceSquared) - safeTolerance) / safeFeather).clamp(
            0.0,
            1.0,
          );
    final nextAlpha = (originalAlpha * ratio).round();
    if (nextAlpha != originalAlpha) {
      output[offset + 3] = nextAlpha;
      featheredPixels++;
    }
  }

  return MattingResult(
    rgba: output,
    width: width,
    height: height,
    removedPixels: removedPixels,
    featheredPixels: featheredPixels,
    bgR: resolvedR,
    bgG: resolvedG,
    bgB: resolvedB,
  );
}

bool _hasValidRgba(Uint8List rgba, int width, int height) =>
    width > 0 && height > 0 && rgba.length >= width * height * 4;

List<int> _borderPixelIndices(int width, int height) {
  if (width <= 0 || height <= 0) return const <int>[];
  if (width == 1) {
    return [for (var y = 0; y < height; y++) y];
  }
  if (height == 1) {
    return [for (var x = 0; x < width; x++) x];
  }
  final indices = <int>[];
  for (var x = 0; x < width; x++) {
    indices.add(x);
  }
  final bottom = (height - 1) * width;
  for (var x = 0; x < width; x++) {
    indices.add(bottom + x);
  }
  for (var y = 1; y < height - 1; y++) {
    indices.add(y * width);
    indices.add(y * width + width - 1);
  }
  return indices;
}

int _median(List<int> values) {
  if (values.isEmpty) return 0;
  final sorted = List<int>.from(values)..sort();
  return sorted[sorted.length ~/ 2];
}

void _enqueue(int index, Uint8List visited, List<int> queue) {
  if (visited[index] != 0) return;
  visited[index] = 1;
  queue.add(index);
}
