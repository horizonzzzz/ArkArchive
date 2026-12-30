import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/builtin_agent_controller.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_bridge.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/platform/editor_file_picker.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

import '../../helpers/editor_storage_fake.dart';
import '../shared/test_helpers.dart';

export '../shared/test_helpers.dart' show FakePreviewFrameRenderer;

const agentTestTinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGP4z8AARwzEcQCukw/x0F8jngAAAABJRU5ErkJggg==';
const agentTestChatBaseUrl = 'https://chat.example.com/v1';
const agentTestImageBaseUrl = 'https://img.example.com/v1';
const agentTestModelId = 'fake-model';

MediaCatalog testMediaCatalog() => MediaCatalog(
  variables: const {'bgm1': 'sound_beta_2/bgm/test'},
  characters: const {},
  backgroundPpu: const {},
);

EditorProject timingProject({required String delay}) => EditorProject(
  id: '0123456789abcdef0123456789abcdef',
  title: '时间检查',
  scenes: [
    EditorScene('第一幕', [
      StoryBeat('开场', [
        EditCommand('background', {'image': 'bg_room'}),
        EditCommand('dialogue', {'name': '凯尔希', 'text': '先确认状态。'}),
        EditCommand('dialogue', {'name': '', 'text': ''}),
        EditCommand('blocker', {
          'a': '0',
          'r': '0',
          'g': '0',
          'b': '0',
          'fadetime': '0.4',
          'block': 'true',
        }),
        EditCommand('delay', {'time': delay}),
        EditCommand('playmusic', {'key': r'$bgm1', 'crossfade': '0.2'}),
        EditCommand('dialogue', {'name': '阿米娅', 'text': '出发。'}),
        EditCommand('stopmusic', {'fadetime': '0.5'}),
      ]),
    ]),
  ],
  updatedAt: DateTime.utc(2026, 1, 1),
);

PreviewChecks timingPreviewChecks() => const PreviewChecks(
  startGapMs: [
    PreviewStartGapCheck(
      fromCommandIndex: 3,
      toCommandIndex: 6,
      targetMs: 500,
      toleranceMs: 100,
    ),
  ],
  dialogueCleared: [PreviewDialogueClearedCheck(commandIndex: 2)],
  musicFadeMs: [
    PreviewMusicFadeCheck(commandIndex: 7, targetMs: 500, toleranceMs: 50),
  ],
  durationRangeMs: PreviewDurationRangeCheck(minMs: 300, maxMs: 5000),
  verbatimDialogue: true,
  audioStopped: true,
);

EditorProject missingAssetProject({String delay = '0.9'}) {
  final base = timingProject(delay: delay);
  final commands = base.scenes.first.beats.first.commands
      .map(
        (command) => command.tag == 'background'
            ? EditCommand('background', {'image': 'local_missing'})
            : command,
      )
      .toList();
  return EditorProject(
    id: base.id,
    title: base.title,
    scenes: [
      EditorScene('第一幕', [StoryBeat('开场', commands)]),
    ],
    updatedAt: base.updatedAt,
  );
}

AiSettings testAiSettings({
  bool toolsOk = true,
  bool visionOk = true,
  bool imageEnabled = false,
  String imageModelId = 'img-model',
  String? imageBaseUrl,
  bool imageAllowLanHttp = false,
  Map<String, AiModelProfile> modelProfiles = const <String, AiModelProfile>{},
}) => AiSettings(
  chat: AiChatConfig(
    enabled: true,
    activeProviderId: 'default',
    providers: [
      AiChatProviderProfile(
        id: 'default',
        name: 'Default',
        baseUrl: agentTestChatBaseUrl,
        activeModelId: agentTestModelId,
        capabilityCache: ModelCapabilityCache(
          baseUrl: agentTestChatBaseUrl,
          modelId: agentTestModelId,
          authOk: true,
          toolsOk: toolsOk,
          visionOk: visionOk,
        ),
        modelProfiles: modelProfiles,
      ),
    ],
  ),
  image: AiImageConfig(
    enabled: imageEnabled,
    baseUrl: imageEnabled ? (imageBaseUrl ?? agentTestImageBaseUrl) : '',
    modelId: imageEnabled ? imageModelId : '',
    allowLanHttp: imageAllowLanHttp,
    status: imageEnabled
        ? ImageServiceStatus.configured
        : ImageServiceStatus.unconfigured,
  ),
  configVersion: 1,
);

Future<AiSettingsRepository> createTestSettingsRepository(
  AssetStore store, {
  AiChatConfig? chatConfig,
  AiImageConfig? imageConfig,
  String chatApiKey = 'chat-key',
  String? imageApiKey,
}) async {
  final repo = AiSettingsRepository(
    store: store,
    secretStore: MemoryAiSecretStore(),
  );
  await repo.loadSettings();
  await repo.saveChatConfig(
    chatConfig ??
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: agentTestChatBaseUrl,
              activeModelId: agentTestModelId,
            ),
          ],
        ),
    newApiKey: chatApiKey,
  );
  if (imageConfig != null) {
    await repo.saveImageConfig(imageConfig, newApiKey: imageApiKey);
  }
  return repo;
}

ChatTurnResult agentTurn({
  String text = '',
  List<AgentToolCall> toolCalls = const [],
  ChatTokenUsage usage = const ChatTokenUsage(),
}) => ChatTurnResult(
  text: text,
  toolCalls: toolCalls,
  usage: usage,
  requestCount: 1,
  modelId: agentTestModelId,
);

AgentToolCall agentCall(String id, String name, Map<String, Object?> args) =>
    AgentToolCall(id: id, name: name, arguments: args);

ChatTurnResult patchDelayTurn(int baseRevision, String id, String time) =>
    agentTurn(
      toolCalls: [
        agentCall(id, 'story_patch', {
          'baseRevision': baseRevision,
          'operations': [
            {
              'op': 'update_args',
              'commandRef': 'c5',
              'args': {'time': time},
            },
          ],
        }),
      ],
    );

class FakeChatModelAdapter implements ChatModelAdapter {
  FakeChatModelAdapter(
    this.handlers, {
    this.onRequest,
    this.authOk = true,
    this.toolsOk = true,
    this.visionOk = false,
    this.repeatLast = false,
  });

  final List<Future<ChatTurnResult> Function(ChatTurnRequest)> handlers;
  final void Function(ChatTurnRequest request)? onRequest;
  final bool authOk;
  final bool toolsOk;
  final bool visionOk;
  final bool repeatLast;
  final List<ChatTurnRequest> requests = [];
  int callCount = 0;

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
    authOk: authOk,
    toolsOk: toolsOk,
    visionOk: visionOk,
    testedAt: DateTime.utc(2026, 1, 1),
  );

  @override
  Future<ChatTurnResult> sendTurn(ChatTurnRequest request) {
    requests.add(request);
    onRequest?.call(request);
    final index = callCount++;
    if (index >= handlers.length) {
      if (!repeatLast || handlers.isEmpty) {
        fail('意外的模型调用 #$index，手写响应已耗尽');
      }
      return handlers.last(request);
    }
    return handlers[index](request);
  }
}

class AgentTestEnv {
  AgentTestEnv({
    required this.store,
    required this.workspace,
    required this.renderer,
    required this.previewService,
    required this.imageGenService,
  });

  final MemoryAgentSessionStore store;
  final EditorWorkspaceService workspace;
  final FakePreviewFrameRenderer renderer;
  final StoryPreviewService previewService;
  final ImageGenService imageGenService;
  int Function() httpCalls = () => 0;

  EditorSession writeSession() => workspace.openSession(
    ownerKind: EditorSessionOwnerKind.builtinAgent,
    permission: const SessionPermission.readWrite(),
  );

  EditorSession readSession() => workspace.openSession(
    ownerKind: EditorSessionOwnerKind.builtinAgent,
    permission: const SessionPermission.readOnly(),
  );

  Future<String> seedConversation(
    List<Map<String, Object?>> messages, {
    String conversationId = 'conv_seed_1',
    String title = '种子对话',
    DateTime? updatedAt,
    int lastProjectRevision = 0,
  }) async {
    final time = updatedAt ?? DateTime.utc(2026, 1, 1);
    final summary = AgentConversationSummary(
      id: conversationId,
      title: title,
      createdAt: time,
      updatedAt: time,
      messageCount: messages.length,
      lastProjectRevision: lastProjectRevision,
    );
    await store.writeConversation(
      workspace.projectId,
      AgentConversationData(
        conversationId: conversationId,
        summary: summary,
        messages: List<Map<String, Object?>>.from(messages),
      ),
    );
    await workspace.upsertConversationSummary(summary, setActive: true);
    return conversationId;
  }

  BuiltinAgentController controller(
    ChatModelAdapter adapter, {
    AiSettings? settings,
    BuiltinAgentBudget budget = const BuiltinAgentBudget(),
    Future<String?> Function()? chatApiKeyProvider,
    Future<String?> Function()? imageApiKeyProvider,
    EditorActiveContext? Function()? activeContextProvider,
    Future<Uint8List?> Function(String assetKey)? assetThumbnailLoader,
    Duration Function(int attempt)? retryDelay,
    void Function(PatchOutcome, String, String)? onPatchCommitted,
    Future<void> Function()? onBeforeFirstWriteInSession,
    FutureOr<void> Function()? onBeforePatchApply,
    void Function(String, BuiltinAgentTurnSummary)? onTurnCompleted,
    PreviewChecks? previewChecks,
    EditorLoreProvider? loreProvider,
    AgentSessionStore? sessionStore,
  }) => BuiltinAgentController(
    workspace: workspace,
    previewService: previewService,
    imageGenService: imageGenService,
    sessionStore: sessionStore ?? store,
    modelAdapter: adapter,
    settingsProvider: () => settings ?? testAiSettings(),
    chatApiKeyProvider: chatApiKeyProvider ?? () async => 'chat-key',
    imageApiKeyProvider: imageApiKeyProvider ?? () async => 'image-key',
    activeContextProvider: activeContextProvider,
    assetThumbnailLoader: assetThumbnailLoader,
    budget: budget,
    retryDelay: retryDelay,
    onPatchCommitted: onPatchCommitted,
    onBeforeFirstWriteInSession: onBeforeFirstWriteInSession,
    onBeforePatchApply: onBeforePatchApply,
    onTurnCompleted: onTurnCompleted,
    previewChecksProvider: (_) => previewChecks ?? timingPreviewChecks(),
    loreProvider: loreProvider,
  );
}

Future<AgentTestEnv> openAgentTestEnv({
  String delay = '0.1',
  EditorProject? project,
  EditorMaterialIndex? materialIndex,
  MediaCatalog? catalog,
  ImageGenService? imageGenService,
  PreviewFrameRenderer? frameRenderer,
  MemoryAgentSessionStore? store,
}) async {
  final sessionStore = store ?? MemoryAgentSessionStore();
  final workspace = await EditorWorkspaceService.open(
    project: project ?? timingProject(delay: delay),
    sessionStore: sessionStore,
    materialIndex: materialIndex,
    catalog: catalog,
  );
  final renderer = FakePreviewFrameRenderer(uniqueBytes: true);
  final previewService = StoryPreviewService(
    renderer: frameRenderer ?? renderer,
    catalog: testMediaCatalog(),
  );
  var httpCalls = 0;
  final service =
      imageGenService ??
      ImageGenService(
        clientFactory: () => MockClient((request) async {
          httpCalls++;
          return http.Response('{}', 500);
        }),
      );
  final env = AgentTestEnv(
    store: sessionStore,
    workspace: workspace,
    renderer: renderer,
    previewService: previewService,
    imageGenService: service,
  );
  env.httpCalls = () => httpCalls;
  return env;
}

List<AgentChatMessage> agentToolMessages(BuiltinAgentController controller) =>
    controller.messages
        .where((message) => message.role == AgentMessageRole.tool)
        .toList();

List<Map<String, Object?>> decodedAgentToolMessages(
  BuiltinAgentController controller,
) =>
    agentToolMessages(controller)
        .map((m) => jsonDecode(m.text) as Map<String, Object?>)
        .toList();

EditorAgentBridge createTestAgentBridge({
  required EditorStorageFake storage,
  required AssetStore store,
  required ChatModelAdapter chatModelAdapter,
  AiSettingsRepository? aiSettingsRepository,
  ImageGenService? imageGenService,
  AgentSessionStore? agentSessionStore,
  StoryPreviewService? previewService,
  EditorPreviewResources? previewResources,
  EditorLoreProvider? loreProvider,
  EditorActiveContext Function()? activeContextProvider,
  void Function(EditorProject project)? onProjectMerged,
  void Function(EditorProject project)? onProjectSavedAsNew,
  Future<void> Function(EditorProject workingCopy)? onPlayWorkingCopy,
  void Function(EditorProject original, EditorProject workingCopy)?
  onCompareBeforeAfter,
  void Function(List<String> issues)? onLocateIssue,
  void Function(String message, {bool isError})? onNotice,
  Future<EditorMaterialIndex> Function()? materialIndexProvider,
  Future<MediaCatalog> Function()? catalogProvider,
  Future<PickAgentAttachmentsResult> Function({int maxCount})? attachmentPicker,
  void Function(
    EditorProject next, {
    required String turnId,
    required String summary,
    required List<String> affectedBeatRefs,
  })?
  onLivePatchApplied,
  FutureOr<void> Function()? onBeforePatchApply,
  void Function(String turnId)? onUndoTurnRequested,
  void Function(EditorProject restored)? onSnapshotRestored,
  void Function(List<String> beatRefs)? onLocateBeatRefs,
  VoidCallback? onTurnFinished,
  VoidCallback? onOpenAiSettings,
}) {
  final bridge = EditorAgentBridge(
    storage: storage,
    store: store,
    aiSettingsRepository: aiSettingsRepository,
    chatModelAdapter: chatModelAdapter,
    imageGenService:
        imageGenService ??
        ImageGenService(
          clientFactory: () =>
              MockClient((_) async => http.Response('{}', 500)),
        ),
    agentSessionStore: agentSessionStore ?? MemoryAgentSessionStore(),
    previewService:
        previewService ??
        (previewResources == null
            ? StoryPreviewService(
                renderer: FakePreviewFrameRenderer(),
                catalog: testMediaCatalog(),
              )
            : null),
    previewResources: previewResources,
    loreProvider: loreProvider,
    activeContextProvider:
        activeContextProvider ?? () => const EditorActiveContext(),
    onProjectMerged: onProjectMerged ?? (_) {},
    onProjectSavedAsNew: onProjectSavedAsNew ?? (_) {},
    onPlayWorkingCopy: onPlayWorkingCopy ?? (_) async {},
    onCompareBeforeAfter: onCompareBeforeAfter ?? (_, _) {},
    onLocateIssue: onLocateIssue ?? (_) {},
    onNotice: onNotice ?? (_, {isError = false}) {},
    materialIndexProvider:
        materialIndexProvider ?? () async => EditorMaterialIndex(),
    catalogProvider: catalogProvider ?? () async => testMediaCatalog(),
    attachmentPicker: attachmentPicker,
    onLivePatchApplied: onLivePatchApplied,
    onBeforePatchApply: onBeforePatchApply,
    onUndoTurnRequested: onUndoTurnRequested,
    onSnapshotRestored: onSnapshotRestored,
    onLocateBeatRefs: onLocateBeatRefs,
    onTurnFinished: onTurnFinished,
    onOpenAiSettings: onOpenAiSettings,
  );
  addTearDown(bridge.dispose);
  return bridge;
}

ImageGenService mockImageGenSuccessService({
  void Function()? onRequest,
  List<String>? requestBodies,
}) => ImageGenService(
  clientFactory: () => MockClient((request) async {
    onRequest?.call();
    requestBodies?.add(request.body);
    return http.Response(
      jsonEncode({
        'data': [
          {'b64_json': agentTestTinyPngBase64},
        ],
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  }),
);

ImageGenService mockImageGenErrorService({
  int statusCode = 400,
  String code = 'bad_request',
  String message = 'rejected',
  void Function()? onRequest,
  List<String>? requestBodies,
}) => ImageGenService(
  clientFactory: () => MockClient((request) async {
    onRequest?.call();
    requestBodies?.add(request.body);
    return http.Response(
      jsonEncode({
        'error': {'code': code, 'message': message},
      }),
      statusCode,
      headers: {'content-type': 'application/json'},
    );
  }),
);

class RetryDownloadServer {
  RetryDownloadServer({
    required this.server,
    required this.pngBytes,
    this.retryGate,
  });

  final HttpServer server;
  final Uint8List pngBytes;
  final Completer<void>? retryGate;
  final Completer<void> retryStarted = Completer<void>();
  int generationCalls = 0;
  int downloadCalls = 0;

  String get baseUrl => 'http://127.0.0.1:${server.port}/v1';
  String get fileUrl => 'http://127.0.0.1:${server.port}/files/out.png';
}

Future<RetryDownloadServer> startRetryDownloadServer({
  Completer<void>? retryGate,
  Uint8List? pngBytes,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final bytes =
      pngBytes ??
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
  final result = RetryDownloadServer(
    server: server,
    pngBytes: bytes,
    retryGate: retryGate,
  );
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    await request.drain<void>();
    if (request.uri.path.endsWith('/images/generations')) {
      result.generationCalls++;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'data': [
            {'url': result.fileUrl},
          ],
        }),
      );
      await request.response.close();
      return;
    }
    if (request.uri.path == '/files/out.png') {
      result.downloadCalls++;
      if (result.downloadCalls == 1) {
        request.response.statusCode = 502;
        request.response.write('temporary error');
      } else {
        if (result.retryGate != null && !result.retryStarted.isCompleted) {
          result.retryStarted.complete();
        }
        if (result.retryGate != null) {
          await result.retryGate!.future;
        }
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add(bytes);
      }
      await request.response.close();
      return;
    }
    request.response.statusCode = 404;
    await request.response.close();
  });
  return result;
}

/// 供素材预览测试构造指定像素尺寸的 PNG。
Uint8List solidPngBytes(int width, int height) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(120, 150, 180));
  return Uint8List.fromList(img.encodePng(image));
}
