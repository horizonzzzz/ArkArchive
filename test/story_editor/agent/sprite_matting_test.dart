import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/sprite_matting.dart';
import 'package:arknights_story_player/story_editor/agent/sprite_matting_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'agent_ui_test_helpers.dart';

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

void _setAlpha(Uint8List rgba, int width, int x, int y, int alpha) {
  rgba[(y * width + x) * 4 + 3] = alpha;
}

int _alphaAt(Uint8List rgba, int width, int x, int y) =>
    rgba[(y * width + x) * 4 + 3];

List<int> _rgbAt(Uint8List rgba, int width, int x, int y) {
  final offset = (y * width + x) * 4;
  return [rgba[offset], rgba[offset + 1], rgba[offset + 2]];
}

/// 8x8 红色纯色外圈 + 白色内部细节；顶部边缘含一个略偏色的背景像素。
Uint8List _solidBorderSprite() {
  final data = _solidImage(8, 8, const [255, 255, 255]);
  for (var y = 0; y < 8; y++) {
    for (var x = 0; x < 8; x++) {
      final border = x == 0 || y == 0 || x == 7 || y == 7;
      if (border) {
        _setPixel(
          data,
          8,
          x,
          y,
          x == 3 && y == 0 ? const [245, 0, 0] : const [255, 0, 0],
        );
      }
    }
  }
  return data;
}

Uint8List _transparentEdgeSprite() {
  final data = _solidImage(8, 8, const [200, 120, 40]);
  for (var x = 0; x < 8; x++) {
    _setAlpha(data, 8, x, 0, 0);
    _setAlpha(data, 8, x, 7, 0);
  }
  for (var y = 0; y < 8; y++) {
    _setAlpha(data, 8, 0, y, 0);
    _setAlpha(data, 8, 7, y, 0);
  }
  return data;
}

int _removedCount(WidgetTester tester) {
  final text = tester.widget<Text>(
    find.byKey(const Key('sprite-matting-stats')),
  );
  final match = RegExp(r'已抠除 (\d+) 像素').firstMatch(text.data ?? '');
  return int.parse(match!.group(1)!);
}

void main() {
  group('detectSolidBackground', () {
    test('识别纯色外框并返回背景色与一致性比例；已有透明边缘时不判定', () {
      final solid = _solidImage(12, 12, [250, 248, 244]);
      final detection = detectSolidBackground(solid, 12, 12);
      expect(detection.hasSolidBackground, isTrue);
      expect(detection.hasTransparentEdge, isFalse);
      expect(detection.bgR, 250);
      expect(detection.bgG, 248);
      expect(detection.bgB, 244);
      expect(detection.edgeUniformityRatio, closeTo(1.0, 0.001));

      final transparent = _solidImage(10, 10, [255, 255, 255]);
      for (var x = 0; x < 10; x++) {
        _setAlpha(transparent, 10, x, 0, 0);
        _setAlpha(transparent, 10, x, 9, 0);
      }
      for (var y = 0; y < 10; y++) {
        _setAlpha(transparent, 10, 0, y, 0);
        _setAlpha(transparent, 10, 9, y, 0);
      }
      final transparentDetection = detectSolidBackground(transparent, 10, 10);
      expect(transparentDetection.hasTransparentEdge, isTrue);
      expect(transparentDetection.hasSolidBackground, isFalse);
    });

    test('外框不一致超过 20% 时不判定纯色底；轻微色差在容差内仍判定', () {
      final mixed = _solidImage(10, 10, [255, 255, 255]);
      for (var y = 0; y < 10; y++) {
        for (var x = 5; x < 10; x++) {
          if (x == 0 || y == 0 || x == 9 || y == 9) {
            _setPixel(mixed, 10, x, y, [0, 0, 0]);
          }
        }
      }
      final mixedDetection = detectSolidBackground(mixed, 10, 10);
      expect(mixedDetection.hasSolidBackground, isFalse);
      expect(mixedDetection.hasTransparentEdge, isFalse);
      expect(mixedDetection.edgeUniformityRatio, lessThanOrEqualTo(0.8));

      final near = _solidImage(10, 10, [245, 245, 245]);
      for (var x = 0; x < 10; x++) {
        _setPixel(near, 10, x, 0, [255, 255, 255]);
        _setPixel(near, 10, x, 9, [240, 240, 240]);
      }
      final nearDetection = detectSolidBackground(
        near,
        10,
        10,
        cornerTolerance: 18,
      );
      expect(nearDetection.hasSolidBackground, isTrue);
      expect(nearDetection.edgeUniformityRatio, greaterThan(0.8));
    });
  });

  group('removeEdgeConnectedBackground', () {
    test('移除边缘连通白底并保留主体内部白色细节；四连通不穿透轮廓；原图不被修改', () {
      const width = 12;
      const height = 12;
      final original = _solidImage(width, height, [255, 255, 255]);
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
      expect(_alphaAt(result.rgba, width, 0, 0), 0);
      expect(_alphaAt(result.rgba, width, 6, 1), 0);
      expect(_alphaAt(result.rgba, width, 3, 3), 255);
      expect(_alphaAt(result.rgba, width, 9, 9), 255);
      expect(_alphaAt(result.rgba, width, 6, 6), 255);
      expect(_rgbAt(result.rgba, width, 6, 6), [255, 255, 255]);
      expect(original, orderedEquals(snapshot));
      expect(identical(result.rgba, original), isFalse);

      final diagonal = _solidImage(5, 5, [0, 0, 0]);
      _setPixel(diagonal, 5, 0, 0, [255, 255, 255]);
      _setPixel(diagonal, 5, 1, 1, [255, 255, 255]);
      final diagonalResult = removeEdgeConnectedBackground(
        diagonal,
        5,
        5,
        bgR: 255,
        bgG: 255,
        bgB: 255,
        tolerance: 10,
        feather: 0,
      );
      expect(diagonalResult.removedPixels, 1);
      expect(_alphaAt(diagonalResult.rgba, 5, 0, 0), 0);
      expect(_alphaAt(diagonalResult.rgba, 5, 1, 1), 255);
    });

    test('羽化过渡带按比例设置 alpha 且不穿透；feather=0 仅移除容差内背景像素', () {
      const width = 7;
      const height = 7;
      Uint8List buildRing() {
        final rgba = _solidImage(width, height, [255, 255, 255]);
        const featherColor = [230, 255, 255];
        for (var y = 2; y <= 4; y++) {
          for (var x = 2; x <= 4; x++) {
            if (x == 2 || x == 4 || y == 2 || y == 4) {
              _setPixel(rgba, width, x, y, featherColor);
            }
          }
        }
        return rgba;
      }

      final original = buildRing();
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
      expect(_alphaAt(result.rgba, width, 2, 2), 128);
      expect(_alphaAt(result.rgba, width, 2, 3), 128);
      expect(_alphaAt(result.rgba, width, 3, 3), 255);
      expect(_rgbAt(result.rgba, width, 3, 3), [255, 255, 255]);
      expect(original, orderedEquals(snapshot));

      final noFeather = removeEdgeConnectedBackground(
        buildRing(),
        width,
        height,
        bgR: 255,
        bgG: 255,
        bgB: 255,
        tolerance: 20,
        feather: 0,
      );
      expect(noFeather.featheredPixels, 0);
      expect(_alphaAt(noFeather.rgba, width, 0, 0), 0);
      expect(_alphaAt(noFeather.rgba, width, 2, 2), 255);
      expect(_alphaAt(noFeather.rgba, width, 3, 3), 255);
    });

    test('未传背景色时自动检测非纯色外框并原样返回副本；无效尺寸返回安全副本', () {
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

      final empty = Uint8List(0);
      final emptyResult = removeEdgeConnectedBackground(empty, 0, 0);
      expect(emptyResult.removedPixels, 0);
      expect(emptyResult.featheredPixels, 0);
      expect(emptyResult.rgba, isEmpty);
      expect(identical(emptyResult.rgba, empty), isFalse);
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

  group('SpriteMattingDialog', () {
    Widget wrapDialog(Widget child) =>
        wrapAgentWidget(Center(child: child), scrollable: false);

    testWidgets('检测纯色背景展示说明，调整容差与羽化更新去底计数', (tester) async {
      final rgba = _solidBorderSprite();
      await tester.pumpWidget(
        wrapDialog(
          Builder(
            builder: (context) => AkButton(
              key: const Key('open'),
              label: '打开',
              onPressed: () => showSpriteMattingDialog(
                context,
                rgba: rgba,
                width: 8,
                height: 8,
                initialTolerance: 0,
                initialFeather: 0,
              ),
            ),
          ),
        ),
      );
      await tapKey(tester, 'open');

      expect(find.textContaining('检测到纯色背景'), findsOneWidget);
      expect(find.textContaining('仅从边缘连通区域抠除'), findsOneWidget);

      final before = _removedCount(tester);
      expect(before, greaterThanOrEqualTo(0));

      await tester.ensureVisible(
        find.byKey(const Key('sprite-matting-feather')),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const Key('sprite-matting-feather')),
        const Offset(200, 0),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      final statsText = tester.widget<Text>(
        find.byKey(const Key('sprite-matting-stats')),
      );
      final featherMatch = RegExp(r'羽化 (\d+) 像素')
          .firstMatch(statsText.data ?? '');
      expect(int.parse(featherMatch!.group(1)!), greaterThan(0));

      await tester.ensureVisible(
        find.byKey(const Key('sprite-matting-tolerance')),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const Key('sprite-matting-tolerance')),
        const Offset(400, 0),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      final afterTolerance = _removedCount(tester);
      expect(afterTolerance, greaterThan(before));
    });

    testWidgets('边缘已有透明区域时展示对应检测说明', (tester) async {
      final rgba = _transparentEdgeSprite();
      await tester.pumpWidget(
        wrapDialog(
          Builder(
            builder: (context) => AkButton(
              key: const Key('open'),
              label: '打开',
              onPressed: () => showSpriteMattingDialog(
                context,
                rgba: rgba,
                width: 8,
                height: 8,
              ),
            ),
          ),
        ),
      );
      await tapKey(tester, 'open');
      expect(find.textContaining('边缘已有透明区域'), findsOneWidget);
    });

    testWidgets('原样采用返回 useOriginal，采用去底结果返回 MattingResult，取消返回 null', (
      tester,
    ) async {
      final rgba = _solidBorderSprite();
      SpriteMattingResult? result;
      var opened = 0;

      await tester.pumpWidget(
        wrapDialog(
          Builder(
            builder: (context) => AkButton(
              key: const Key('open'),
              label: '打开',
              onPressed: () async {
                opened++;
                result = await showSpriteMattingDialog(
                  context,
                  rgba: rgba,
                  width: 8,
                  height: 8,
                  initialTolerance: 80,
                  initialFeather: 0,
                );
              },
            ),
          ),
        ),
      );

      Future<void> openDialog() async {
        await tapKey(tester, 'open');
      }

      await openDialog();
      await tapKey(tester, 'sprite-matting-cancel');
      expect(opened, 1);
      expect(result, isNull);

      await openDialog();
      await tapKey(tester, 'sprite-matting-original');
      expect(result, isNotNull);
      expect(result!.original, isTrue);
      expect(result!.matting, isNull);

      await openDialog();
      await tapKey(tester, 'sprite-matting-apply');
      expect(result, isNotNull);
      expect(result!.original, isFalse);
      final matting = result!.matting!;
      expect(matting.removedPixels, greaterThan(0));
      // 主体内部白色细节必须保留不透明。
      final center = ((4 * 8) + 4) * 4;
      expect(matting.rgba[center + 3], 255);
      // 被抠除的角落应变为透明。
      expect(matting.rgba[3], 0);
    });
  });
}
