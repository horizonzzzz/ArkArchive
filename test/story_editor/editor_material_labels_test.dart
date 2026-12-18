import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_inspector.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline_materials.dart';

import '../helpers/editor_storage_fake.dart';

class _FakeMaterialDetails implements EditorMaterialDetails {
  _FakeMaterialDetails({
    required this.label,
    required this.subtitle,
    required this.rawKey,
  });

  @override
  final String label;

  @override
  final String subtitle;

  @override
  final String rawKey;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMaterialIndex implements EditorMaterialIndex {
  @override
  EditorMaterialDetails describe({
    required FieldType type,
    required String key,
    EditorAsset? localAsset,
  }) {
    if (localAsset != null) {
      return _FakeMaterialDetails(
        label: localAsset.name,
        subtitle: '本地上传',
        rawKey: key,
      );
    }
    return switch ((type, key)) {
      (FieldType.character, 'avg_003_kalts_1#2') => _FakeMaterialDetails(
        label: '凯尔希 · 表情 2',
        subtitle: '出自：第十四章 等 3 篇',
        rawKey: key,
      ),
      (FieldType.background, 'bg_corridor') => _FakeMaterialDetails(
        label: '罗德岛走廊',
        subtitle: '出自：序章 等 3 篇',
        rawKey: key,
      ),
      _ => _FakeMaterialDetails(label: key, subtitle: '', rawKey: key),
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePreviewResources implements EditorPreviewResources {
  _FakePreviewResources(this._materialIndex);

  final Future<EditorMaterialIndex> _materialIndex;

  @override
  Future<EditorMaterialIndex> get materialIndex => _materialIndex;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrapApp(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? copiedText;

  setUp(() {
    copiedText = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('检查器媒体字段显示语义名、原键提示并复制原始规范键', (tester) async {
    final indexFuture = Future<EditorMaterialIndex>.value(_FakeMaterialIndex());
    final project = EditorProject.create('检查器语义测试').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('分镜一', [
            EditCommand('charslot', {'slot': 'm', 'name': 'avg_003_kalts_1#2'}),
          ]),
        ]),
      ],
    );

    await tester.pumpWidget(
      _wrapApp(
        SingleChildScrollView(
          child: EditorInspector(
            materialIndex: indexFuture,
            project: project,
            commands: project.scenes.first.beats.first.commands,
            selectedIndices: const {0},
            activeIndex: 0,
            formVersion: 0,
            onUpdateCommand: (_, {typing}) {},
            onUpdateMany: (_, _) {},
            onReplaceSource: (_) {},
            onPickMedia: (_) async {},
            onResetCommand: () {},
            onFocusTypingEnd: (_) {},
            onContinueDialogue: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('凯尔希 · 表情 2'), findsOneWidget);
    expect(find.textContaining('avg_003_kalts_1#2'), findsWidgets);

    final tooltip = tester.widget<Tooltip>(
      find.ancestor(
        of: find.text('凯尔希 · 表情 2'),
        matching: find.byType(Tooltip),
      ),
    );
    expect(tooltip.message, contains('avg_003_kalts_1#2'));

    await tester.tap(find.byTooltip('复制原始键'));
    await tester.pump();
    expect(copiedText, 'avg_003_kalts_1#2');
  });

  testWidgets('时间轴素材箱显示语义短名，悬浮提示与右键菜单含原键，复制仍为原始规范键', (tester) async {
    final indexFuture = Future<EditorMaterialIndex>.value(_FakeMaterialIndex());
    final resources = _FakePreviewResources(indexFuture);
    final storage = EditorStorageFake();
    final project = EditorProject.create('素材箱语义测试').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('分镜一', [
            EditCommand('background', {'image': 'bg_corridor'}),
            EditCommand('charslot', {'slot': 'm', 'name': 'avg_003_kalts_1#2'}),
          ]),
        ]),
      ],
    );

    await tester.pumpWidget(
      _wrapApp(
        SizedBox(
          width: 720,
          child: TimelineMaterialBox(
            project: project,
            resources: resources,
            storage: storage,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('罗德岛走廊'), findsOneWidget);
    final bgChip = tester.widget<AkChip>(
      find.ancestor(of: find.text('罗德岛走廊'), matching: find.byType(AkChip)),
    );
    expect(bgChip.tooltip, contains('bg_corridor'));

    final bgTray = find.byKey(
      const ValueKey((
        'timeline-material',
        FieldType.background,
        'bg_corridor',
      )),
    );
    await tester.tapAt(
      tester.getCenter(bgTray),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.text('罗德岛走廊 (bg_corridor)'), findsOneWidget);
    await tester.tap(find.text('复制素材键名'));
    await tester.pumpAndSettle();
    expect(copiedText, 'bg_corridor');

    // 切换至立绘分类并验证表情序号回显与原键复制。
    await tester.tap(find.text('背景'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('立绘'));
    await tester.pumpAndSettle();

    expect(find.text('凯尔希 · 表情 2'), findsOneWidget);
    final charChip = tester.widget<AkChip>(
      find.ancestor(of: find.text('凯尔希 · 表情 2'), matching: find.byType(AkChip)),
    );
    expect(charChip.tooltip, contains('avg_003_kalts_1#2'));

    final charTray = find.byKey(
      const ValueKey((
        'timeline-material',
        FieldType.character,
        'avg_003_kalts_1#2',
      )),
    );
    await tester.tapAt(
      tester.getCenter(charTray),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.text('凯尔希 · 表情 2 (avg_003_kalts_1#2)'), findsOneWidget);
    await tester.tap(find.text('复制素材键名'));
    await tester.pumpAndSettle();
    expect(copiedText, 'avg_003_kalts_1#2');
  });
}
