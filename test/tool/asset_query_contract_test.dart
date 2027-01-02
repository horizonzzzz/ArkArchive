import 'dart:convert';
import 'dart:io';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_search.dart';
import 'package:arknights_story_player/app/lore_extra/roguelike_archive_data.dart';
import 'package:arknights_story_player/app/story_index/app_lore_provider.dart';
import 'package:arknights_story_player/app/story_index/asset_bundle_reader.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/tools/story_editor_tool_executor.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/memory_cache.dart';

/// 构建时读取暂存目录，普通测试读取 Flutter 实际打包的资源。
class _StagedBundle extends CachingAssetBundle {
  _StagedBundle(this.root);
  final String root;
  @override
  Future<ByteData> load(String key) async {
    if (!key.startsWith('assets/') || key.contains('..')) {
      throw ArgumentError(key);
    }
    return ByteData.sublistView(
      await File('$root/${key.substring(7)}').readAsBytes(),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('随包资源与共享考据工具', () {
    const stage = String.fromEnvironment('ARK_ASSET_STAGE');
    final bundle = stage.isEmpty ? rootBundle : _StagedBundle(stage);
    late AppLoreProvider provider;
    late LoreExtraSearchEngine engine;
    late AssetStore store;
    setUpAll(() async {
      engine = await LoreExtraSearchEngine.open(bundle: bundle);
      store = AssetStore(cache: MemoryCache());
      provider = AppLoreProvider(
        storyEngineLoader: () =>
            StorySearchEngine.open(AssetBundleStoryIndexReader(bundle: bundle)),
        characterRepository: CharacterRepository(bundle: bundle),
        storyRepository: StoryRepository(store),
        extraSearchEngineLoader: () async => engine,
        roguelikeRepository: RoguelikeRepository(bundle: bundle),
      );
    });
    tearDownAll(() => store.close());

    Future<Map<String, Object?>> read(Map<String, Object?> args) async {
      final result = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: args,
      );
      if (result.isError) fail('$args 读取失败 ${result.payload}');
      return result.payload;
    }

    test('所有扩展搜索结果可用原始 readArgs 唯一读回同一条目及形态', () async {
      final hits = (await provider.search(
        LoreSearchRequest(
          sourceTypes: const ['module', 'voice', 'skin', 'roguelike'],
          limit: engine.docCount,
        ),
      )).extraHits;
      expect(hits, isNotEmpty);
      expect(hits.length, engine.docCount);
      final seen = <String>{};
      for (final hit in hits) {
        final args = hit.readArgs!;
        final result = await read(args);
        final rogue = hit.sourceType == 'roguelike';
        final list = result[rogue ? 'items' : args['section']] as List?;
        if (!seen.add(jsonEncode(args)) ||
            (rogue
                ? result['topicId'] != hit.topicId ||
                      result['section'] != '${hit.subType}s'
                : result['personId'] != hit.personId ||
                      args['section'] != '${hit.sourceType}s') ||
            list == null ||
            list.length != 1 ||
            list.single[hit.sourceType == 'skin' ? 'skinId' : 'id'] !=
                hit.entryId ||
            (hit.formId.isNotEmpty && list.single['formId'] != hit.formId) ||
            result['truncated'] == true) {
          fail('条目定位不唯一、错误或被截断 $args');
        }
      }
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('按工具游标遍历所有藏品、小队与结局，逐条核对 ID 和顺序', () async {
      final repo = provider.roguelikeRepository;
      for (final topic in (await repo.loadIndex()).topics) {
        final detail = await repo.loadTopic(topic.id);
        for (final section in ['relics', 'squads', 'endings']) {
          final ids = <String>[];
          final expected = switch (section) {
            'relics' => detail.relics.map((r) => r.id),
            'squads' => detail.squads.map((s) => s.id),
            _ => detail.endings.map((e) => e.id),
          };
          while (true) {
            final page = await read({
              'target': 'roguelike',
              'topicId': topic.id,
              'section': section,
              'cursor': ids.length,
            });
            final items = page['items'] as List? ?? [];
            ids.addAll(items.map((item) => item['id'] as String));
            if (page['nextCursor'] == null) break;
            expect(items, isNotEmpty);
            expect(page['nextCursor'], ids.length);
            expect(ids.length, lessThan(expected.length));
          }
          expect(ids, orderedEquals(expected), reason: '${topic.id} $section');
        }
      }
    });
  });
}
