import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'test_helpers.dart';

Uint8List _realPngBytes({int width = 32, int height = 18, int r = 64}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(r, 128, 192));
  return Uint8List.fromList(img.encodePng(image));
}

class _FakeLoreProvider implements EditorLoreProvider {
  _FakeLoreProvider({this.onSearch, this.onReadStory});

  int searchCalls = 0;
  int storyCalls = 0;
  int characterCalls = 0;
  Future<LoreSearchResult> Function(
    LoreSearchRequest request,
    LoreCancelToken? cancelToken,
  )?
  onSearch;
  Future<LoreStoryReadResult> Function(
    LoreStoryReadRequest request,
    LoreCancelToken? cancelToken,
  )?
  onReadStory;

  @override
  Future<LoreSearchResult> search(
    LoreSearchRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    searchCalls++;
    final handler = onSearch;
    if (handler != null) return handler(request, cancelToken);
    return LoreSearchResult(
      scope: request.scope,
      snapshot: const LoreSnapshotMeta(storyCount: 1, characterCount: 1),
      stories: const [
        LoreStoryHit(
          storyPath: 'obt/main/level_main_01',
          chapter: '第一章',
          code: '1-1',
          name: '测试关卡',
          tag: '行动前',
          groupType: 'MAIN_STORY',
          lineCount: 10,
        ),
      ],
    );
  }

  @override
  Future<LoreStoryReadResult> readStory(
    LoreStoryReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    storyCalls++;
    final handler = onReadStory;
    if (handler != null) return handler(request, cancelToken);
    return LoreStoryReadResult(
      storyPath: request.storyPath,
      chapter: '第一章',
      title: '测试关卡',
      view: request.view,
      totalLines: 1,
      startIndex: request.startIndex,
      lines: const [
        LoreStoryTextLine(
          lineIndex: 0,
          commandIndex: 0,
          line: 1,
          type: 'dialogue',
          speaker: '阿米娅',
          text: '博士。',
        ),
      ],
    );
  }

  @override
  Future<LoreCharacterReadResult> readCharacter(
    LoreCharacterReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    characterCalls++;
    return LoreCharacterReadResult(
      personId: request.personId,
      name: '阿米娅',
      kind: 'operator',
      appellation: 'Amiya',
      aliases: const [],
      faction: '罗德岛',
      profession: 'CASTER',
      rarity: 5,
      forms: const [],
      storyCount: 1,
      lineCount: 1,
    );
  }

  @override
  Future<LoreRoguelikeReadResult> readRoguelike(
    LoreRoguelikeReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    return LoreRoguelikeReadResult(section: request.section);
  }

  @override
  Future<LoreMusicReadResult> readMusic(
    LoreMusicReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    return const LoreMusicReadResult();
  }

  @override
  Future<LoreComicReadResult> readComic(
    LoreComicReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    return const LoreComicReadResult();
  }
}

EditorProject _branchProject() => EditorProject(
  id: 'b' * 32,
  title: '分支测试',
  scenes: [
    EditorScene('第一幕', [
      StoryBeat('选择', [
        const EditCommand('dialogue', {'name': '阿米娅', 'text': '怎么走？'}),
        const EditCommand('decision', {'options': '左边;右边', 'values': '1;2'}),
        const EditCommand('predicate', {'references': '1'}),
        const EditCommand('dialogue', {'name': '阿米娅', 'text': '走左边。'}),
        const EditCommand('predicate', {'references': '2'}),
        const EditCommand('dialogue', {'name': '阿米娅', 'text': '走右边。'}),
        const EditCommand('predicate', {}),
      ]),
    ]),
  ],
);

void main() {
  group('StoryEditorToolRegistry 与共享提示词', () {
    test('按读写权限、lore、sourceRead 与导入模式构造共享工具清单且排除内置专属工具', () {
      final readOnly = StoryEditorToolRegistry.buildSharedToolSpecs(
        canWrite: false,
        hasLore: false,
      );
      expect(readOnly.map((spec) => spec.name), [
        'source_read',
        'story_read',
        'command_catalog',
        'asset_search',
        'asset_preview',
        'story_validate',
        'story_preview',
        'evidence_read',
      ]);

      final mcpWrite = StoryEditorToolRegistry.buildSharedToolSpecs(
        canWrite: true,
        hasLore: true,
        includeSourceRead: false,
        assetImportMode: StoryAssetImportMode.filePath,
        includeEvidenceImage: true,
      );
      final names = mcpWrite.map((spec) => spec.name).toList();
      expect(names, isNot(contains('source_read')));
      expect(names, isNot(contains('attachment_usage_propose')));
      expect(names, isNot(contains('image_propose')));
      expect(names, containsAll(['lore_search', 'lore_read', 'asset_import', 'story_patch']));

      final importSpec = mcpWrite.firstWhere((spec) => spec.name == 'asset_import');
      expect(importSpec.inputSchema['required'], ['filePath']);
      expect(importSpec.description, contains('授权'));

      final evidenceSpec = mcpWrite.firstWhere((spec) => spec.name == 'evidence_read');
      expect(
        (evidenceSpec.inputSchema['properties'] as Map).containsKey('includeImage'),
        isTrue,
      );

      final patchSpec = mcpWrite.firstWhere((spec) => spec.name == 'story_patch');
      expect(patchSpec.inputSchema['required'], ['operations', 'baseRevision']);
      final opSchema =
          ((patchSpec.inputSchema['properties'] as Map)['operations'] as Map)['items']
              as Map;
      expect(opSchema['allOf'], isNotEmpty);
      expect(StoryEditorToolRegistry.patchExample('insert_commands'), isNotNull);
      expect(StoryEditorToolRegistry.patchExample('unknown_op'), isNull);
    });

    test('mcpStoryEditingInstructions 保留核心规范并移除内置对话面板专属措辞', () {
      expect(mcpStoryEditingInstructions, contains('story_read'));
      expect(mcpStoryEditingInstructions, contains('asset_search'));
      expect(mcpStoryEditingInstructions, contains('story_patch'));
      expect(mcpStoryEditingInstructions, contains('story_validate'));
      expect(mcpStoryEditingInstructions, contains('story_preview'));
      expect(mcpStoryEditingInstructions, contains('evidence_read'));
      expect(mcpStoryEditingInstructions, isNot(contains('内置剧情编辑助手')));
      expect(mcpStoryEditingInstructions, isNot(contains('attachment_usage_propose')));
    });
  });

  group('StoryEditorToolExecutor 执行逻辑', () {
    test('asset_preview 支持单图、批量 Contact Sheet（上限 9）、同轮去重与 force', () async {
      final png = _realPngBytes(r: 200);
      final localKeys = <String>[];
      final assets = <String, EditorAsset>{};
      for (var i = 0; i < 10; i++) {
        final asset = EditorAsset.create(
          'bg_$i.png',
          _realPngBytes(width: 24 + i, height: 16, r: 20 + i * 20),
          width: 24 + i,
          height: 16,
        );
        assets[asset.key] = asset;
        localKeys.add(asset.key);
      }
      final ws = await EditorWorkspaceService.open(
        project: sampleProject().copyWith(assets: assets),
        sessionStore: MemoryAgentSessionStore(),
        materialIndex: EditorMaterialIndex(data: const EditorMaterialIndexData()),
        catalog: MediaCatalog(
          variables: const {},
          characters: const {},
          backgroundPpu: const {'bg_remote': 1},
        ),
      );
      final executor = StoryEditorToolExecutor(
        workspace: ws,
        previewService: StoryPreviewService(
          renderer: FakePreviewFrameRenderer(bytes: png),
        ),
        sessionProvider: () => null,
      );

      final single = await executor.execute(
        'asset_preview',
        {'assetKey': localKeys.first},
        allowImages: true,
      );
      expect(single.isError, isFalse);
      expect(single.previewGridMode, 'single');
      expect(single.images.single.mimeType, 'image/jpeg');
      expect(single.payload['visualThumbnailsQueued'], 1);

      final deduped = await executor.execute(
        'asset_preview',
        {'assetKey': localKeys.first},
        allowImages: true,
      );
      expect(deduped.images, isEmpty);
      expect(deduped.payload['alreadyPreviewedInTurn'], isTrue);

      final forced = await executor.execute(
        'asset_preview',
        {'assetKey': localKeys.first, 'force': true},
        allowImages: true,
      );
      expect(forced.images, hasLength(1));

      final batch = await executor.execute(
        'asset_preview',
        {'assetKeys': localKeys},
        allowImages: true,
      );
      expect(batch.previewGridMode, 'contact_sheet');
      expect(batch.images.single.mimeType, 'image/jpeg');
      // 首项已在上轮预览过，剩余最多 8 项拼图，且第 10 项超出上限被截断。
      expect(batch.previewVisualEntries.length, 8);
      expect(batch.payload['note'], contains('最多预览 9 个'));
    });

    test('story_preview 校验 route 并复用报告；evidence_read 按权限控制帧图返回', () async {
      final png = _realPngBytes(r: 90);
      final ws = await EditorWorkspaceService.open(
        project: _branchProject(),
        sessionStore: MemoryAgentSessionStore(),
      );
      final executor = StoryEditorToolExecutor(
        workspace: ws,
        previewService: StoryPreviewService(
          renderer: FakePreviewFrameRenderer(bytes: png),
        ),
        sessionProvider: () => null,
      );

      final badRoute = await executor.execute('story_preview', {
        'route': {'c1': '1'},
      });
      expect(badRoute.isError, isTrue);
      expect(badRoute.payload['code'], 'INVALID_OPERATION');

      final first = await executor.execute('story_preview', {
        'route': {'c2': '2'},
      });
      expect(first.isError, isFalse);
      expect(first.reusedPreview, isFalse);
      expect(first.previewReport, isNotNull);

      final second = await executor.execute('story_preview', {
        'route': {'c2': '2'},
      });
      expect(second.isError, isFalse);
      expect(second.reusedPreview, isTrue);
      expect(second.previewReport?.reportId, first.previewReport?.reportId);

      final frameId = first.previewReport!.frames.first.frameId;
      final noImage = await executor.execute(
        'evidence_read',
        {
          'reportId': first.previewReport!.reportId,
          'frameId': frameId,
          'includeImage': true,
        },
        allowEvidenceImages: false,
      );
      expect(noImage.images, isEmpty);

      final withImage = await executor.execute(
        'evidence_read',
        {
          'reportId': first.previewReport!.reportId,
          'frameId': frameId,
          'includeImage': true,
        },
        allowEvidenceImages: true,
      );
      expect(withImage.images, hasLength(1));
      expect(withImage.images.single.mimeType, 'image/png');
      expect(withImage.images.single.frameId, frameId);
    });

    test('lore_search 与 lore_read 支持去重、16000 字符安全裁剪和取消令牌', () async {
      final provider = _FakeLoreProvider(
        onSearch: (request, cancelToken) async {
          if (request.query == 'large') {
            return LoreSearchResult(
              scope: request.scope,
              snapshot: const LoreSnapshotMeta(
                storyCount: 200,
                characterCount: 1,
              ),
              stories: [
                for (var i = 0; i < 200; i++)
                  LoreStoryHit(
                    storyPath: 'obt/main/story_$i',
                    chapter: '第一章',
                    code: '1-$i',
                    name: '超长标题' * 30,
                    tag: '行动前',
                    groupType: 'MAIN_STORY',
                    lineCount: 100,
                  ),
              ],
            );
          }
          return LoreSearchResult(
            scope: request.scope,
            snapshot: const LoreSnapshotMeta(storyCount: 1, characterCount: 1),
          );
        },
        onReadStory: (request, cancelToken) async {
          final completer = Completer<LoreStoryReadResult>();
          cancelToken?.addListener(() {
            if (!completer.isCompleted) {
              completer.completeError(
                const LoreProviderException('CANCELLED', '已取消'),
              );
            }
          });
          return completer.future;
        },
      );
      final ws = await EditorWorkspaceService.open(
        project: sampleProject(),
        sessionStore: MemoryAgentSessionStore(),
      );
      final executor = StoryEditorToolExecutor(
        workspace: ws,
        previewService: StoryPreviewService(),
        sessionProvider: () => null,
        loreProvider: provider,
      );

      final first = await executor.execute('lore_search', {'query': '阿米娅'});
      expect(first.isError, isFalse);
      expect(provider.searchCalls, 1);

      final dup = await executor.execute('lore_search', {'query': '阿米娅'});
      expect(dup.payload['duplicate'], isTrue);
      expect(provider.searchCalls, 1);

      final large = await executor.execute('lore_search', {'query': 'large'});
      expect(large.isError, isFalse);
      expect(large.jsonText.length, lessThanOrEqualTo(16000));
      expect(large.payload['truncated'], isTrue);
      expect(() => jsonDecode(large.jsonText), returnsNormally);

      final listeners = <void Function()>[];
      final future = executor.execute(
        'lore_read',
        {'target': 'story', 'storyPath': 'obt/main/level_main_01'},
        addCancelListener: listeners.add,
        removeCancelListener: listeners.remove,
      );
      for (final listener in List<void Function()>.of(listeners)) {
        listener();
      }
      final cancelled = await future;
      expect(cancelled.isError, isTrue);
      expect(cancelled.payload['code'], 'CANCELLED');
    });

    test('filePath 导入模式校验授权目录，story_patch 串联钩子并写后自动校验试播', () async {
      final tempDir = await Directory.systemTemp.createTemp('ark_tools_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final allowedFile = File(
        '${tempDir.path}${Platform.pathSeparator}cover.png',
      );
      await allowedFile.writeAsBytes(_realPngBytes());

      final ws = await EditorWorkspaceService.open(
        project: sampleProject(),
        sessionStore: MemoryAgentSessionStore(),
      );
      final writer = ws.openSession(
        ownerKind: EditorSessionOwnerKind.mcp,
        permission: SessionPermission.readWrite(
          allowedImportDirs: {tempDir.path},
        ),
      );
      final events = <String>[];
      final executor = StoryEditorToolExecutor(
        workspace: ws,
        previewService: StoryPreviewService(
          renderer: FakePreviewFrameRenderer(bytes: _realPngBytes()),
        ),
        sessionProvider: () => writer,
        assetImportMode: StoryAssetImportMode.filePath,
        onBeforePatchApply: () => events.add('beforeApply'),
        onBeforeFirstWrite: () => events.add('beforeFirstWrite'),
        onPatchCommitted: (outcome, ops) => events.add('committed:${outcome.revision}'),
      );

      final blocked = await executor.execute('asset_import', {
        'filePath': '${tempDir.path}${Platform.pathSeparator}..${Platform.pathSeparator}secret.png',
      });
      expect(blocked.isError, isTrue);
      expect(blocked.payload['code'], EditorToolError.permissionDenied);

      final imported = await executor.execute('asset_import', {
        'filePath': allowedFile.path,
      });
      expect(imported.isError, isFalse);
      expect(imported.payload['assetKey'], startsWith('local_'));

      final missingRev = await executor.execute('story_patch', {
        'operations': [
          {'op': 'set_metadata', 'title': '缺版本'},
        ],
      });
      expect(missingRev.isError, isTrue);
      expect(missingRev.payload['code'], 'INVALID_OPERATION');

      final invalidOp = await executor.execute('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'update_args'},
        ],
      });
      expect(invalidOp.isError, isTrue);
      expect(invalidOp.payload['exampleOperation'], isA<Map>());

      events.clear();
      final patched = await executor.execute('story_patch', {
        'baseRevision': 0,
        'operations': [
          {
            'op': 'insert_commands',
            'beatRef': 'b1',
            'commands': [
              {
                'tag': 'dialogue',
                'args': {'name': '阿米娅', 'text': '准备出发。'},
              },
            ],
          },
        ],
      });
      expect(patched.isError, isFalse);
      expect(patched.patchOutcome?.applied, isTrue);
      expect(patched.validateResult, isNotNull);
      expect(patched.previewReport, isNotNull);
      expect(patched.payload['validation'], isA<Map>());
      expect(patched.payload['preview'], isA<Map>());
      expect(events, ['beforeApply', 'beforeFirstWrite', 'committed:1']);

      final commands = await executor.execute('command_catalog', {
        'commands': ['dialogue', 'delay'],
      });
      expect(commands.isError, isFalse);
      expect(commands.payload['commands'], isA<List>());

      final read = await executor.execute('story_read', {'view': 'outline'});
      expect(read.payload['revision'], 1);

      final search = await executor.execute('asset_search', {
        'includeMaterials': false,
        'limit': 1,
      });
      expect(search.payload['items'], hasLength(1));
      expect(search.payload.containsKey('truncated'), isTrue);
    });

    test('enableTurnDedupe=false 时同 key 素材预览与同参考据查询都不被去重跳过', () async {
      final png = _realPngBytes(r: 40);
      final asset = EditorAsset.create(
        'bg_0.png',
        _realPngBytes(width: 24, height: 16, r: 60),
        width: 24,
        height: 16,
      );
      final ws = await EditorWorkspaceService.open(
        project: sampleProject().copyWith(assets: {asset.key: asset}),
        sessionStore: MemoryAgentSessionStore(),
        materialIndex: EditorMaterialIndex(data: const EditorMaterialIndexData()),
        catalog: MediaCatalog(
          variables: const {},
          characters: const {},
          backgroundPpu: const {'bg_remote': 1},
        ),
      );
      final provider = _FakeLoreProvider();
      final executor = StoryEditorToolExecutor(
        workspace: ws,
        previewService: StoryPreviewService(
          renderer: FakePreviewFrameRenderer(bytes: png),
        ),
        sessionProvider: () => null,
        loreProvider: provider,
        enableTurnDedupe: false,
      );

      for (var i = 0; i < 2; i++) {
        final preview = await executor.execute(
          'asset_preview',
          {'assetKey': asset.key},
          allowImages: true,
        );
        expect(preview.isError, isFalse);
        expect(preview.previewGridMode, 'single');
        expect(preview.images, hasLength(1));
        expect(preview.payload['alreadyPreviewedInTurn'], isNot(isTrue));
        expect(preview.payload['visualThumbnailsQueued'], 1);
      }

      for (var i = 0; i < 2; i++) {
        final searched = await executor.execute('lore_search', {
          'query': '阿米娅',
        });
        expect(searched.isError, isFalse);
        expect(searched.payload['duplicate'], isNot(isTrue));
        expect(searched.payload['stories'], isA<List>());
      }
      expect(provider.searchCalls, 2);

      for (var i = 0; i < 2; i++) {
        final read = await executor.execute('lore_read', {
          'target': 'story',
          'storyPath': 'obt/main/level_main_01',
        });
        expect(read.isError, isFalse);
        expect(read.payload['duplicate'], isNot(isTrue));
        expect(read.payload['storyPath'], 'obt/main/level_main_01');
      }
      expect(provider.storyCalls, 2);
    });
  });
}
