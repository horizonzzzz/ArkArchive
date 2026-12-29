import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/agent_chat_panel.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/builtin_agent_controller.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_bridge.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/editor_storage_fake.dart';
import '../../helpers/memory_cache.dart';
import '../shared/test_helpers.dart';

const _modelId = 'fake-model';

class _FakeRenderer implements PreviewFrameRenderer {
  @override
  Future<Uint8List?> renderFrame(PreviewRenderRequest request) async =>
      Uint8List.fromList([1, 2, 3]);

  @override
  Future<Uint8List?> composeContactSheet({
    required List<PreviewFrame> frames,
    required int width,
    required int height,
  }) async => Uint8List.fromList([7, frames.length]);
}

class _FakeAdapter implements ChatModelAdapter {
  _FakeAdapter(this.handlers);

  final List<Future<ChatTurnResult> Function(ChatTurnRequest)> handlers;
  final List<ChatTurnRequest> requests = [];
  int _calls = 0;

  @override
  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required String apiKey,
    AiCancelToken? cancelToken,
  }) async => const ModelDiscoveryResult();

  @override
  Future<CapabilityProbeResult> probeCapabilities({
    required AiChatConfig config,
    required String apiKey,
    String? modelId,
    AiCancelToken? cancelToken,
  }) async => CapabilityProbeResult(
    baseUrl: config.baseUrl,
    resolvedModel: modelId ?? config.modelId,
    authOk: true,
    toolsOk: true,
    visionOk: false,
    testedAt: DateTime.utc(2026, 1, 1),
  );

  @override
  Future<ChatTurnResult> sendTurn(ChatTurnRequest request) {
    requests.add(request);
    final index = _calls++;
    if (index >= handlers.length) {
      fail('意外的模型调用 #$index');
    }
    return handlers[index](request);
  }
}

class _FakeLoreProvider implements EditorLoreProvider {
  int searchCalls = 0;
  int storyReadCalls = 0;
  int characterReadCalls = 0;
  LoreSearchRequest? lastSearch;
  LoreStoryReadRequest? lastStoryRead;
  LoreCharacterReadRequest? lastCharacterRead;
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
    return onStoryRead?.call(request, cancelToken) ??
        Future.value(storyResult);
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
  profile: [
    LoreCharacterProfileEntry(title: '基础档案', text: '罗德岛领袖。'),
  ],
  appearances: [
    LoreCharacterAppearanceItem(
      storyPath: 'main/01',
      chapter: '序章',
      title: '黑暗时代',
      lineCount: 1,
      snippets: [
        {
          'commandIndex': 0,
          'line': 1,
          'speaker': '阿米娅',
          'text': '博士，该出发了。',
        },
      ],
    ),
  ],
  truncated: false,
);

EditorProject _project() => EditorProject(
  id: '0123456789abcdef0123456789abcdef',
  title: '测试作品',
  scenes: [
    EditorScene('第一幕', [
      StoryBeat('开场', [
        EditCommand('background', {'image': 'bg_room'}),
        EditCommand('dialogue', {'name': '阿米娅', 'text': '博士，该出发了。'}),
      ]),
    ]),
  ],
  updatedAt: DateTime.utc(2026, 1, 1),
);

AiSettings _settings() => AiSettings(
  chat: const AiChatConfig(
    enabled: true,
    activeProviderId: 'default',
    providers: [
      AiChatProviderProfile(
        id: 'default',
        name: 'Default',
        baseUrl: 'https://chat.example.com/v1',
        activeModelId: _modelId,
        capabilityCache: ModelCapabilityCache(
          baseUrl: 'https://chat.example.com/v1',
          modelId: _modelId,
          authOk: true,
          toolsOk: true,
          visionOk: false,
        ),
      ),
    ],
  ),
  image: const AiImageConfig(
    enabled: false,
    status: ImageServiceStatus.unconfigured,
  ),
  configVersion: 1,
);

ChatTurnResult _turn({
  String text = '',
  List<AgentToolCall> toolCalls = const [],
}) => ChatTurnResult(
  text: text,
  toolCalls: toolCalls,
  usage: const ChatTokenUsage(),
  requestCount: 1,
  modelId: _modelId,
);

AgentToolCall _call(String id, String name, Map<String, Object?> args) =>
    AgentToolCall(id: id, name: name, arguments: args);

List<AgentChatMessage> _toolMessages(BuiltinAgentController controller) =>
    controller.messages
        .where((message) => message.role == AgentMessageRole.tool)
        .toList();

List<Map<String, Object?>> _decodeTools(BuiltinAgentController controller) => [
  for (final message in _toolMessages(controller))
    jsonDecode(message.text) as Map<String, Object?>,
];

class _Env {
  _Env({
    required this.store,
    required this.workspace,
    required this.previewService,
  });

  final MemoryAgentSessionStore store;
  final EditorWorkspaceService workspace;
  final StoryPreviewService previewService;
  late final ImageGenService imageGenService = ImageGenService();

  BuiltinAgentController controller(
    ChatModelAdapter adapter, {
    EditorLoreProvider? loreProvider,
  }) => BuiltinAgentController(
    workspace: workspace,
    previewService: previewService,
    imageGenService: imageGenService,
    sessionStore: store,
    modelAdapter: adapter,
    settingsProvider: _settings,
    chatApiKeyProvider: () async => 'chat-key',
    loreProvider: loreProvider,
  );
}

Future<_Env> _openEnv() async {
  final store = MemoryAgentSessionStore();
  final workspace = await EditorWorkspaceService.open(
    project: _project(),
    sessionStore: store,
  );
  return _Env(
    store: store,
    workspace: workspace,
    previewService: StoryPreviewService(renderer: _FakeRenderer()),
  );
}

EditorSession _writeSession(_Env env) => env.workspace.openSession(
  ownerKind: EditorSessionOwnerKind.builtinAgent,
  permission: const SessionPermission.readWrite(),
);

EditorSession _readSession(_Env env) => env.workspace.openSession(
  ownerKind: EditorSessionOwnerKind.builtinAgent,
  permission: const SessionPermission.readOnly(),
);

Future<List<Map<String, Object?>>> _runSingleTurnTools({
  _FakeLoreProvider? provider,
  required List<AgentToolCall> calls,
  bool writable = true,
}) async {
  final env = await _openEnv();
  final adapter = _FakeAdapter([
    (_) async => _turn(toolCalls: calls),
    (_) async => _turn(text: '完成'),
  ]);
  final controller = env.controller(adapter, loreProvider: provider);
  addTearDown(controller.dispose);
  controller.attachSession(writable ? _writeSession(env) : _readSession(env));
  await controller.sendUserMessage('测试');
  return _decodeTools(controller);
}

Future<List<String>> _exposedToolNames({EditorLoreProvider? provider}) async {
  final env = await _openEnv();
  final adapter = _FakeAdapter([(_) async => _turn(text: '好的')]);
  final controller = env.controller(adapter, loreProvider: provider);
  addTearDown(controller.dispose);
  controller.attachSession(_readSession(env));
  await controller.sendUserMessage('你好');
  return adapter.requests.single.tools.map((tool) => tool.name).toList();
}

Future<AiSettingsRepository> _settingsRepository(AssetStore store) async {
  final repo = AiSettingsRepository(
    store: store,
    secretStore: MemoryAiSecretStore(),
  );
  await repo.loadSettings();
  await repo.saveChatConfig(
    const AiChatConfig(
      enabled: true,
      activeProviderId: 'default',
      providers: [
        AiChatProviderProfile(
          id: 'default',
          name: 'Default',
          baseUrl: 'https://chat.example.com/v1',
          activeModelId: _modelId,
        ),
      ],
    ),
    newApiKey: 'chat-key',
  );
  return repo;
}

void main() {
  test('1. 未注入 loreProvider 时不暴露 lore 工具；注入后只读会话也暴露', () async {
    final without = await _exposedToolNames();
    expect(without, isNot(contains('lore_search')));
    expect(without, isNot(contains('lore_read')));

    final withProvider = await _exposedToolNames(provider: _FakeLoreProvider());
    expect(withProvider, containsAll(['lore_search', 'lore_read']));

    final results = await _runSingleTurnTools(
      provider: _FakeLoreProvider(),
      writable: false,
      calls: [_call('read-1', 'lore_search', {'query': '博士'})],
    );
    expect(results.single['source'], 'local_bundle');
  });

  test('2. lore_search 参数校验、clamp 与结果透传', () async {
    final provider = _FakeLoreProvider();
    final results = await _runSingleTurnTools(
      provider: provider,
      calls: [
        _call('s-empty', 'lore_search', {}),
        _call('s-scope', 'lore_search', {'scope': 'bad', 'query': '博士'}),
        _call('s-sort', 'lore_search', {'query': '博士', 'sort': 'bad'}),
        _call('s-default', 'lore_search', {'query': '博士'}),
        _call('s-clamp', 'lore_search', {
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

  test('3. lore_read story(text/raw) 与 character 参数校验、clamp 和透传', () async {
    final provider = _FakeLoreProvider();
    final results = await _runSingleTurnTools(
      provider: provider,
      calls: [
        _call('r-target', 'lore_read', {'target': 'bad'}),
        _call('r-nopath', 'lore_read', {'target': 'story'}),
        _call('r-text', 'lore_read', {'target': 'story', 'storyPath': 'main/01'}),
        _call('r-raw', 'lore_read', {
          'target': 'story',
          'storyPath': 'main/01',
          'view': 'raw',
          'limit': 999,
          'before': 999,
          'after': 999,
        }),
        _call('r-noid', 'lore_read', {'target': 'character'}),
        _call('r-char', 'lore_read', {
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
    expect(provider.lastCharacterRead!.section, LoreCharacterSection.appearances);
    expect(provider.lastCharacterRead!.cursor, 0);
    expect(provider.lastCharacterRead!.limit, 50);
  });

  test('4. LoreProviderException 映射为结构化工具错误', () async {
    final provider = _FakeLoreProvider();
    provider.onSearch = (request, token) async =>
        throw const LoreProviderException('LORE_SNAPSHOT_MISSING', '缺少本地原作索引。');
    final results = await _runSingleTurnTools(
      provider: provider,
      calls: [_call('e-1', 'lore_search', {'query': '博士'})],
    );
    expect(results.single, {
      'ok': false,
      'code': 'LORE_SNAPSHOT_MISSING',
      'message': '缺少本地原作索引。',
    });
  });

  test('5. 同轮重复参数去重，新一轮用户消息后计数重置', () async {
    final provider = _FakeLoreProvider();
    final env = await _openEnv();
    final adapter = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          _call('d-1', 'lore_search', {'query': '博士'}),
          _call('d-2', 'lore_search', {'query': '博士'}),
        ],
      ),
      (_) async => _turn(text: '第一轮完成'),
      (_) async => _turn(
        toolCalls: [_call('d-3', 'lore_search', {'query': '博士'})],
      ),
      (_) async => _turn(text: '第二轮完成'),
    ]);
    final controller = env.controller(adapter, loreProvider: provider);
    addTearDown(controller.dispose);
    controller.attachSession(_readSession(env));

    await controller.sendUserMessage('查一下博士');
    expect(provider.searchCalls, 1);
    final firstTurn = _decodeTools(controller);
    expect(firstTurn[0]['source'], 'local_bundle');
    expect(firstTurn[0].containsKey('duplicate'), isFalse);
    expect(firstTurn[1]['ok'], isTrue);
    expect(firstTurn[1]['duplicate'], isTrue);
    expect(firstTurn[1]['notice'], isA<String>());

    await controller.sendUserMessage('再查一次博士');
    expect(provider.searchCalls, 2);
    final secondTurn = _decodeTools(controller);
    expect(secondTurn.last['source'], 'local_bundle');
    expect(secondTurn.last.containsKey('duplicate'), isFalse);
  });

  test('6. 超大结果在 16000 字符预算内安全裁剪并保持合法 JSON', () async {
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
      rawLines: [
        for (var i = 0; i < 600; i++) 'line $i ${'x' * 60}',
      ],
      truncated: false,
      notices: const [],
    );
    final env = await _openEnv();
    final adapter = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          _call('big-1', 'lore_read', {
            'target': 'story',
            'storyPath': 'main/large',
            'view': 'raw',
            'limit': 120,
          }),
        ],
      ),
      (_) async => _turn(text: '完成'),
    ]);
    final controller = env.controller(adapter, loreProvider: provider);
    addTearDown(controller.dispose);
    controller.attachSession(_readSession(env));
    await controller.sendUserMessage('读原始脚本');

    final text = _toolMessages(controller).single.text;
    expect(text.length, lessThanOrEqualTo(16000));
    final decoded = jsonDecode(text) as Map<String, Object?>;
    expect(decoded['rawLines'], isNotEmpty);
    expect(decoded['truncated'], isTrue);
    expect(decoded['notices'], isNotEmpty);
  });

  test('7. stop() 取消正在进行的 lore 读取', () async {
    final provider = _FakeLoreProvider();
    final started = Completer<void>();
    final gate = Completer<LoreStoryReadResult>();
    LoreCancelToken? seenToken;
    provider.onStoryRead = (request, cancelToken) {
      seenToken = cancelToken;
      started.complete();
      return gate.future;
    };
    final env = await _openEnv();
    final adapter = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          _call('c-1', 'lore_read', {
            'target': 'story',
            'storyPath': 'main/01',
          }),
        ],
      ),
      (_) async => _turn(text: '完成'),
    ]);
    final controller = env.controller(adapter, loreProvider: provider);
    addTearDown(controller.dispose);
    controller.attachSession(_readSession(env));

    final run = controller.sendUserMessage('读取剧情');
    await started.future.timeout(const Duration(seconds: 5));
    controller.stop();
    expect(seenToken?.isCancelled, isTrue);
    gate.complete(_textResult());
    await run.timeout(const Duration(seconds: 5));
    expect(controller.state, BuiltinAgentRunState.stopped);
  });

  test('8. EditorAgentBridge 活动条步骤文案映射 lore 工具', () async {
    final storage = EditorStorageFake();
    final original = sampleProject(title: '原作品');
    storage.projects[original.id] = original;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final adapter = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          _call('b-1', 'lore_search', {'query': '博士'}),
          _call('b-2', 'lore_read', {
            'target': 'story',
            'storyPath': 'main/01',
          }),
        ],
      ),
      (_) async => _turn(text: '已参考原作资料'),
    ]);
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: adapter,
      imageGenService: ImageGenService(),
      agentSessionStore: MemoryAgentSessionStore(),
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      loreProvider: _FakeLoreProvider(),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (message, {isError = false}) {},
    );
    addTearDown(bridge.dispose);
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
    expect(
      groups.any((group) => group.summary.contains('检索档案')),
      isTrue,
    );
    expect(
      groups.any((group) => group.summary.contains('读取档案')),
      isTrue,
    );
  });
}
