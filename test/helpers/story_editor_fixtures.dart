import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import 'editor_storage_fake.dart';

EditorProject phase2SampleProject() => EditorProject(
  id: '22222222222222222222222222222222',
  title: '第二期测试作品',
  updatedAt: DateTime.utc(2026, 11, 26, 10, 0),
  scenes: [
    EditorScene('第一幕：出发', [
      StoryBeat('分镜一：夜色甲板', [
        EditCommand('subtitle', {
          'text': '序幕文字',
          'x': '320',
          'y': '360',
          'width': '640',
          'size': '28',
          'alignment': 'center',
        }),
        EditCommand('dialogue', {'name': '阿米娅', 'text': '博士，天快亮了。'}),
        EditCommand('dialogue', {'name': '凯尔希', 'text': '保持冷静，注意航线。'}),
        EditCommand('playmusic', {
          'key': 'local_bgm',
          'volume': '0.8',
          'fadetime': '1.5',
        }),
        EditCommand('blocker', {
          'a': '0.6',
          'r': '0',
          'g': '0',
          'b': '0',
          'fadetime': '0.5',
        }),
      ], const EditorMarker(color: 'amber', note: '待润色台词')),
      StoryBeat('分镜二：舰桥继承', [
        EditCommand('dialogue', {'name': '阿米娅', 'text': '前方发现不明信号。'}),
        EditCommand('dialogue', {'name': '可露希尔', 'text': '我来接管雷达！'}),
      ]),
    ], const EditorMarker(color: 'cyan', note: '主线开场')),
    EditorScene('第二幕：抵达', [
      StoryBeat('分镜三：黎明港口', [
        EditCommand('dialogue', {'name': '博士', 'text': '终于到了。'}),
      ]),
    ]),
  ],
);

Future<EditorStorageFake> pumpStoryEditor(
  WidgetTester tester,
  EditorProject project, {
  Size size = const Size(1440, 900),
  AssetStore? store,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final storage = EditorStorageFake()..projects[project.id] = project;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: StoryEditorPage(
          storage: storage,
          store: store ?? AssetStore(),
          incoming: project,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return storage;
}
