import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

const _evalFontFamily = 'EvalNotoSans';
Future<void>? _evalFontLoadFuture;

/// 加载随包打包的中文字体，避免 `flutter test` 默认 Ahem 字体把漫画标注渲染成方块。
Future<void> _ensureEvalFontLoaded() {
  return _evalFontLoadFuture ??= () async {
    try {
      final loader = FontLoader(_evalFontFamily)
        ..addFont(rootBundle.load('assets/fonts/NotoSansHans-Medium.ttf'));
      await loader.load();
    } catch (_) {
      // 字体不可用时回退系统默认字体，不阻断测试夹具生成。
    }
  }();
}

/// 一份结构清晰、约 480 字的中文明日方舟风格故事大纲，用于检验文本原创改编忠实度。
Uint8List buildTextStorySeedBytes() {
  const storySeed = '''
【故事素材：雨夜旧站台】
地点：雷姆必拓边缘的废弃矿道中继站，深夜暴雨，信号灯间歇性闪烁。
人物：
1. 阿米娅（罗德岛领袖，冷静克制，负责核对失踪工程小队的最后信号）
2. 凯尔希（罗德岛医疗部门负责人，警觉理性，怀疑中继站下的源石脉络被人动过手脚）

剧情纲要：
1. 开场：雨幕压低了荒原的能见度，中继站走廊里只有潮湿的回声和终端急促的蜂鸣。阿米娅从损坏的黑匣子里还原出半段求救频率，确认工程小队并未撤离，而是被困在地下三层的旧通风井附近。
2. 冲突：凯尔希检查墙面新留下的切割痕迹，指出这不是矿难，而是一次蓄意破坏——有人提前切断了备用照明与通讯，试图让外界以为整个中继站早已废弃。两人围绕“立刻下去营救”还是“先发出警示、等外勤小队汇合再行动”产生短暂分歧。
3. 转折：话音未落，通风井深处传来一阵低沉的金属共振，控制台的蓝光骤然转为刺眼警示红。屏幕最后闪过一行未被擦除的手写代号，证明工程小队里还有人醒着，并且正在用手动敲击摩斯电码回应他们。
4. 尾声：阿米娅按住控制台，决定亲自守住入口通道，同时让凯尔希记录下异常频率并保持撤离绳索随时待命。雨声未歇，但两人都明白，这一夜才刚刚开始。
''';
  return Uint8List.fromList(utf8.encode(storySeed.trim()));
}

/// 用 `dart:ui` 绘制 960×540 的 2×2 四格漫画分镜 PNG，供视觉模型直接理解并转写成剧情。
///
/// 四格内容：
/// - 格 1：雨夜城市天台与蓝色信号塔
/// - 格 2：两道对峙剪影与红色警报光柱
/// - 格 3：特写发光核心晶体
/// - 格 4：黎明破晓天际线
Future<Uint8List> buildComicStoryboardPng({
  int width = 960,
  int height = 540,
}) async {
  await _ensureEvalFontLoaded();
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );

  // 整体暗底与分隔留白
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF0E131A),
  );

  const outerPad = 14.0;
  const gap = 12.0;
  final cellW = (width - outerPad * 2 - gap) / 2;
  final cellH = (height - outerPad * 2 - gap) / 2;

  final p1 = ui.Rect.fromLTWH(outerPad, outerPad, cellW, cellH);
  final p2 = ui.Rect.fromLTWH(outerPad + cellW + gap, outerPad, cellW, cellH);
  final p3 = ui.Rect.fromLTWH(outerPad, outerPad + cellH + gap, cellW, cellH);
  final p4 = ui.Rect.fromLTWH(
    outerPad + cellW + gap,
    outerPad + cellH + gap,
    cellW,
    cellH,
  );

  _drawPanel1RainRooftop(canvas, p1);
  _drawPanel2RedAlarmStandoff(canvas, p2);
  _drawPanel3GlowingCore(canvas, p3);
  _drawPanel4DawnSkyline(canvas, p4);

  final borderPaint = ui.Paint()
    ..color = const ui.Color(0xFFCFD8E3)
    ..style = ui.PaintingStyle.stroke
    ..strokeWidth = 2.5;
  for (final rect in [p1, p2, p3, p4]) {
    canvas.drawRect(rect, borderPaint);
  }

  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  if (byteData == null) {
    throw StateError('无法编码四格漫画分镜 PNG');
  }
  return byteData.buffer.asUint8List();
}

void _drawPanel1RainRooftop(ui.Canvas canvas, ui.Rect rect) {
  canvas.save();
  canvas.clipRect(rect);
  canvas.drawRect(
    rect,
    ui.Paint()
      ..shader = ui.Gradient.linear(
        rect.topCenter,
        rect.bottomCenter,
        const [ui.Color(0xFF0F2036), ui.Color(0xFF1F3D5E)],
      ),
  );
  // 远景建筑轮廓
  final cityPaint = ui.Paint()..color = const ui.Color(0xFF0A1421);
  final heights = [0.42, 0.56, 0.35, 0.62, 0.48, 0.38, 0.52];
  final bw = rect.width / heights.length;
  for (var i = 0; i < heights.length; i++) {
    final bh = rect.height * heights[i];
    canvas.drawRect(
      ui.Rect.fromLTWH(rect.left + i * bw, rect.bottom - bh, bw - 4, bh),
      cityPaint,
    );
  }
  // 天台地面
  canvas.drawRect(
    ui.Rect.fromLTWH(rect.left, rect.bottom - 42, rect.width, 42),
    ui.Paint()..color = const ui.Color(0xFF16202C),
  );
  // 蓝色信号塔
  final towerX = rect.left + rect.width * 0.68;
  final towerPaint = ui.Paint()
    ..color = const ui.Color(0xFF60A5FA)
    ..strokeWidth = 3
    ..style = ui.PaintingStyle.stroke;
  final towerPath = ui.Path()
    ..moveTo(towerX - 24, rect.bottom - 42)
    ..lineTo(towerX, rect.top + 38)
    ..lineTo(towerX + 24, rect.bottom - 42);
  canvas.drawPath(towerPath, towerPaint);
  canvas.drawCircle(
    ui.Offset(towerX, rect.top + 38),
    26,
    ui.Paint()..color = const ui.Color(0x553B82F6),
  );
  canvas.drawCircle(
    ui.Offset(towerX, rect.top + 38),
    8,
    ui.Paint()..color = const ui.Color(0xFFE0F2FE),
  );
  // 斜向雨线
  final rainPaint = ui.Paint()
    ..color = const ui.Color(0x66BFDBFE)
    ..strokeWidth = 1.5;
  for (var i = 0; i < 28; i++) {
    final rx = rect.left + (i * 29) % rect.width;
    final ry = rect.top + (i * 47) % rect.height;
    canvas.drawLine(ui.Offset(rx, ry), ui.Offset(rx - 10, ry + 26), rainPaint);
  }
  _drawPanelLabel(canvas, rect, '1  雨夜天台 · 蓝色信号塔');
  canvas.restore();
}

void _drawPanel2RedAlarmStandoff(ui.Canvas canvas, ui.Rect rect) {
  canvas.save();
  canvas.clipRect(rect);
  canvas.drawRect(
    rect,
    ui.Paint()
      ..shader = ui.Gradient.linear(
        rect.topCenter,
        rect.bottomCenter,
        const [ui.Color(0xFF2B0E14), ui.Color(0xFF14090D)],
      ),
  );
  // 中央红色警报光柱
  final cx = rect.center.dx;
  canvas.drawRect(
    ui.Rect.fromLTWH(cx - 46, rect.top, 92, rect.height),
    ui.Paint()..color = const ui.Color(0x66EF4444),
  );
  canvas.drawRect(
    ui.Rect.fromLTWH(cx - 14, rect.top, 28, rect.height),
    ui.Paint()..color = const ui.Color(0xAAFCA5A5),
  );
  // 地面反射
  canvas.drawRect(
    ui.Rect.fromLTWH(rect.left, rect.bottom - 38, rect.width, 38),
    ui.Paint()..color = const ui.Color(0xFF1E0D12),
  );
  // 两道对峙剪影
  final silPaint = ui.Paint()..color = const ui.Color(0xFF070709);
  for (final dx in [-110.0, 110.0]) {
    final sx = cx + dx;
    final sy = rect.bottom - 38;
    canvas.drawCircle(ui.Offset(sx, sy - 116), 20, silPaint);
    final torso = ui.Path()
      ..moveTo(sx - 28, sy)
      ..lineTo(sx - 22, sy - 92)
      ..lineTo(sx + 22, sy - 92)
      ..lineTo(sx + 30, sy)
      ..close();
    canvas.drawPath(torso, silPaint);
  }
  _drawPanelLabel(canvas, rect, '2  双影对峙 · 红色警报光柱');
  canvas.restore();
}

void _drawPanel3GlowingCore(ui.Canvas canvas, ui.Rect rect) {
  canvas.save();
  canvas.clipRect(rect);
  canvas.drawRect(
    rect,
    ui.Paint()
      ..shader = ui.Gradient.radial(
        rect.center,
        rect.width * 0.55,
        const [
          ui.Color(0xFF1A4B63),
          ui.Color(0xFF0B1F2E),
          ui.Color(0xFF050A10),
        ],
        const [0.0, 0.55, 1.0],
      ),
  );
  final c = rect.center;
  // 能量同心环
  for (final radius in [96.0, 72.0, 50.0]) {
    canvas.drawCircle(
      c,
      radius,
      ui.Paint()
        ..color = const ui.Color(0x5538BDF8)
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }
  // 发光晶体菱形
  final crystal = ui.Path()
    ..moveTo(c.dx, c.dy - 68)
    ..lineTo(c.dx + 46, c.dy)
    ..lineTo(c.dx, c.dy + 68)
    ..lineTo(c.dx - 46, c.dy)
    ..close();
  canvas.drawPath(crystal, ui.Paint()..color = const ui.Color(0xFF38BDF8));
  final innerCrystal = ui.Path()
    ..moveTo(c.dx, c.dy - 40)
    ..lineTo(c.dx + 24, c.dy)
    ..lineTo(c.dx, c.dy + 40)
    ..lineTo(c.dx - 24, c.dy)
    ..close();
  canvas.drawPath(innerCrystal, ui.Paint()..color = const ui.Color(0xFFE0F7FF));
  _drawPanelLabel(canvas, rect, '3  特写 · 发光核心晶体');
  canvas.restore();
}

void _drawPanel4DawnSkyline(ui.Canvas canvas, ui.Rect rect) {
  canvas.save();
  canvas.clipRect(rect);
  canvas.drawRect(
    rect,
    ui.Paint()
      ..shader = ui.Gradient.linear(
        rect.topCenter,
        rect.bottomCenter,
        const [
          ui.Color(0xFF1F3B66),
          ui.Color(0xFFCE7D4C),
          ui.Color(0xFFFDE68A),
        ],
        const [0.0, 0.58, 1.0],
      ),
  );
  // 破晓太阳
  final sunCenter = ui.Offset(rect.center.dx, rect.bottom - 52);
  canvas.drawCircle(
    sunCenter,
    58,
    ui.Paint()..color = const ui.Color(0x66FEF3C7),
  );
  canvas.drawCircle(
    sunCenter,
    30,
    ui.Paint()..color = const ui.Color(0xFFFFFBEB),
  );
  // 天际线剪影
  final skyPaint = ui.Paint()..color = const ui.Color(0xFF111827);
  final skyline = [0.22, 0.34, 0.25, 0.42, 0.30, 0.18, 0.36, 0.26, 0.20];
  final bw = rect.width / skyline.length;
  for (var i = 0; i < skyline.length; i++) {
    final bh = rect.height * skyline[i];
    canvas.drawRect(
      ui.Rect.fromLTWH(rect.left + i * bw, rect.bottom - bh, bw + 1, bh),
      skyPaint,
    );
  }
  _drawPanelLabel(canvas, rect, '4  黎明破晓 · 城市天际线');
  canvas.restore();
}

void _drawPanelLabel(ui.Canvas canvas, ui.Rect rect, String text) {
  final bgRect = ui.Rect.fromLTWH(rect.left + 8, rect.top + 8, 250, 28);
  canvas.drawRect(bgRect, ui.Paint()..color = const ui.Color(0xC00B1117));
  final builder = ui.ParagraphBuilder(
    ui.ParagraphStyle(
      fontFamily: _evalFontFamily,
      fontSize: 14,
      maxLines: 1,
    ),
  )
    ..pushStyle(
      ui.TextStyle(
        fontFamily: _evalFontFamily,
        color: const ui.Color(0xFFF3F4F6),
        fontSize: 14,
        fontWeight: ui.FontWeight.w600,
      ),
    )
    ..addText(text);
  final paragraph = builder.build()
    ..layout(const ui.ParagraphConstraints(width: 238));
  canvas.drawParagraph(paragraph, ui.Offset(bgRect.left + 8, bgRect.top + 5));
}

/// 生成一张 640×360 的自定义插画 PNG，用于“附件用途升级确认”场景。
Future<Uint8List> buildAttachmentUpgradePng({
  int width = 640,
  int height = 360,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  final rect = ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
  canvas.drawRect(
    rect,
    ui.Paint()
      ..shader = ui.Gradient.linear(
        rect.topLeft,
        rect.bottomRight,
        const [
          ui.Color(0xFF0E1D2F),
          ui.Color(0xFF1D4E68),
          ui.Color(0xFF0B1420),
        ],
        const [0.0, 0.5, 1.0],
      ),
  );
  // 几何科技框架
  canvas.drawRect(
    rect.deflate(18),
    ui.Paint()
      ..color = const ui.Color(0xFF38BDF8)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 3,
  );
  canvas.drawCircle(
    rect.center,
    78,
    ui.Paint()..color = const ui.Color(0x55F59E0B),
  );
  canvas.drawCircle(
    rect.center,
    40,
    ui.Paint()..color = const ui.Color(0xFFE0F2FE),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  if (byteData == null) {
    throw StateError('无法编码附件升级测试 PNG');
  }
  return byteData.buffer.asUint8List();
}

/// 构造一个结构完整、可正常编译的已有剧情工程（2 幕 4 镜），用于改编场景测试。
///
/// 使用 `assets/editor/material_index.json` 中已存在的官方背景、立绘与音频键。
EditorProject buildExistingStoryProject() => EditorProject(
  id: 'e7a10000000000000000000000000001',
  title: '旧站台夜巡',
  scenes: [
    EditorScene('第一幕·异常信号', [
      StoryBeat('走廊巡检', [
        const EditCommand('background', {
          'image': 'bg_corridor',
          'screenadapt': 'coverall',
        }),
        const EditCommand('playmusic', {
          'intro': r'$calm_loop',
          'key': r'$calm_loop',
          'volume': '0.4',
        }),
        const EditCommand('charslot', {
          'slot': 'm',
          'name': 'char_002_amiya_1',
          'focus': 'm',
        }),
        const EditCommand('dialogue', {
          'name': '阿米娅',
          'text': '博士，中继站的夜间自检已经完成了，但三号频道的读数不太对劲。',
        }),
      ]),
      StoryBeat('临时研判', [
        const EditCommand('dialogue', {
          'name': '博士',
          'text': '把波形放大，先确认是不是老旧线路造成的干扰。',
        }),
        const EditCommand('delay', {'time': '0.8'}),
        const EditCommand('dialogue', {
          'name': '阿米娅',
          'text': '不是杂波……这段信号每四秒重复一次，像是有人在手动敲击终端。',
        }),
      ]),
    ]),
    EditorScene('第二幕·确认回信', [
      StoryBeat('终端复核', [
        const EditCommand('background', {
          'image': 'bg_bridge',
          'screenadapt': 'coverall',
          'fadetime': '0.6',
        }),
        const EditCommand('charslot', {
          'slot': 'l',
          'name': 'char_002_amiya_1',
          'focus': 'r',
        }),
        const EditCommand('charslot', {
          'slot': 'r',
          'name': 'char_003_kalts_1',
          'focus': 'r',
        }),
        const EditCommand('dialogue', {
          'name': '凯尔希',
          'text': '别急着回复。先锁死外层闸门，确认信号来源没有被伪造。',
        }),
      ]),
      StoryBeat('夜幕收束', [
        const EditCommand('stopmusic', {'fadetime': '1.0'}),
        const EditCommand('dialogue', {
          'name': '阿米娅',
          'text': '明白，我会保持频道监听，等外勤小队到位后再行动。',
        }),
        const EditCommand('delay', {'time': '1.0'}),
      ]),
    ]),
  ],
);

/// 构造一个用于原创/生图/附件升级场景的空白初始工程。
EditorProject buildEmptyStoryProject({
  required String id,
  required String title,
}) => EditorProject(
  id: id,
  title: title,
  scenes: [
    EditorScene('第一幕', [
      const StoryBeat('开场', []),
    ]),
  ],
);
