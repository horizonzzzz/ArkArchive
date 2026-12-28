import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import '../../tool/editor_materials/tagger.dart';

void main() {
  group('extractJsonPayload 容错解析', () {
    test('支持纯 JSON、Markdown 代码块与前后夹杂说明文本', () {
      expect(
        extractJsonPayload('{"items": [{"key": "bg_a"}]}'),
        {'items': [{'key': 'bg_a'}]},
      );
      expect(
        extractJsonPayload('说明如下：\n```json\n{"items": [{"index": 1, "label": "微笑"}]}\n```\n结束'),
        {'items': [{'index': 1, 'label': '微笑'}]},
      );
      expect(
        extractJsonPayload('前缀 [{"key": "cg_1"}] 后缀'),
        [{'key': 'cg_1'}],
      );
    });
  });

  group('normalizeTaggedScene 与 parseSceneBatchResponse', () {
    const curatedTask = SceneTask(
      key: 'bg_corridor',
      kind: 'background',
      scriptCount: 146,
      stories: ['序章'],
      existingLabel: '罗德岛走廊',
      existingCategory: '室内·建筑',
      existingAliases: ['通道'],
      existingSummary: '',
      existingTags: [],
    );

    const newCgTask = SceneTask(
      key: '39_i14',
      kind: 'cg',
      scriptCount: 6,
      stories: ['崔林特尔梅之金'],
      existingLabel: '',
      existingCategory: '',
      existingAliases: [],
      existingSummary: '',
      existingTags: [],
    );

    test('默认保留已有手工 label 与非其他分类，同时合并 summary/tags/aliases', () {
      final parsed = parseSceneBatchResponse(
        rawContent: '''```json
{
  "items": [
    {
      "key": "bg_corridor",
      "label": "会被忽略的新名称",
      "category": "废墟·战场",
      "summary": "科幻舰内金属走廊，冷光照明，氛围肃穆。",
      "tags": ["室内", "走廊", "冷色调", "走廊"],
      "aliases": ["罗德岛走廊", "通道", "舰内走廊"]
    },
    {
      "key": "39_i14",
      "label": "红光机械大厅",
      "category": "不存在的非法分类",
      "summary": "昏暗工业大厅，警报红光映照金属阶梯。",
      "tags": ["室内", "警报红光", "压抑"],
      "aliases": ["工业大厅", "红光阶梯"]
    }
  ]
}
```''',
        batch: const [curatedTask, newCgTask],
        overwriteCurated: false,
      );

      final bg = parsed['bg_corridor']!;
      expect(bg.label, '罗德岛走廊');
      expect(bg.category, '室内·建筑');
      expect(bg.summary, '科幻舰内金属走廊，冷光照明，氛围肃穆。');
      expect(bg.tags, ['室内', '走廊', '冷色调']);
      // 与 label 重复项应被去重过滤，既有别名保留在前。
      expect(bg.aliases, ['通道', '舰内走廊']);

      final cg = parsed['39_i14']!;
      expect(cg.label, '红光机械大厅');
      // 非法分类回退为「其他」。
      expect(cg.category, '其他');
      expect(cg.tags, ['室内', '警报红光', '压抑']);
    });
  });

  group('parseExpressionGridResponse 与网格生成', () {
    test('兼容数组和对象两种返回格式并清理编号与多余标点', () {
      final fromList = parseExpressionGridResponse(
        rawContent:
            '{"items": [{"index": 1, "label": "1. 平静。"}, {"index": 2, "label": "[2] 闭眼微笑"}]}',
        cellCount: 2,
      );
      expect(fromList, {1: '平静', 2: '闭眼微笑'});

      final fromMap = parseExpressionGridResponse(
        rawContent: '{"#1": "皱眉严肃", "2": "含泪哭泣", "99": "越界忽略"}',
        cellCount: 2,
      );
      expect(fromMap, {1: '皱眉严肃', 2: '含泪哭泣'});
    });

    test('紧裁面部特写与 3x3 接触表拼图生成合法 JPEG', () {
      final body = img.Image(width: 600, height: 600);
      img.fill(body, color: img.ColorRgba8(100, 120, 140, 255));
      final face = img.Image(width: 100, height: 120);
      img.fill(face, color: img.ColorRgba8(240, 210, 190, 255));

      final cell = cropExpressionPortrait(
        body: body,
        face: face,
        faceRect: (x: 250, y: 100, w: 100, h: 120),
        cellSize: 128,
      );
      expect(cell.width, 128);
      expect(cell.height, 128);

      final jpeg = buildExpressionContactSheet(
        List.filled(5, cell),
        cellSize: 128,
      );
      // 校验 JPEG 魔数 FF D8 与解码尺寸。
      expect(jpeg[0], 0xFF);
      expect(jpeg[1], 0xD8);
      final decoded = img.decodeJpg(jpeg)!;
      // 5 张 -> 3 列 2 行：3*128 + 4*6 = 408，2*128 + 3*6 = 274。
      expect(decoded.width, 408);
      expect(decoded.height, 274);
    });
  });
}
