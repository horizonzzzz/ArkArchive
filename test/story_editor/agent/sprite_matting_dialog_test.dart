import 'dart:typed_data';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/sprite_matting_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: buildAppTheme(light: false),
    builder: (context, inner) => AkControlTheme(
      colors: AkSemantic.dark,
      child: inner ?? const SizedBox.shrink(),
    ),
    home: Scaffold(body: Center(child: child)),
  );
}

/// 8x8 红色纯色外圈 + 白色内部细节；顶部边缘含一个略偏色的背景像素。
Uint8List _solidBorderSprite() {
  const w = 8;
  const h = 8;
  final data = Uint8List(w * h * 4);
  void setPixel(int x, int y, int r, int g, int b, int a) {
    final i = (y * w + x) * 4;
    data[i] = r;
    data[i + 1] = g;
    data[i + 2] = b;
    data[i + 3] = a;
  }

  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final border = x == 0 || y == 0 || x == w - 1 || y == h - 1;
      if (!border) {
        setPixel(x, y, 255, 255, 255, 255);
      } else if (x == 3 && y == 0) {
        setPixel(x, y, 245, 0, 0, 255);
      } else {
        setPixel(x, y, 255, 0, 0, 255);
      }
    }
  }
  return data;
}

Uint8List _transparentEdgeSprite() {
  const w = 8;
  const h = 8;
  final data = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final border = x == 0 || y == 0 || x == w - 1 || y == h - 1;
      final i = (y * w + x) * 4;
      if (border) {
        data[i] = 0;
        data[i + 1] = 0;
        data[i + 2] = 0;
        data[i + 3] = 0;
      } else {
        data[i] = 200;
        data[i + 1] = 120;
        data[i + 2] = 40;
        data[i + 3] = 255;
      }
    }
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
  testWidgets('检测纯色背景展示说明，调整容差更新去底计数', (tester) async {
    final rgba = _solidBorderSprite();
    await tester.pumpWidget(
      _wrap(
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
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();

    expect(find.textContaining('检测到纯色背景'), findsOneWidget);
    expect(find.textContaining('仅从边缘连通区域抠除'), findsOneWidget);

    final before = _removedCount(tester);
    expect(before, greaterThanOrEqualTo(0));

    await tester.ensureVisible(find.byKey(const Key('sprite-matting-feather')));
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
      _wrap(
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
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
    expect(find.textContaining('边缘已有透明区域'), findsOneWidget);
  });

  testWidgets('原样采用返回 useOriginal，采用去底结果返回 MattingResult，取消返回 null', (
    tester,
  ) async {
    final rgba = _solidBorderSprite();
    SpriteMattingResult? result;
    var opened = 0;

    await tester.pumpWidget(
      _wrap(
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
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
    }

    await openDialog();
    await tester.tap(find.byKey(const Key('sprite-matting-cancel')));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(result, isNull);

    await openDialog();
    await tester.tap(find.byKey(const Key('sprite-matting-original')));
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.original, isTrue);
    expect(result!.matting, isNull);

    await openDialog();
    await tester.tap(find.byKey(const Key('sprite-matting-apply')));
    await tester.pumpAndSettle();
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
}
