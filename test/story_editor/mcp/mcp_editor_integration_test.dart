import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_bridge.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/mcp/mcp.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/editor_storage_fake.dart';
import '../../helpers/memory_cache.dart';
import '../agent/agent_core_test_helpers.dart';
import '../agent/agent_ui_test_helpers.dart';
import '../shared/test_helpers.dart';

class _FakeLoreProvider implements EditorLoreProvider {
  @override
  Future<LoreSearchResult> search(
    LoreSearchRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    return LoreSearchResult(
      scope: request.scope,
      snapshot: const LoreSnapshotMeta(storyCount: 1, characterCount: 1),
      characters: const [
        LoreCharacterHit(
          personId: 'char_002_amiya',
          name: '阿米娅',
          kind: 'operator',
          appellation: 'Amiya',
          aliases: ['兔子'],
          faction: '罗德岛',
          profession: '术师',
          rarity: 5,
          forms: [],
          storyCount: 1,
          lineCount: 1,
        ),
      ],
    );
  }

  @override
  Future<LoreStoryReadResult> readStory(
    LoreStoryReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    return LoreStoryReadResult(
      storyPath: request.storyPath,
      chapter: '序章',
      title: '苏醒',
      view: request.view,
      totalLines: 1,
      startIndex: 0,
      lines: const [
        LoreStoryTextLine(
          lineIndex: 0,
          commandIndex: 0,
          line: 1,
          type: 'dialogue',
          speaker: '阿米娅',
          text: '博士，欢迎回来。',
        ),
      ],
    );
  }

  @override
  Future<LoreCharacterReadResult> readCharacter(
    LoreCharacterReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    return LoreCharacterReadResult(
      personId: request.personId,
      name: '阿米娅',
      kind: 'operator',
      appellation: 'Amiya',
      aliases: const [],
      faction: '罗德岛',
      profession: '术师',
      rarity: 5,
      forms: const [],
      storyCount: 1,
      lineCount: 1,
    );
  }
}

class _McpTestClient {
  _McpTestClient({required this.endpointUrl, required this.token});

  final String endpointUrl;
  final String token;
  final HttpClient _http = HttpClient();
  String? sessionId;
  int _nextId = 1;

  Future<Map<String, Object?>> rpc(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final request = await _http.postUrl(Uri.parse(endpointUrl));
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    request.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    if (sessionId != null) {
      request.headers.set('Mcp-Session-Id', sessionId!);
    }
    request.add(
      utf8.encode(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': _nextId++,
          'method': method,
          'params': params,
        }),
      ),
    );
    final response = await request.close();
    final returnedSession = response.headers.value('mcp-session-id');
    if (returnedSession != null && returnedSession.isNotEmpty) {
      sessionId = returnedSession;
    }
    final raw = await utf8.decoder.bind(response).join();
    expect(response.statusCode, HttpStatus.ok, reason: raw);
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    expect(decoded['error'], isNull, reason: raw);
    return decoded['result']! as Map<String, Object?>;
  }

  Future<Map<String, Object?>> initialize() => rpc('initialize', {
    'protocolVersion': kMcpProtocolVersion,
    'capabilities': const <String, Object?>{},
    'clientInfo': const {'name': 'integration-client', 'version': '1.0.0'},
  });

  Future<Map<String, Object?>> callTool(
    String name, [
    Map<String, Object?> arguments = const {},
  ]) => rpc('tools/call', {'name': name, 'arguments': arguments});

  Map<String, Object?> decodeTextPayload(Map<String, Object?> callResult) {
    final content = callResult['content']! as List<Object?>;
    final first = content.first! as Map<String, Object?>;
    return jsonDecode(first['text']! as String) as Map<String, Object?>;
  }

  void close() => _http.close(force: true);
}

Future<
  ({
    EditorStorageFake storage,
    AssetStore store,
    AiSettingsRepository aiRepo,
    EditorMcpHostController host,
    _McpTestClient client,
    EditorProject project,
    List<({EditorProject project, String summary, List<String> beats, bool isUndo})>
    appliedPatches,
  })
>
_setupMcpHarness({
  bool withLore = true,
  bool isBuiltinActive = false,
  bool authorizeProject = true,
  bool canWrite = true,
  bool allowImageReturn = true,
  void Function(String projectId)? onBeforePatchApply,
  Future<Uint8List?> Function(String key)? thumbnailLoader,
}) async {
  final project = sampleProject(title: 'MCP 集成测试作品');
  final storage = EditorStorageFake()..projects[project.id] = project;
  final store = AssetStore(cache: MemoryCache());
  final aiRepo = AiSettingsRepository(
    store: store,
    secretStore: MemoryAiSecretStore(),
  );
  await aiRepo.loadSettings();
  await aiRepo.saveMcpConfig(
    AiMcpConfig(
      enabled: false,
      port: 0,
      followFocus: true,
      allowImageReturn: allowImageReturn,
      authorizedProjects: authorizeProject
          ? {
              project.id: AiMcpProjectGrantConfig(
                projectId: project.id,
                canWrite: canWrite,
              ),
            }
          : const {},
    ),
  );
  final appliedPatches =
      <
        ({
          EditorProject project,
          String summary,
          List<String> beats,
          bool isUndo,
        })
      >[];
  final previewService = StoryPreviewService(
    renderer: FakePreviewFrameRenderer(bytes: kTinyPngBytes),
  );
  final host = EditorMcpHostController(
    storage: storage,
    store: store,
    aiSettingsRepository: aiRepo,
    agentSessionStore: MemoryAgentSessionStore(),
    loreProvider: withLore ? _FakeLoreProvider() : null,
    previewServiceOverride: previewService,
    officialThumbnailLoader: thumbnailLoader,
  );
  host.attachEditor(
    McpLiveEditorBinding(
      activeProjectId: () => project.id,
      workspaceForProject: (_) => null,
      liveProjectForProject: (id) => storage.projects[id],
      isBuiltinAgentActive: (_) => isBuiltinActive,
      activeContextForProject: (_) => const EditorActiveContext(),
      onBeforePatchApply: (id) => onBeforePatchApply?.call(id),
      onMaterializeTransient: (_) {},
      onPatchApplied: (
        projectId,
        next, {
        required summary,
        required affectedBeatRefs,
        required isUndo,
      }) {
        storage.projects[projectId] = next;
        appliedPatches.add((
          project: next,
          summary: summary,
          beats: affectedBeatRefs,
          isUndo: isUndo,
        ));
      },
      onFocusTarget: (projectId, {sceneRef, beatRef, commandRef}) async => {
        'ok': true,
        'focused': true,
        'projectId': projectId,
        'sceneRef': ?sceneRef,
        'beatRef': ?beatRef,
        'commandRef': ?commandRef,
      },
    ),
  );
  await host.setEnabled(true);
  final client = _McpTestClient(
    endpointUrl: host.endpointUrl!,
    token: host.bearerToken!,
  );
  addTearDown(() async {
    client.close();
    host.dispose();
    store.close();
  });
  return (
    storage: storage,
    store: store,
    aiRepo: aiRepo,
    host: host,
    client: client,
    project: project,
    appliedPatches: appliedPatches,
  );
}

void main() {
  group('MCP 端到端集成测试', () {
    test('tools/list 共享工具名与 Schema 与 StoryEditorToolRegistry 一致', () async {
      final env = await _setupMcpHarness(withLore: true);
      await env.client.initialize();

      final listResult = await env.client.rpc('tools/list');
      final rawTools = (listResult['tools']! as List<Object?>)
          .cast<Map<String, Object?>>();
      final toolsByName = {
        for (final tool in rawTools) tool['name']! as String: tool,
      };

      expect(toolsByName.keys, isNot(contains('image_propose')));
      expect(toolsByName.keys, isNot(contains('attachment_usage_propose')));
      expect(toolsByName.keys, isNot(contains('source_read')));
      expect(
        toolsByName.keys,
        containsAll([
          'story_status',
          'story_open',
          'story_focus',
          'story_undo',
          'story_read',
          'command_catalog',
          'asset_search',
          'asset_preview',
          'asset_import',
          'story_patch',
          'story_validate',
          'story_preview',
          'evidence_read',
          'lore_search',
          'lore_read',
        ]),
      );

      final expectedSpecs = StoryEditorToolRegistry.buildSharedToolSpecs(
        canWrite: true,
        hasLore: true,
        includeSourceRead: false,
        assetImportMode: StoryAssetImportMode.filePath,
        includeEvidenceImage: true,
      );
      for (final spec in expectedSpecs) {
        final exposed = toolsByName[spec.name];
        expect(exposed, isNotNull, reason: '缺少工具 ${spec.name}');
        expect(exposed!['description'], spec.description);
        expect(exposed['inputSchema'], spec.inputSchema);
      }
    });

    test('省略 story_open 自动绑定当前打开作品并实时回调写入', () async {
      final env = await _setupMcpHarness();
      final init = await env.client.initialize();
      expect(init['instructions'], mcpStoryEditingInstructions);

      final readCall = await env.client.callTool('story_read', {
        'view': 'outline',
      });
      expect(readCall['isError'], isNot(true));
      final readPayload = env.client.decodeTextPayload(readCall);
      final baseRevision = readPayload['revision']! as int;

      final patchCall = await env.client.callTool('story_patch', {
        'baseRevision': baseRevision,
        'operations': [
          {'op': 'set_metadata', 'title': 'MCP 已更新标题'},
        ],
      });
      expect(patchCall['isError'], isNot(true));
      final patchPayload = env.client.decodeTextPayload(patchCall);
      expect(patchPayload['applied'], isTrue);
      expect(patchPayload['revision'], baseRevision + 1);
      expect(env.appliedPatches, hasLength(1));
      expect(env.appliedPatches.single.project.title, 'MCP 已更新标题');
      expect(env.appliedPatches.single.isUndo, isFalse);
      expect(env.storage.projects[env.project.id]?.title, 'MCP 已更新标题');
    });

    test('写前脏输入推进版本后，旧 baseRevision 的 story_patch 返回 REVISION_CONFLICT', () async {
      late EditorMcpHostController hostRef;
      late EditorProject current;
      var injectedDirty = false;
      final env = await _setupMcpHarness(
        onBeforePatchApply: (_) {
          if (injectedDirty) return;
          injectedDirty = true;
          final edited = current.copyWith(title: '检查器未失焦手改');
          current = edited;
          hostRef.syncManualProject(edited);
        },
      );
      hostRef = env.host;
      current = env.project;
      await env.client.initialize();

      final readPayload = env.client.decodeTextPayload(
        await env.client.callTool('story_read', {'view': 'outline'}),
      );
      final staleRevision = readPayload['revision']! as int;

      final patchCall = await env.client.callTool('story_patch', {
        'baseRevision': staleRevision,
        'operations': [
          {'op': 'set_metadata', 'title': '外部旧版本覆盖'},
        ],
      });
      expect(patchCall['isError'], isTrue);
      final errorPayload = env.client.decodeTextPayload(patchCall);
      expect(errorPayload['code'], 'REVISION_CONFLICT');
      expect(env.appliedPatches, isEmpty);
    });

    test('内置助手运行中拒绝 MCP story_patch 并返回 WRITER_BUSY', () async {
      final env = await _setupMcpHarness(isBuiltinActive: true);
      await env.client.initialize();

      final patchCall = await env.client.callTool('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': '不应写入'},
        ],
      });
      expect(patchCall['isError'], isTrue);
      expect(env.client.decodeTextPayload(patchCall)['code'], 'WRITER_BUSY');
      expect(env.appliedPatches, isEmpty);
    });

    test('停止并接管后旧 MCP 会话再次写入被拒', () async {
      final env = await _setupMcpHarness();
      await env.client.initialize();

      final firstPatch = await env.client.callTool('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': '第一次写入'},
        ],
      });
      expect(firstPatch['isError'], isNot(true));

      final sessionId = env.client.sessionId!;
      env.host.stopAndTakeOverSession(sessionId);

      final blocked = await env.client.callTool('story_patch', {
        'baseRevision': 1,
        'operations': [
          {'op': 'set_metadata', 'title': '接管后不应写入'},
        ],
      });
      expect(blocked['isError'], isTrue);
      expect(env.client.decodeTextPayload(blocked)['code'], 'NOT_AUTHORIZED');
      expect(env.appliedPatches, hasLength(1));
    });

    test('story_undo 仅能撤回本会话最新批次，中间有手动修改时返回 REVISION_CONFLICT', () async {
      final env = await _setupMcpHarness();
      await env.client.initialize();

      final patch1 = env.client.decodeTextPayload(
        await env.client.callTool('story_patch', {
          'baseRevision': 0,
          'operations': [
            {'op': 'set_metadata', 'title': 'MCP 修改一次'},
          ],
        }),
      );
      expect(patch1['applied'], isTrue);
      final rev1 = patch1['revision']! as int;

      final undoCall = await env.client.callTool('story_undo', {
        'expectedBaseRevision': rev1,
      });
      expect(undoCall['isError'], isNot(true));
      expect(env.appliedPatches.last.isUndo, isTrue);
      expect(env.appliedPatches.last.project.title, env.project.title);

      final afterUndo = env.client.decodeTextPayload(undoCall);
      final revAfterUndo = afterUndo['revision']! as int;

      final patch2 = env.client.decodeTextPayload(
        await env.client.callTool('story_patch', {
          'baseRevision': revAfterUndo,
          'operations': [
            {'op': 'set_metadata', 'title': 'MCP 第二次修改'},
          ],
        }),
      );
      final rev2 = patch2['revision']! as int;

      // 模拟用户在编辑器内手动修改，推进版本号。
      env.host.syncManualProject(
        env.storage.projects[env.project.id]!.copyWith(title: '用户手动插入修改'),
      );

      final conflictUndo = await env.client.callTool('story_undo', {
        'expectedBaseRevision': rev2,
      });
      expect(conflictUndo['isError'], isTrue);
      expect(
        env.client.decodeTextPayload(conflictUndo)['code'],
        'REVISION_CONFLICT',
      );
    });

    test('asset_import 仅允许导入授权白名单目录内文件并可 attach_asset 落盘', () async {
      final env = await _setupMcpHarness();
      final tempDir = await Directory.systemTemp.createTemp('mcp_import_');
      final outsideDir = await Directory.systemTemp.createTemp('mcp_outside_');
      addTearDown(() async {
        await tempDir.delete(recursive: true);
        await outsideDir.delete(recursive: true);
      });
      final allowedFile = File('${tempDir.path}${Platform.pathSeparator}bg.png')
        ..writeAsBytesSync(kTinyPngBytes);
      final outsideFile = File(
        '${outsideDir.path}${Platform.pathSeparator}bad.png',
      )..writeAsBytesSync(kTinyPngBytes);

      await env.host.addImportDir(tempDir.path);
      await env.client.initialize();

      final denied = await env.client.callTool('asset_import', {
        'filePath': outsideFile.path,
      });
      expect(denied['isError'], isTrue);
      expect(env.client.decodeTextPayload(denied)['code'], 'NOT_AUTHORIZED');

      final imported = await env.client.callTool('asset_import', {
        'filePath': allowedFile.path,
      });
      expect(imported['isError'], isNot(true));
      final importedPayload = env.client.decodeTextPayload(imported);
      final assetKey = importedPayload['assetKey']! as String;
      expect(assetKey, startsWith('local_'));

      final attachCall = await env.client.callTool('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'attach_asset', 'name': 'bg.png', 'assetRef': assetKey},
        ],
      });
      expect(attachCall['isError'], isNot(true));
      expect(env.appliedPatches.last.project.assets.containsKey(assetKey), isTrue);
    });

    test('返图开关控制 asset_preview 与 story_preview 的 image content block', () async {
      final env = await _setupMcpHarness(allowImageReturn: true);
      await env.client.initialize();
      await env.client.callTool('story_open');

      final asset = EditorAsset.create(
        'preview.png',
        kTinyPngBytes,
        width: 1,
        height: 1,
      );
      final withAsset = env.project.copyWith(
        assets: {...env.project.assets, asset.key: asset},
      );
      env.storage.projects[env.project.id] = withAsset;
      env.host.syncManualProject(withAsset);

      final assetPreviewOn = await env.client.callTool('asset_preview', {
        'assetKey': asset.key,
      });
      final assetContentOn = (assetPreviewOn['content']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(assetContentOn.any((block) => block['type'] == 'image'), isTrue);

      final previewOn = await env.client.callTool('story_preview');
      final previewContentOn = (previewOn['content']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(previewContentOn.any((block) => block['type'] == 'image'), isTrue);

      await env.host.setAllowImageReturn(false);

      final assetPreviewOff = await env.client.callTool('asset_preview', {
        'assetKey': asset.key,
        'force': true,
      });
      final assetContentOff = (assetPreviewOff['content']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(assetContentOff.any((block) => block['type'] == 'image'), isFalse);

      final previewOff = await env.client.callTool('story_preview');
      final previewContentOff = (previewOff['content']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(previewContentOff.any((block) => block['type'] == 'image'), isFalse);
    });

    test('未绑定作品时可直接调用 lore_search 与 lore_read', () async {
      final env = await _setupMcpHarness(
        withLore: true,
        authorizeProject: false,
      );
      await env.client.initialize();

      final searchResult = await env.client.callTool('lore_search', {
        'query': '阿米娅',
      });
      expect(searchResult['isError'], isNot(true));
      final searchPayload = env.client.decodeTextPayload(searchResult);
      expect(searchPayload['characters'], isNotEmpty);

      final readResult = await env.client.callTool('lore_read', {
        'target': 'story',
        'storyPath': 'obt/main/level_main_00-01_beg',
      });
      expect(readResult['isError'], isNot(true));
      final readPayload = env.client.decodeTextPayload(readResult);
      expect(readPayload['lines'], isNotEmpty);
    });

    test('EditorAgentBridge 发送消息时可平滑从 MCP 接管写租约', () async {
      final project = sampleProject(title: '租约切换作品');
      final storage = EditorStorageFake()..projects[project.id] = project;
      final store = AssetStore(cache: MemoryCache());
      final aiRepo = AiSettingsRepository(
        store: store,
        secretStore: MemoryAiSecretStore(),
      );
      await aiRepo.loadSettings();
      await aiRepo.saveChatProvider(testProvider(), newApiKey: 'test-key');
      await aiRepo.saveChatConfig(
        aiRepo.current.chat.copyWith(enabled: true),
      );
      var tookOverFromMcp = false;
      final fakeModel = FakeChatModelAdapter([
        (_) async => const ChatTurnResult(
          text: '已完成检查。',
          modelId: 'demo-model',
        ),
      ]);
      final bridge = EditorAgentBridge(
        storage: storage,
        store: store,
        aiSettingsRepository: aiRepo,
        chatModelAdapter: fakeModel,
        agentSessionStore: MemoryAgentSessionStore(),
        previewService: StoryPreviewService(
          renderer: FakePreviewFrameRenderer(bytes: kTinyPngBytes),
        ),
        activeContextProvider: () => const EditorActiveContext(),
        onProjectMerged: (_) {},
        onProjectSavedAsNew: (_) {},
        onPlayWorkingCopy: (_) async {},
        onCompareBeforeAfter: (_, _) {},
        onLocateIssue: (_) {},
        onNotice: (_, {isError = false}) {},
        onTakeOverFromMcp: () {
          tookOverFromMcp = true;
        },
      );
      addTearDown(() {
        bridge.dispose();
        store.close();
      });

      await bridge.bindProject(project);
      final mcpSession = bridge.workspace!.takeover(
        ownerKind: EditorSessionOwnerKind.mcp,
        permission: const SessionPermission.readWrite(),
      );
      expect(bridge.workspace!.currentWriter?.id, mcpSession.id);

      await bridge.sendMessage('帮我检查台词节奏', const []);
      expect(tookOverFromMcp, isTrue);
      expect(
        bridge.workspace!.currentWriter?.ownerKind,
        EditorSessionOwnerKind.builtinAgent,
      );
      expect(mcpSession.writeRevoked, isTrue);
    });

    test('停止并接管后修改其他 MCP 配置不会重置 writeRevoked', () async {
      final env = await _setupMcpHarness();
      await env.client.initialize();

      final readPayload = env.client.decodeTextPayload(
        await env.client.callTool('story_read', {'view': 'outline'}),
      );
      final rev0 = readPayload['revision'] as int;

      env.host.stopAndTakeOverProject(env.project.id);
      await env.host.setAllowImageReturn(false);
      await env.host.setFollowFocus(false);

      final rejected = await env.client.callTool('story_patch', {
        'baseRevision': rev0,
        'operations': [
          {'op': 'set_metadata', 'title': '不应被绕过写入'},
        ],
      });
      expect(rejected['isError'], isTrue);
      expect(env.client.decodeTextPayload(rejected)['code'], 'NOT_AUTHORIZED');
    });

    test('切换返图开关后执行 story_read 不会破坏可写会话，随后 story_undo 仍成功', () async {
      final env = await _setupMcpHarness();
      await env.client.initialize();

      final readPayload = env.client.decodeTextPayload(
        await env.client.callTool('story_read', {'view': 'outline'}),
      );
      final rev0 = readPayload['revision'] as int;

      final patchRes = await env.client.callTool('story_patch', {
        'baseRevision': rev0,
        'operations': [
          {'op': 'set_metadata', 'title': 'MCP 已改标题'},
        ],
      });
      expect(patchRes['isError'], isNot(true));

      await env.host.setAllowImageReturn(false);
      final readAgain = await env.client.callTool('story_read', {
        'view': 'outline',
      });
      expect(readAgain['isError'], isNot(true));

      final undoRes = await env.client.callTool('story_undo', {});
      expect(undoRes['isError'], isNot(true));
      expect(env.appliedPatches.last.isUndo, isTrue);
      expect(env.appliedPatches.last.project.title, 'MCP 集成测试作品');
    });

    test('story_status 与 story_open 响应不泄露内部 leaseToken 或 workspaceSessionId', () async {
      final env = await _setupMcpHarness();
      await env.client.initialize();

      final openPayload = env.client.decodeTextPayload(
        await env.client.callTool('story_open', {'projectId': env.project.id}),
      );
      expect(openPayload.containsKey('leaseToken'), isFalse);
      expect(openPayload.containsKey('workspaceSessionId'), isFalse);

      final statusPayload = env.client.decodeTextPayload(
        await env.client.callTool('story_status', {}),
      );
      final sessionJson = statusPayload['session'] as Map<String, dynamic>;
      expect(sessionJson.containsKey('leaseToken'), isFalse);
      expect(sessionJson.containsKey('workspaceSessionId'), isFalse);
    });

    test('轮换 Bearer Token 后旧会话被立即吊销', () async {
      final env = await _setupMcpHarness();
      await env.client.initialize();
      expect(env.host.auth.activeSessions, hasLength(1));

      await env.host.rotateToken();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(env.host.auth.activeSessions, isEmpty);
    });
  });
}
