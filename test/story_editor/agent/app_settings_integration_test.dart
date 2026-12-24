import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/app/home/settings_page.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/mcp/mcp_ipc_host.dart';
import 'package:arknights_story_player/story_editor/mcp/mcp_session_auth.dart';
import 'package:arknights_story_player/story_editor/shared/agent_session_store.dart';
import 'package:arknights_story_player/story_editor/shared/editor_workspace_service.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/memory_cache.dart';
import '../shared/test_helpers.dart';

AssetStore _newStore() {
  final store = AssetStore(cache: MemoryCache());
  addTearDown(store.close);
  return store;
}

Future<AiSettingsRepository> _newRepository(AssetStore store) async {
  final repo = AiSettingsRepository(
    store: store,
    secretStore: MemoryAiSecretStore(),
  );
  await repo.loadSettings();
  return repo;
}

Widget _settingsApp({
  required bool isDesktop,
  AiSettingsRepository? aiSettingsRepository,
  ChatModelAdapter? chatModelAdapter,
  ImageGenService? imageGenService,
  McpIpcHost? mcpIpcHost,
  String? mcpExecutablePath,
}) {
  return MaterialApp(
    theme: buildAppTheme(light: false),
    home: Scaffold(
      body: SettingsPage(
        concurrency: 4,
        onConcurrencyChanged: (_) {},
        isMobile: !isDesktop,
        isDesktop: isDesktop,
        caching: false,
        onOpenDirectory: () {},
        onMoveDirectory: () {},
        onClearCache: () {},
        directoryBusy: false,
        aiSettingsRepository: aiSettingsRepository,
        chatModelAdapter: chatModelAdapter,
        imageGenService: imageGenService,
        mcpIpcHost: mcpIpcHost,
        mcpExecutablePath: mcpExecutablePath,
      ),
    ),
  );
}

void _setLargeSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 2200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _enterKey(WidgetTester tester, String key, String text) async {
  final target = find.byKey(Key(key));
  await tester.ensureVisible(target);
  await tester.enterText(
    find.descendant(of: target, matching: find.byType(EditableText)),
    text,
  );
  await tester.pump();
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  final target = find.byKey(Key(key));
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

class _FakeChatModelAdapter implements ChatModelAdapter {
  AiChatConfig? discoveredConfig;
  String? discoveredApiKey;
  AiChatConfig? probedConfig;
  String? probedApiKey;
  String? probedModelId;

  @override
  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required String apiKey,
    AiCancelToken? cancelToken,
  }) async {
    discoveredConfig = config;
    discoveredApiKey = apiKey;
    return const ModelDiscoveryResult(
      candidates: ['gpt-test', 'gpt-alt'],
      selectedModel: 'gpt-test',
      requestCount: 1,
    );
  }

  @override
  Future<CapabilityProbeResult> probeCapabilities({
    required AiChatConfig config,
    required String apiKey,
    String? modelId,
    AiCancelToken? cancelToken,
  }) async {
    probedConfig = config;
    probedApiKey = apiKey;
    probedModelId = modelId;
    return CapabilityProbeResult(
      baseUrl: config.baseUrl,
      resolvedModel: modelId ?? config.modelId,
      authOk: true,
      toolsOk: true,
      visionOk: true,
      testedAt: DateTime.utc(2026, 12, 23),
    );
  }

  @override
  Future<ChatTurnResult> sendTurn(ChatTurnRequest request) async =>
      ChatTurnResult(
        text: '',
        toolCalls: const [],
        usage: const ChatTokenUsage(),
        requestCount: 1,
        modelId: 'gpt-test',
      );
}

/// 测试环境不依赖平台 Unix socket，仅替代生命周期方法以验证设置页联动。
class _LocalMcpIpcHost extends McpIpcHost {
  _LocalMcpIpcHost({
    super.auth,
    super.workspace,
    super.socketPath,
    super.endpointFilePath,
  });

  bool _localRunning = false;

  @override
  bool get isRunning => _localRunning;

  @override
  Future<void> start() async {
    _localRunning = true;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    _localRunning = false;
    notifyListeners();
  }
}

void main() {
  test('AssetStore.clearCache 保留 AI 设置记录', () async {
    final cache = MemoryCache();
    final store = AssetStore(cache: cache);
    addTearDown(store.close);
    final repo = await _newRepository(store);
    await repo.saveChatConfig(
      const AiChatConfig(
        enabled: true,
        baseUrl: 'https://api.example.com/v1',
        modelId: 'gpt-test',
      ),
      newApiKey: 'sk-keep-secret',
    );
    final otherUri = Uri.parse('https://example.com/should-be-cleared.bin');
    cache.data[otherUri] = Uint8List.fromList([1, 2, 3]);
    // 只通过公开读写接口验证保留结果，不依赖内部缓存字段。
    expect(await store.readLocalRecord(aiSettingsRecordUri), isNotNull);
    await store.clearCache();
    expect(await store.readLocalRecord(aiSettingsRecordUri), isNotNull);
    expect(cache.data.containsKey(aiSettingsRecordUri), isTrue);
    expect(cache.data.containsKey(otherUri), isFalse);
    final reloaded = AiSettingsRepository(
      store: store,
      secretStore: MemoryAiSecretStore(),
    );
    final settings = await reloaded.loadSettings();
    expect(settings.chat.baseUrl, 'https://api.example.com/v1');
    expect(settings.chat.modelId, 'gpt-test');
  });

  testWidgets('创作设置渲染剧情助手，移动端隐藏 MCP', (tester) async {
    _setLargeSurface(tester);
    final store = _newStore();
    final repo = await _newRepository(store);

    await tester.pumpWidget(
      _settingsApp(isDesktop: true, aiSettingsRepository: repo),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('创作设置'));
    await tester.pumpAndSettle();

    expect(find.text('剧情助手'), findsOneWidget);
    expect(find.text('外部 Agent（MCP）'), findsOneWidget);

    await tester.pumpWidget(
      _settingsApp(isDesktop: false, aiSettingsRepository: repo),
    );
    await tester.pumpAndSettle();
    expect(find.text('剧情助手'), findsOneWidget);
    expect(find.text('外部 Agent（MCP）'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('测试并保存对话配置会探测并持久化能力缓存', (tester) async {
    _setLargeSurface(tester);
    final store = _newStore();
    final repo = await _newRepository(store);
    final adapter = _FakeChatModelAdapter();

    await tester.pumpWidget(
      _settingsApp(
        isDesktop: false,
        aiSettingsRepository: repo,
        chatModelAdapter: adapter,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('创作设置'));
    await tester.pumpAndSettle();

    await _enterKey(
      tester,
      'ai-settings-chat-url',
      'https://gateway.example.com/proxy/openai/v1/chat/completions/',
    );
    await _enterKey(tester, 'ai-settings-chat-model', 'gpt-test');
    await _enterKey(
      tester,
      'ai-settings-chat-api-key',
      'sk-test-secret-123456',
    );
    await _tapKey(tester, 'ai-settings-test-and-save');

    const normalizedBase = 'https://gateway.example.com/proxy/openai/v1';
    expect(adapter.discoveredConfig?.baseUrl, normalizedBase);
    expect(adapter.discoveredApiKey, 'sk-test-secret-123456');
    expect(adapter.probedConfig?.baseUrl, normalizedBase);
    expect(adapter.probedModelId, 'gpt-test');
    expect(adapter.probedApiKey, 'sk-test-secret-123456');

    final loaded = await repo.loadSettings();
    expect(loaded.chat.baseUrl, normalizedBase);
    expect(loaded.chat.modelId, 'gpt-test');
    expect(loaded.chat.capabilityCache?.authOk, isTrue);
    expect(loaded.chat.capabilityCache?.toolsOk, isTrue);
    expect(loaded.chat.capabilityCache?.visionOk, isTrue);
    expect(loaded.chat.capabilityCache?.modelId, 'gpt-test');
    expect(await repo.readChatApiKey(), 'sk-test-secret-123456');
    expect(find.textContaining('sk-test-secret-123456'), findsNothing);
    expect(find.textContaining('对话配置已保存并测试通过'), findsOneWidget);
  });

  testWidgets('生图获取模型严格隔离密钥、不无故递增 configVersion 且支持单选回填', (tester) async {
    _setLargeSurface(tester);
    final store = _newStore();
    final repo = await _newRepository(store);
    await repo.saveChatConfig(
      const AiChatConfig(
        enabled: true,
        baseUrl: 'https://chat.example.com/v1',
        modelId: 'gpt-chat',
      ),
      newApiKey: 'sk-chat-only-key',
    );
    await repo.saveImageConfig(
      const AiImageConfig(
        enabled: true,
        baseUrl: 'https://img.example.com/v1',
      ),
    );
    final seenAuth = <String?>[];
    final imageService = ImageGenService(
      clientFactory: () => MockClient((req) async {
        seenAuth.add(req.headers['Authorization']);
        expect(req.url.toString(), 'https://img.example.com/v1/models');
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 'gpt-image-1', 'display_name': 'GPT Image 1'},
              {'id': 'flux-schnell'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    await tester.pumpWidget(
      _settingsApp(
        isDesktop: false,
        aiSettingsRepository: repo,
        imageGenService: imageService,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('创作设置'));
    await tester.pumpAndSettle();

    // 未配置生图密钥时，绝不复用对话密钥。
    await _tapKey(tester, 'ai-settings-fetch-image-models');
    expect(seenAuth, isEmpty);
    expect(find.text('请先填写生图 API Key，再获取模型列表。'), findsOneWidget);

    // 填写独立生图密钥后拉取并单选回填。
    await _enterKey(
      tester,
      'ai-settings-image-api-key',
      'sk-image-only-key-999',
    );
    await _tapKey(tester, 'ai-settings-fetch-image-models');
    expect(seenAuth, ['Bearer sk-image-only-key-999']);
    expect(find.byType(AkDialog), findsOneWidget);

    final versionAfterFirstFetch = repo.current.configVersion;
    await _tapKey(tester, 'ai-image-model-picker-item-gpt-image-1');
    await _tapKey(tester, 'ai-image-model-picker-confirm');
    await tester.pumpAndSettle();
    expect(repo.current.image.modelId, 'gpt-image-1');
    expect(await repo.readImageApiKey(), 'sk-image-only-key-999');
    expect(
      find.descendant(
        of: find.byType(AkNotice),
        matching: find.textContaining('sk-image-only-key-999'),
      ),
      findsNothing,
    );

    // 清空输入框，使用已保存密钥重复拉取且配置未变更时，不无故递增 configVersion。
    final versionBeforeRefetch = repo.current.configVersion;
    await _enterKey(tester, 'ai-settings-image-api-key', '');
    await _tapKey(tester, 'ai-settings-fetch-image-models');
    expect(seenAuth, [
      'Bearer sk-image-only-key-999',
      'Bearer sk-image-only-key-999',
    ]);
    expect(repo.current.configVersion, versionBeforeRefetch);
    expect(versionAfterFirstFetch, greaterThanOrEqualTo(1));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    // 切换地址后，清空候选按钮。
    expect(
      find.byKey(const Key('ai-settings-open-image-model-picker')),
      findsOneWidget,
    );
    await _enterKey(
      tester,
      'ai-settings-image-url',
      'https://img-other.example.com/v1',
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('ai-settings-open-image-model-picker')),
      findsNothing,
    );
  });

  testWidgets('桌面端 MCP 开关、令牌刷新、会话撤销与停止接管联动宿主', (tester) async {
    _setLargeSurface(tester);
    final store = _newStore();
    final repo = await _newRepository(store);
    final tmp = Directory.systemTemp.createTempSync('ark_app_settings_mcp_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final project = sampleProject(title: '设置页 MCP 测试');
    final workspace = await EditorWorkspaceService.open(
      project: project,
      sessionStore: MemoryAgentSessionStore(),
      repository: FakeWorkspaceRepository([project]),
    );
    final host = _LocalMcpIpcHost(
      auth: McpSessionAuth(),
      workspace: workspace,
      socketPath: '${tmp.path}/arkarchive-mcp.sock',
      endpointFilePath: '${tmp.path}/arkarchive-mcp.endpoint.json',
    );
    addTearDown(() async {
      if (host.isRunning) await host.stop();
      host.dispose();
    });

    await tester.pumpWidget(
      _settingsApp(
        isDesktop: true,
        aiSettingsRepository: repo,
        mcpIpcHost: host,
        mcpExecutablePath: r'C:\fake\arkarchive-mcp.exe',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('创作设置'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(const Key('ai-settings-mcp-status')),
        matching: find.text('未启用'),
      ),
      findsOneWidget,
    );

    await _tapKey(tester, 'ai-settings-mcp-enabled');
    expect(repo.current.mcp.enabled, isTrue);
    expect(host.isRunning, isTrue);
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-settings-mcp-status')),
        matching: find.text('已启用'),
      ),
      findsOneWidget,
    );

    final oldToken = host.auth.pairingToken;
    expect(oldToken, isNotNull);
    await _tapKey(tester, 'ai-settings-mcp-refresh-token');
    final newToken = host.auth.pairingToken;
    expect(newToken, isNotNull);
    expect(newToken, isNot(oldToken));

    final client = host.auth.registerClient(clientName: '外部 Agent');
    final grant = host.auth.authorizeProject(
      McpProjectGrant(
        clientId: client.clientId,
        sourceRef: 'settings-test-source',
        projectId: workspace.projectId,
        canWrite: true,
      ),
    );
    final firstSession = host.auth.createSession(
      clientId: client.clientId,
      projectGrant: grant,
      workspaceSessionId: 'settings-test-workspace-session',
    );
    host.setSessionAllowImageReturn(firstSession.sessionId, true);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-settings-mcp-status')),
        matching: find.text('作品已授权'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(Key('mcp-session-${firstSession.sessionId}')),
      findsOneWidget,
    );

    await _tapKey(tester, 'mcp-session-image-return-${firstSession.sessionId}');
    expect(firstSession.allowImageReturn, isFalse);

    await _tapKey(tester, 'mcp-session-revoke-${firstSession.sessionId}');
    expect(firstSession.revoked, isTrue);
    expect(host.activeSessions, isEmpty);
    expect(
      find.byKey(Key('mcp-session-${firstSession.sessionId}')),
      findsNothing,
    );

    final secondGrant = host.auth.authorizeProject(
      McpProjectGrant(
        clientId: client.clientId,
        sourceRef: 'settings-test-source-2',
        projectId: workspace.projectId,
        canWrite: true,
      ),
    );
    final secondSession = host.auth.createSession(
      clientId: client.clientId,
      projectGrant: secondGrant,
      workspaceSessionId: 'settings-test-workspace-session-2',
    );
    host.setSessionAllowImageReturn(secondSession.sessionId, true);
    await tester.pumpAndSettle();
    expect(secondSession.writable, isTrue);

    await _tapKey(tester, 'mcp-session-takeover-${secondSession.sessionId}');
    expect(secondSession.writable, isFalse);
    expect(
      host.activeSessions.any((s) => s.sessionId == secondSession.sessionId),
      isTrue,
    );

    await _tapKey(tester, 'ai-settings-mcp-enabled');
    expect(repo.current.mcp.enabled, isFalse);
    expect(host.isRunning, isFalse);
    expect(tester.takeException(), isNull);
  });

  test('设置页与启动页未引入禁用 Material 交互控件', () {
    final forbidden = RegExp(
      r'\b(FilledButton|OutlinedButton|TextButton|IconButton|SwitchListTile|'
      r'CheckboxListTile|AlertDialog|showModalBottomSheet|SnackBar|ListTile|'
      r'ExpansionTile|TabBar|Slider|AppBar)\b',
    );
    for (final path in const [
      'lib/app/home/settings_page.dart',
      'lib/app/home/story_launcher.dart',
    ]) {
      final source = File(path).readAsStringSync();
      final match = forbidden.firstMatch(source);
      expect(match, isNull, reason: '$path 包含禁用控件：${match?.group(0)}');
    }
  });
}
