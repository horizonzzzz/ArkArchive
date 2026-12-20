import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:arknights_story_player/story_editor/platform/editor_export_name.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import '../helpers/editor_storage_fake.dart';
import '../helpers/story_editor_fixtures.dart';

void main() {
  group('台本 TXT / CSV / SRT 导出', () {
    test('台本 TXT / CSV / SRT 导出内容准确', () {
      final project = phase2SampleProject();
      final txt = exportScriptTxt(project);
      final csv = exportScriptCsv(project);
      final srt = exportScriptSrt(project);

      expect(txt, contains('第二期测试作品'));
      expect(txt, contains('阿米娅：博士，天快亮了。'));
      expect(txt, contains('可露希尔：我来接管雷达！'));

      expect(csv.startsWith('\uFEFF'), isTrue);
      expect(csv, contains('幕,分镜,序号,类型,说话人,台词'));
      expect(csv, contains('阿米娅'));

      expect(srt, contains('1\n00:00:00,000 --> '));
      expect(srt, contains('阿米娅：博士，天快亮了。'));
      expect(srt, contains('博士：终于到了。'));
    });

    test('SRT 边界：空文本不生成条目，非空条目时长恒为正且不重叠', () {
      final project = EditorProject(
        id: '4444444444444444444444444444444',
        title: 'SRT 边界作品',
        updatedAt: DateTime.utc(2026, 11, 26, 12, 0),
        scenes: [
          EditorScene('第一幕', [
            StoryBeat('分镜一', [
              // 空对白与纯空白字幕：不应生成条目，但按估算推进 cursor。
              EditCommand('dialogue', {'name': '阿米娅', 'text': ''}),
              EditCommand('subtitle', {'text': '   '}),
              EditCommand('dialogue', {'name': '陈', 'text': '嗯'}),
              // 估时为 0 的指令：不生成条目，也不应造成后续条目零时长或重叠。
              EditCommand('blocker', {
                'a': '0.5',
                'r': '0',
                'g': '0',
                'b': '0',
                'fadetime': '0',
              }),
              EditCommand('subtitle', {'text': '好'}),
              // 超长字幕：取 6 秒估算上限。
              EditCommand('subtitle', {'text': '长' * 100}),
            ]),
          ]),
        ],
      );

      final srt = exportScriptSrt(project);
      final blocks = srt.trim().split('\n\n');
      expect(blocks, hasLength(3));
      // 空文本对白/纯空白字幕未生成任何条目。
      expect(srt, isNot(contains('阿米娅')));

      final pattern = RegExp(
        r'(\d{2}):(\d{2}):(\d{2}),(\d{3}) --> (\d{2}):(\d{2}):(\d{2}),(\d{3})',
      );
      int msAt(int h, int m, int s, int ms) =>
          ((h * 60 + m) * 60 + s) * 1000 + ms;
      final entries = <(int, int)>[];
      for (final block in blocks) {
        final lines = block.split('\n');
        expect(lines[0], matches(RegExp(r'^\d+$')));
        final m = pattern.firstMatch(lines[1]);
        expect(m, isNotNull, reason: lines[1]);
        entries.add((
          msAt(
            int.parse(m!.group(1)!),
            int.parse(m.group(2)!),
            int.parse(m.group(3)!),
            int.parse(m.group(4)!),
          ),
          msAt(
            int.parse(m.group(5)!),
            int.parse(m.group(6)!),
            int.parse(m.group(7)!),
            int.parse(m.group(8)!),
          ),
        ));
      }

      // 非空对白/字幕估算均有正数下限，不存在零时长条目。
      for (final (start, end) in entries) {
        expect(end - start, greaterThan(1500));
      }
      // 相邻条目时间轴不重叠（穿插零估时指令也不受影响）。
      for (var i = 1; i < entries.length; i++) {
        expect(entries[i].$1, greaterThanOrEqualTo(entries[i - 1].$2));
      }
      // 单字对白/字幕取下限、超长字幕取 6 秒上限。
      expect(entries[0].$2 - entries[0].$1, 1680);
      expect(entries[1].$2 - entries[1].$1, 1580);
      expect(entries[2].$2 - entries[2].$1, 6000);
    });
  });

  test('导出文件名追加本地时间戳，避免同名覆盖', () {
    final name = editorExportFileName(
      '第二期/测试作品',
      'json',
      DateTime(2026, 12, 19, 21, 5),
    );
    expect(name, '第二期_测试作品_20261219-2105.json');
  });

  testWidgets('导出菜单按发布分享与数据格式分组（P2 S-08）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = EditorStorageFake();
    final project = EditorProject.create('导出菜单作品');
    storage.projects[project.id] = project;
    final store = AssetStore();
    addTearDown(store.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(storage: storage, store: store),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出菜单作品'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('作品操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出…'));
    await tester.pumpAndSettle();

    expect(find.text('发布与分享'), findsOneWidget);
    expect(find.text('导出阅读台本（.txt）'), findsOneWidget);
    expect(find.text('纯对白文稿，适合阅读与校对'), findsOneWidget);
    expect(find.text('数据与高级格式'), findsOneWidget);
    expect(find.text('导出指令源码（.txt）'), findsOneWidget);
    expect(find.text('原版引擎指令格式，用于重新导入编辑器'), findsOneWidget);
    expect(find.text('导出台本 TXT'), findsNothing);
    expect(find.text('导出纯脚本'), findsNothing);
  });
}
