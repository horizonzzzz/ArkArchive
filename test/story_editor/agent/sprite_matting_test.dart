import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:arknights_story_player/story_editor/agent/sprite_matting.dart';

Uint8List _solidImage(int width, int height, List<int> color) {
  final rgba = Uint8List(width * height * 4);
  for (var i = 0; i < width * height; i++) {
    rgba[i * 4] = color[0];
    rgba[i * 4 + 1] = color[1];
    rgba[i * 4 + 2] = color[2];
    rgba[i * 4 + 3] = 255;
  }
  return rgba;
}

void _setPixel(Uint8List rgba, int width, int x, int y, List<int> color) {
  final offset = (y * width + x) * 4;
  rgba[offset] = color[0];
  rgba[offset + 1] = color[1];
  rgba[offset + 2] = color[2];
  rgba[offset + 3] = 255;
}

int _alphaAt(Uint8List rgba, int width, int x, int y) =>
    rgba[(y * width + x) * 4 + 3];

List<int> _rgbAt(Uint8List rgba, int width, int x, int y) {
  final offset = (y * width + x) * 4;
  return [rgba[offset], rgba[offset + 1], rgba[offset + 2]];
}

void main() {
  group('detectSolidBackground', () {
    test('识别不透明纯色外框并返回背景色与一致性比例', () {
      final rgba = _solidImage(12, 12, [250, 248, 244]);
      final detection = detectSolidBackground(rgba, 12, 12);
      expect(detection.hasSolidBackground, isTrue);
      expect(detection.hasTransparentEdge, isFalse);
      expect(detection.bgR, 250);
      expect(detection.bgG, 248);
      expect(detection.bgB, 244);
      expect(detection.edgeUniformityRatio, closeTo(1.0, 0.001));
    });

    test('已有透明边缘时返回 hasTransparentEdge 且不再判定纯色底', () {
      final rgba = _solidImage(10, 10, [255, 255, 255]);
      for (var x = 0; x < 10; x++) {
        rgba[x * 4 + 3] = 0;
        rgba[((9 * 10) + x) * 4 + 3] = 0;
      }
      for (var y = 0; y < 10; y++) {
        rgba[(y * 10) * 4 + 3] = 0;
        rgba[(y * 10 + 9) * 4 + 3] = 0;
      }
      final detection = detectSolidBackground(rgba, 10, 10);
      expect(detection.hasTransparentEdge, isTrue);
      expect(detection.hasSolidBackground, isFalse);
    });

    test('外框颜色不一致超过 20% 时不判定为纯色底', () {
      final rgba = _solidImage(10, 10, [255, 255, 255]);
      for (var y = 0; y < 10; y++) {
        for (var x = 5; x < 10; x++) {
          if (x == 0 || y == 0 || x == 9 || y == 9) {
            _setPixel(rgba, 10, x, y, [0, 0, 0]);
          }
        }
      }
      final detection = detectSolidBackground(rgba, 10, 10);
      expect(detection.hasSolidBackground, isFalse);
      expect(detection.hasTransparentEdge, isFalse);
      expect(detection.edgeUniformityRatio, lessThanOrEqualTo(0.8));
    });

    test('外框轻微色差在容差内仍判定为纯色底', () {
      final rgba = _solidImage(10, 10, [245, 245, 245]);
      // 让外框一半接近 255、一半接近 240，中位色约 245，距离均不超过 10。
      for (var x = 0; x < 10; x++) {
        _setPixel(rgba, 10, x, 0, [255, 255, 255]);
        _setPixel(rgba, 10, x, 9, [240, 240, 240]);
      }
      final detection = detectSolidBackground(
        rgba,
        10,
        10,
        cornerTolerance: 18,
      );
      expect(detection.hasSolidBackground, isTrue);
      expect(detection.edgeUniformityRatio, greaterThan(0.8));
    });
  });

  group('removeEdgeConnectedBackground', () {
    test('移除边缘连通白底并完整保留主体内部白色细节，原图不被修改', () {
      const width = 12;
      const height = 12;
      final original = _solidImage(width, height, [255, 255, 255]);
      // 7x7 黑色环（3..9），内部 5x5 为白色细节。
      for (var y = 3; y <= 9; y++) {
        for (var x = 3; x <= 9; x++) {
          if (x == 3 || x == 9 || y == 3 || y == 9) {
            _setPixel(original, width, x, y, [0, 0, 0]);
          }
        }
      }
      final snapshot = Uint8List.fromList(original);

      final result = removeEdgeConnectedBackground(original, width, height);

      expect(result.width, width);
      expect(result.height, height);
      expect(result.bgR, 255);
      expect(result.bgG, 255);
      expect(result.bgB, 255);
      // 外框白色：144 - 黑色环 24 - 内部白色 25 = 95。
      expect(result.removedPixels, 95);
      expect(result.featheredPixels, 0);

      // 外部背景透明。
      expect(_alphaAt(result.rgba, width, 0, 0), 0);
      expect(_alphaAt(result.rgba, width, 6, 1), 0);
      // 主体轮廓保持不透明。
      expect(_alphaAt(result.rgba, width, 3, 3), 255);
      expect(_alphaAt(result.rgba, width, 9, 9), 255);
      // 被黑色轮廓包围的内部白色细节必须保持原始 RGB 与 alpha。
      expect(_alphaAt(result.rgba, width, 6, 6), 255);
      expect(_rgbAt(result.rgba, width, 6, 6), [255, 255, 255]);
      // 原始输入完全未被修改。
      expect(original, orderedEquals(snapshot));
      expect(identical(result.rgba, original), isFalse);
    });

    test('羽化过渡带按比例设置 alpha 且不向主体内部穿透', () {
      const width = 7;
      const height = 7;
      final original = _solidImage(width, height, [255, 255, 255]);
      // 中心 3x3 的边框设为与白色距离 25 的浅色（tolerance=20, feather=10 -> 0.5）。
      const featherColor = [230, 255, 255];
      for (var y = 2; y <= 4; y++) {
        for (var x = 2; x <= 4; x++) {
          if (x == 2 || x == 4 || y == 2 || y == 4) {
            _setPixel(original, width, x, y, featherColor);
          }
        }
      }
      final snapshot = Uint8List.fromList(original);

      final result = removeEdgeConnectedBackground(
        original,
        width,
        height,
        bgR: 255,
        bgG: 255,
        bgB: 255,
        tolerance: 20,
        feather: 10,
      );

      // 外部白色背景 49 - 羽化环 8 - 中心 1 = 40。
      expect(result.removedPixels, 40);
      expect(result.featheredPixels, 8);
      expect(_alphaAt(result.rgba, width, 0, 0), 0);
      // 羽化环 alpha = round(255 * 0.5) = 128。
      expect(_alphaAt(result.rgba, width, 2, 2), 128);
      expect(_alphaAt(result.rgba, width, 2, 3), 128);
      // 羽化环阻挡继续穿透，中心白色保持完全不透明。
      expect(_alphaAt(result.rgba, width, 3, 3), 255);
      expect(_rgbAt(result.rgba, width, 3, 3), [255, 255, 255]);
      expect(original, orderedEquals(snapshot));
    });

    test('feather 设为 0 时仅移除容差内背景像素', () {
      const width = 7;
      const height = 7;
      final original = _solidImage(width, height, [255, 255, 255]);
      const nearColor = [230, 255, 255];
      for (var y = 2; y <= 4; y++) {
        for (var x = 2; x <= 4; x++) {
          if (x == 2 || x == 4 || y == 2 || y == 4) {
            _setPixel(original, width, x, y, nearColor);
          }
        }
      }

      final result = removeEdgeConnectedBackground(
        original,
        width,
        height,
        bgR: 255,
        bgG: 255,
        bgB: 255,
        tolerance: 20,
        feather: 0,
      );

      expect(result.featheredPixels, 0);
      expect(_alphaAt(result.rgba, width, 0, 0), 0);
      expect(_alphaAt(result.rgba, width, 2, 2), 255);
      expect(_alphaAt(result.rgba, width, 3, 3), 255);
    });

    test('未传背景色时自动检测非纯色外框并原样返回副本', () {
      final original = _solidImage(8, 8, [255, 255, 255]);
      for (var y = 0; y < 8; y++) {
        for (var x = 4; x < 8; x++) {
          if (x == 0 || y == 0 || x == 7 || y == 7) {
            _setPixel(original, 8, x, y, [0, 0, 0]);
          }
        }
      }
      final snapshot = Uint8List.fromList(original);

      final result = removeEdgeConnectedBackground(original, 8, 8);

      expect(result.removedPixels, 0);
      expect(result.featheredPixels, 0);
      expect(result.rgba, orderedEquals(snapshot));
      expect(identical(result.rgba, original), isFalse);
    });

    test('只从四连通边缘扩散，不被对角线缝隙绕过轮廓', () {
      const width = 5;
      const height = 5;
      final original = _solidImage(width, height, [0, 0, 0]);
      // 左上 (0,0) 与 (1,1) 是白色，但仅对角相邻；(1,0) 与 (0,1) 为黑色。
      _setPixel(original, width, 0, 0, [255, 255, 255]);
      _setPixel(original, width, 1, 1, [255, 255, 255]);
      // (1,1) 不在画布边缘，且没有通过 4-连通白色路径与边缘相连。
      final result = removeEdgeConnectedBackground(
        original,
        width,
        height,
        bgR: 255,
        bgG: 255,
        bgB: 255,
        tolerance: 10,
        feather: 0,
      );

      expect(result.removedPixels, 1);
      expect(_alphaAt(result.rgba, width, 0, 0), 0);
      expect(_alphaAt(result.rgba, width, 1, 1), 255);
    });

    test('无效尺寸返回安全副本且不越界', () {
      final empty = Uint8List(0);
      final result = removeEdgeConnectedBackground(empty, 0, 0);
      expect(result.removedPixels, 0);
      expect(result.featheredPixels, 0);
      expect(result.rgba, isEmpty);
      expect(identical(result.rgba, empty), isFalse);
    });

    test('宽或高为 1 时四边采样不重复索引并移除全部背景', () {
      final narrow = _solidImage(1, 4, [255, 255, 255]);
      final narrowResult = removeEdgeConnectedBackground(
        narrow,
        1,
        4,
        bgR: 255,
        bgG: 255,
        bgB: 255,
        tolerance: 10,
        feather: 0,
      );
      expect(narrowResult.removedPixels, 4);
      for (var y = 0; y < 4; y++) {
        expect(_alphaAt(narrowResult.rgba, 1, 0, y), 0);
      }

      final wide = _solidImage(4, 1, [255, 255, 255]);
      final wideResult = removeEdgeConnectedBackground(
        wide,
        4,
        1,
        bgR: 255,
        bgG: 255,
        bgB: 255,
        tolerance: 10,
        feather: 0,
      );
      expect(wideResult.removedPixels, 4);
      for (var x = 0; x < 4; x++) {
        expect(_alphaAt(wideResult.rgba, 4, x, 0), 0);
      }
    });
  });
}
