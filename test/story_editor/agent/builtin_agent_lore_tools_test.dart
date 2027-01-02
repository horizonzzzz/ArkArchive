import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/builtin_agent_controller.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/agent/agent_chat_panel.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import '../../helpers/editor_storage_fake.dart';
import '../../helpers/memory_cache.dart';
import '../shared/test_helpers.dart';
import 'agent_core_test_helpers.dart';

class _FakeLoreProvider implements EditorLoreProvider {
  int searchCalls = 0;
  int storyReadCalls = 0;
  int characterReadCalls = 0;
  LoreSearchRequest? lastSearch;
  LoreStoryReadRequest? lastStoryRead;
  LoreCharacterReadRequest? lastCharacterRead;
  LoreComicReadRequest? lastComicRead;
  Future<LoreSearchResult> Function(
    LoreSearchRequest request,
    LoreCancelToken? cancelToken,
  )?
  onSearch;
  Future<LoreStoryReadResult> Function(
    LoreStoryReadRequest request,
    LoreCancelToken? cancelToken,
  )?
  onStoryRead;
  Future<LoreCharacterReadResult> Function(
    LoreCharacterReadRequest request,
    LoreCancelToken? cancelToken,
  )?
  onCharacterRead;
  Future<LoreComicReadResult> Function(
    LoreComicReadRequest request,
    LoreCancelToken? cancelToken,
  )?
  onComicRead;
  LoreSearchResult searchResult = _searchResult();
  LoreStoryReadResult storyResult = _textResult();
  LoreCharacterReadResult characterResult = _characterResult();

  @override
  Future<LoreSearchResult> search(
    LoreSearchRequest request, {
    LoreCancelToken? cancelToken,
  }) {
    searchCalls++;
    lastSearch = request;
    return onSearch?.call(request, cancelToken) ?? Future.value(searchResult);
  }

  @override
  Future<LoreStoryReadResult> readStory(
    LoreStoryReadRequest request, {
    LoreCancelToken? cancelToken,
  }) {
    storyReadCalls++;
    lastStoryRead = request;
    return onStoryRead?.call(request, cancelToken) ?? Future.value(storyResult);
  }

  @override
  Future<LoreCharacterReadResult> readCharacter(
    LoreCharacterReadRequest request, {
    LoreCancelToken? cancelToken,
  }) {
    characterReadCalls++;
    lastCharacterRead = request;
    return onCharacterRead?.call(request, cancelToken) ??
        Future.value(characterResult);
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
    lastComicRead = request;
    final handler = onComicRead;
    if (handler != null) return handler(request, cancelToken);
    return const LoreComicReadResult();
  }
}

LoreSnapshotMeta _snapshot() =>
    const LoreSnapshotMeta(storyCount: 10, characterCount: 20);

LoreSearchResult _searchResult() => LoreSearchResult(
  scope: LoreSearchScope.all,
  snapshot: _snapshot(),
  characters: const [
    LoreCharacterHit(
      personId: 'char_002_amiya',
      name: '阿米娅',
      kind: 'operator',
      appellation: '罗德岛',
      aliases: ['阿米娅'],
      faction: '罗德岛',
      profession: '术师',
      rarity: 5,
      forms: [
        {'id': 'default', 'name': '默认'},
      ],
      storyCount: 1,
      lineCount: 2,
    ),
  ],
  stories: const [
    LoreStoryHit(
      storyPath: 'main/01',
      chapter: '序章',
      code: '01',
      name: '黑暗时代',
      tag: 'main',
      groupType: 'main',
      lineCount: 3,
    ),
  ],
  dialogues: const [
    LoreDialogueStoryGroup(
      storyPath: 'main/01',
      chapter: '序章',
      title: '黑暗时代',
      totalHitsInStory: 1,
      hits: [
        LoreDialogueHitItem(
          lineIndex: 0,
          commandIndex: 0,
          line: 1,
          type: 'dialogue',
          speaker: '阿米娅',
          personId: 'char_002_amiya',
          text: '博士，该出发了。',
          contextBefore: [],
          contextAfter: ['好的。'],
        ),
      ],
    ),
  ],
  truncated: false,
  notices: const [],
);

LoreStoryReadResult _textResult() => const LoreStoryReadResult(
  storyPath: 'main/01',
  chapter: '序章',
  title: '黑暗时代',
  view: LoreStoryReadView.text,
  totalLines: 2,
  startIndex: 0,
  lines: [
    LoreStoryTextLine(
      lineIndex: 0,
      commandIndex: 0,
      line: 1,
      type: 'dialogue',
      speaker: '阿米娅',
      personId: 'char_002_amiya',
      text: '博士，该出发了。',
    ),
    LoreStoryTextLine(
      lineIndex: 1,
      commandIndex: 1,
      line: 2,
      type: 'dialogue',
      speaker: '博士',
      text: '走吧。',
    ),
  ],
  nextStartIndex: null,
  rawAvailable: true,
  rawSource: LoreRawScriptSource.downloaded,
  truncated: false,
  notices: [],
);

LoreCharacterReadResult _characterResult() => const LoreCharacterReadResult(
  personId: 'char_002_amiya',
  name: '阿米娅',
  kind: 'operator',
  appellation: '罗德岛',
  aliases: ['阿米娅'],
  faction: '罗德岛',
  profession: '术师',
  rarity: 5,
  forms: [
    {'id': 'default', 'name': '默认'},
  ],
  storyCount: 1,
  lineCount: 2,
  profile: [LoreCharacterProfileEntry(title: '基础档案', text: '罗德岛领袖。')],
  appearances: [
    LoreCharacterAppearanceItem(
      storyPath: 'main/01',
      chapter: '序章',
      title: '黑暗时代',
      lineCount: 1,
      snippets: [
        {'commandIndex': 0, 'line': 1, 'speaker': '阿米娅', 'text': '博士，该出发了。'},
      ],
    ),
  ],
  truncated: false,
);

Future<List<Map<String, Object?>>> _runSingleTurnTools({
  _FakeLoreProvider? provider,
  required List<AgentToolCall> calls,
  bool writable = true,
}) async {
  final env = await openAgentTestEnv();
  final adapter = FakeChatModelAdapter([
    (_) async => agentTurn(toolCalls: calls),
    (_) async => agentTurn(text: '完成'),
  ]);
  final controller = env.controller(adapter, loreProvider: provider);
  addTearDown(controller.dispose);
  controller.attachSession(writable ? env.writeSession() : env.readSession());
  await controller.sendUserMessage('测试');
  return decodedAgentToolMessages(controller);
}

Future<List<String>> _exposedToolNames({EditorLoreProvider? provider}) async {
  final env = await openAgentTestEnv();
  final adapter = FakeChatModelAdapter([(_) async => agentTurn(text: '好的')]);
  final controller = env.controller(adapter, loreProvider: provider);
  addTearDown(controller.dispose);
  controller.attachSession(env.readSession());
  await controller.sendUserMessage('你好');
  return adapter.requests.single.tools.map((tool) => tool.name).toList();
}

void main() {
  group('lore 工具契约与运行时', () {
    test('未注入 loreProvider 时不暴露 lore 工具；注入后只读会话也暴露', () async {
      final without = await _exposedToolNames();
      expect(without, isNot(contains('lore_search')));
      expect(without, isNot(contains('lore_read')));

      final withProvider = await _exposedToolNames(
        provider: _FakeLoreProvider(),
      );
      expect(withProvider, containsAll(['lore_search', 'lore_read']));

      final results = await _runSingleTurnTools(
        provider: _FakeLoreProvider(),
        writable: false,
        calls: [
          agentCall('read-1', 'lore_search', {'query': '博士'}),
        ],
      );
      expect(results.single['source'], 'local_bundle');
    });

    test('lore_search 参数校验、clamp 与结果透传', () async {
      final provider = _FakeLoreProvider();
      final results = await _runSingleTurnTools(
        provider: provider,
        calls: [
          agentCall('s-empty', 'lore_search', {}),
          agentCall('s-scope', 'lore_search', {'scope': 'bad', 'query': '博士'}),
          agentCall('s-sort', 'lore_search', {'query': '博士', 'sort': 'bad'}),
          agentCall('s-default', 'lore_search', {'query': '博士'}),
          agentCall('s-clamp', 'lore_search', {
            'query': '凯尔希',
            'limit': 999,
            'maxHitsPerStory': 99,
            'sort': 'storyOrder',
          }),
        ],
      );

      expect(results[0]['code'], 'INVALID_OPERATION');
      expect(results[1]['code'], 'INVALID_OPERATION');
      expect(results[2]['code'], 'INVALID_OPERATION');
      expect(results[3]['scope'], 'all');
      expect(results[4]['scope'], 'all');

      final result = results[3];
      expect(result['scope'], 'all');
      expect(result['source'], 'local_bundle');
      expect((result['characters'] as List).single['name'], '阿米娅');
      expect((result['dialogues'] as List).single['storyPath'], 'main/01');

      expect(provider.searchCalls, 2);
      expect(provider.lastSearch!.limit, 20);
      expect(provider.lastSearch!.maxHitsPerStory, 5);
      expect(provider.lastSearch!.sort, 'storyOrder');
    });

    test('lore_read story(text/raw) 与 character 参数校验、clamp 和透传', () async {
      final provider = _FakeLoreProvider();
      final results = await _runSingleTurnTools(
        provider: provider,
        calls: [
          agentCall('r-target', 'lore_read', {'target': 'bad'}),
          agentCall('r-nopath', 'lore_read', {'target': 'story'}),
          agentCall('r-text', 'lore_read', {
            'target': 'story',
            'storyPath': 'main/01',
          }),
          agentCall('r-raw', 'lore_read', {
            'target': 'story',
            'storyPath': 'main/01',
            'view': 'raw',
            'limit': 999,
            'before': 999,
            'after': 999,
          }),
          agentCall('r-noid', 'lore_read', {'target': 'character'}),
          agentCall('r-char', 'lore_read', {
            'target': 'character',
            'personId': 'char_002_amiya',
            'section': 'appearances',
            'cursor': -5,
            'limit': 999,
          }),
        ],
      );

      expect(results[0]['code'], 'INVALID_OPERATION');
      expect(results[1]['code'], 'INVALID_OPERATION');
      expect(results[2]['view'], 'text');
      expect(results[2]['lines'], isNotEmpty);
      expect(results[4]['code'], 'INVALID_OPERATION');
      expect(results[5]['name'], '阿米娅');
      expect(results[5]['profile'], isNotEmpty);

      expect(provider.lastStoryRead!.view, LoreStoryReadView.raw);
      expect(provider.lastStoryRead!.limit, 120);
      expect(provider.lastStoryRead!.before, 60);
      expect(provider.lastStoryRead!.after, 80);
      expect(
        provider.lastCharacterRead!.section,
        LoreCharacterSection.appearances,
      );
      expect(provider.lastCharacterRead!.cursor, 0);
      expect(provider.lastCharacterRead!.limit, 50);
    });

    test('LoreProviderException 映射为结构化工具错误', () async {
      final provider = _FakeLoreProvider();
      provider.onSearch = (request, token) async =>
          throw const LoreProviderException(
            'LORE_SNAPSHOT_MISSING',
            '缺少本地原作索引。',
          );
      final results = await _runSingleTurnTools(
        provider: provider,
        calls: [
          agentCall('e-1', 'lore_search', {'query': '博士'}),
        ],
      );
      expect(results.single, {
        'ok': false,
        'code': 'LORE_SNAPSHOT_MISSING',
        'message': '缺少本地原作索引。',
      });
    });

    test('同轮重复参数去重，新一轮用户消息后计数重置', () async {
      final provider = _FakeLoreProvider();
      final env = await openAgentTestEnv();
      final adapter = FakeChatModelAdapter([
        (_) async => agentTurn(
          toolCalls: [
            agentCall('d-1', 'lore_search', {'query': '博士'}),
            agentCall('d-2', 'lore_search', {'query': '博士'}),
          ],
        ),
        (_) async => agentTurn(text: '第一轮完成'),
        (_) async => agentTurn(
          toolCalls: [
            agentCall('d-3', 'lore_search', {'query': '博士'}),
          ],
        ),
        (_) async => agentTurn(text: '第二轮完成'),
      ]);
      final controller = env.controller(adapter, loreProvider: provider);
      addTearDown(controller.dispose);
      controller.attachSession(env.readSession());

      await controller.sendUserMessage('查一下博士');
      expect(provider.searchCalls, 1);
      final firstTurn = decodedAgentToolMessages(controller);
      expect(firstTurn[0]['source'], 'local_bundle');
      expect(firstTurn[0].containsKey('duplicate'), isFalse);
      expect(firstTurn[1]['ok'], isTrue);
      expect(firstTurn[1]['duplicate'], isTrue);
      expect(firstTurn[1]['notice'], isA<String>());

      await controller.sendUserMessage('再查一次博士');
      expect(provider.searchCalls, 2);
      final secondTurn = decodedAgentToolMessages(controller);
      expect(secondTurn.last['source'], 'local_bundle');
      expect(secondTurn.last.containsKey('duplicate'), isFalse);
    });

    test('超大结果在 16000 字符预算内安全裁剪并保持合法 JSON', () async {
      final provider = _FakeLoreProvider();
      provider.storyResult = LoreStoryReadResult(
        storyPath: 'main/large',
        chapter: '序章',
        title: '超长剧情',
        view: LoreStoryReadView.raw,
        totalLines: 0,
        startIndex: 0,
        rawAvailable: true,
        rawSource: LoreRawScriptSource.downloaded,
        rawLines: [for (var i = 0; i < 600; i++) 'line $i ${'x' * 60}'],
        truncated: false,
        notices: const [],
      );
      final env = await openAgentTestEnv();
      final adapter = FakeChatModelAdapter([
        (_) async => agentTurn(
          toolCalls: [
            agentCall('big-1', 'lore_read', {
              'target': 'story',
              'storyPath': 'main/large',
              'view': 'raw',
              'limit': 120,
            }),
          ],
        ),
        (_) async => agentTurn(text: '完成'),
      ]);
      final controller = env.controller(adapter, loreProvider: provider);
      addTearDown(controller.dispose);
      controller.attachSession(env.readSession());
      await controller.sendUserMessage('读原始脚本');

      final text = agentToolMessages(controller).single.text;
      expect(text.length, lessThanOrEqualTo(16000));
      final decoded = jsonDecode(text) as Map<String, Object?>;
      expect(decoded['rawLines'], isNotEmpty);
      expect(decoded['truncated'], isTrue);
      expect(decoded['notices'], isNotEmpty);
    });

    test('stop() 取消正在进行的 lore 读取', () async {
      final provider = _FakeLoreProvider();
      final started = Completer<void>();
      final gate = Completer<LoreStoryReadResult>();
      LoreCancelToken? seenToken;
      provider.onStoryRead = (request, cancelToken) {
        seenToken = cancelToken;
        started.complete();
        return gate.future;
      };
      final env = await openAgentTestEnv();
      final adapter = FakeChatModelAdapter([
        (_) async => agentTurn(
          toolCalls: [
            agentCall('c-1', 'lore_read', {
              'target': 'story',
              'storyPath': 'main/01',
            }),
          ],
        ),
        (_) async => agentTurn(text: '完成'),
      ]);
      final controller = env.controller(adapter, loreProvider: provider);
      addTearDown(controller.dispose);
      controller.attachSession(env.readSession());

      final run = controller.sendUserMessage('读取剧情');
      await started.future.timeout(const Duration(seconds: 5));
      controller.stop();
      expect(seenToken?.isCancelled, isTrue);
      gate.complete(_textResult());
      await run.timeout(const Duration(seconds: 5));
      expect(controller.state, BuiltinAgentRunState.stopped);
    });
  });

  group('桥接活动条文案', () {
    test('EditorAgentBridge 活动条步骤文案映射 lore 工具', () async {
      final storage = EditorStorageFake();
      final original = sampleProject(title: '原作品');
      storage.projects[original.id] = original;
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final settings = await createTestSettingsRepository(store);
      final adapter = FakeChatModelAdapter([
        (_) async => agentTurn(
          toolCalls: [
            agentCall('b-1', 'lore_search', {'query': '博士'}),
            agentCall('b-2', 'lore_read', {
              'target': 'story',
              'storyPath': 'main/01',
            }),
          ],
        ),
        (_) async => agentTurn(text: '已参考原作资料'),
      ]);
      final bridge = createTestAgentBridge(
        storage: storage,
        store: store,
        aiSettingsRepository: settings,
        chatModelAdapter: adapter,
        loreProvider: _FakeLoreProvider(),
      );
      await bridge.bindProject(original);
      await bridge.sendMessage('参考一下原作', const []);

      final groups = bridge.messageViews
          .map((view) => view.activityGroup)
          .whereType<AgentActivityGroup>()
          .toList();
      final steps = groups.expand((group) => group.steps).toList();
      expect(
        steps.map((step) => step.label),
        containsAll(['检索剧情与档案', '读取剧情与档案']),
      );
      expect(groups.any((group) => group.summary.contains('检索档案')), isTrue);
      expect(groups.any((group) => group.summary.contains('读取档案')), isTrue);
    });
  });

  group('泰拉记事社多模态漫画拼图与视觉门控', () {
    test('支持视觉的模型读取漫画话数时注入 1 张带页码映射的拼图消息', () async {
      final png = Uint8List.fromList(
        img.encodePng(img.Image(width: 60, height: 80)),
      );
      var visualTurnVerified = false;
      final provider = _FakeLoreProvider()
        ..onComicRead = (request, _) async => LoreComicReadResult(
          comicCid: '3114',
          comicTitle: '序言组曲：火与路',
          comicType: 1,
          direction: 'left',
          episodeCid: '1565',
          episodeLabel: '01 · 上篇',
          totalPages: 4,
          rawPages: request.includeImages
              ? [
                  LoreComicRawPage(pageNum: 1, bytes: png, width: 60, height: 80),
                  LoreComicRawPage(pageNum: 2, bytes: png, width: 60, height: 80),
                  LoreComicRawPage(pageNum: 3, bytes: png, width: 60, height: 80),
                ]
              : const [],
        );
      final env = await openAgentTestEnv();
      final adapter = FakeChatModelAdapter([
        (_) async => agentTurn(
          toolCalls: [
            agentCall('comic-1', 'lore_read', {
              'target': 'comic',
              'comicCid': '3114',
              'episodeCid': '1565',
              'startPage': 1,
              'pageCount': 3,
            }),
          ],
        ),
        (request) async {
          final visualMsgs = request.messages
              .where((m) => m.images.isNotEmpty)
              .toList();
          expect(visualMsgs, hasLength(1));
          expect(visualMsgs.single.images.single.mimeType, 'image/jpeg');
          expect(visualMsgs.single.text, contains('P1'));
          expect(visualMsgs.single.text, contains('P3'));
          visualTurnVerified = true;
          return agentTurn(text: '已阅读漫画第 1-3 页');
        },
      ]);
      final controller = env.controller(adapter, loreProvider: provider);
      addTearDown(controller.dispose);
      controller.attachSession(env.readSession());
      await controller.sendUserMessage('看看漫画前 3 页');

      expect(visualTurnVerified, isTrue);
      expect(provider.lastComicRead?.includeImages, isTrue);
      final toolPayload = decodedAgentToolMessages(controller).single;
      expect(toolPayload['visualMode'], 'comic_contact_sheet');
      expect(toolPayload['imagesReturned'], 1);
      expect(toolPayload['readingOrderHint'], contains('右向左'));
    });

    test('纯文本模型（supportsVision=false）调用漫画阅读不拉取图片并返回清晰提示', () async {
      final provider = _FakeLoreProvider()
        ..onComicRead = (request, _) async => LoreComicReadResult(
          comicCid: '3114',
          comicTitle: '序言组曲：火与路',
          episodeCid: '1565',
          episodeLabel: '01 · 上篇',
          totalPages: 4,
          rawPages: const [],
        );
      final env = await openAgentTestEnv();
      final baseSettings = testAiSettings();
      final activeProvider = baseSettings.chat.activeProvider;
      final textOnlySettings = baseSettings.copyWith(
        chat: baseSettings.chat.copyWith(
          providers: [
            activeProvider.copyWith(
              modelProfiles: {
                activeProvider.activeModelId: AiModelProfile(
                  modelId: activeProvider.activeModelId,
                  supportsVision: false,
                ),
              },
            ),
          ],
        ),
      );
      final adapter = FakeChatModelAdapter([
        (_) async => agentTurn(
          toolCalls: [
            agentCall('comic-txt', 'lore_read', {
              'target': 'comic',
              'comicCid': '3114',
              'episodeCid': '1565',
            }),
          ],
        ),
        (request) async {
          expect(
            request.messages.where((m) => m.images.isNotEmpty),
            isEmpty,
          );
          return agentTurn(text: '当前模型无法查看图片');
        },
      ]);
      final controller = env.controller(
        adapter,
        settings: textOnlySettings,
        loreProvider: provider,
      );
      addTearDown(controller.dispose);
      controller.attachSession(env.readSession());
      await controller.sendUserMessage('读取漫画页面');

      expect(provider.lastComicRead?.includeImages, isFalse);
      final toolPayload = decodedAgentToolMessages(controller).single;
      expect(toolPayload['visionSupported'], isFalse);
      expect(toolPayload['imagesReturned'], 0);
      expect((toolPayload['notices'] as List).join(' '), contains('多模态'));
    });
  });
}
