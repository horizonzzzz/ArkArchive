import 'dart:async';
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

class _McpTestClient {
  _McpTestClient({required this.endpointUrl});

  final String endpointUrl;
  final HttpClient _http = HttpClient();
  String? sessionId;
  int _nextId = 1;

  Future<Map<String, Object?>> rpcRaw(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final request = await _http.postUrl(Uri.parse(endpointUrl));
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
    return jsonDecode(raw) as Map<String, Object?>;
  }

  Future<Map<String, Object?>> rpc(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final decoded = await rpcRaw(method, params);
    expect(decoded['error'], isNull, reason: jsonEncode(decoded));
    return decoded['result']! as Map<String, Object?>;
  }

  Future<Map<String, Object?>> initialize() => rpc('initialize', {
    'protocolVersion': kMcpProtocolVersion,
    'capabilities': const <String, Object?>{},
    'clientInfo': const {'name': 'integration-client', 'version': '1.0.0'},
  });

  Future<Map<String, Object?>> callToolRaw(
    String name, [
    Map<String, Object?> arguments = const {},
  ]) => rpcRaw('tools/call', {'name': name, 'arguments': arguments});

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
    EditorWorkspaceService? workspace,
    List<
      ({EditorProject project, String summary, List<String> beats, bool isUndo})
    >
    appliedPatches,
  })
>
_setupMcpHarness({
  bool withLore = true,
  bool isBuiltinActive = false,
  bool Function(String projectId)? builtinActive,
  McpAuthManager? auth,
  bool authorizeProject = true,
  String? Function()? activeProjectId,
  FutureOr<void> Function(String projectId)? onBeforePatchApply,
  Future<void> Function(EditorProject project)? beforeSave,
  AgentSessionStore? agentSessionStore,
  EditorProject? Function(String projectId)? liveProjectForProject,
  bool useSharedWorkspace = false,
  Future<Uint8List?> Function(String key)? thumbnailLoader,
}) async {
  final project = sampleProject(title: 'MCP 集成测试作品');
  final storage = EditorStorageFake(beforeSave: beforeSave)
    ..projects[project.id] = project;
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
      authorizedProjectIds: authorizeProject ? {project.id} : const <String>{},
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
  final sessionStore = agentSessionStore ?? MemoryAgentSessionStore();
  EditorWorkspaceService? sharedWorkspace;
  if (useSharedWorkspace) {
    sharedWorkspace = await EditorWorkspaceService.open(
      project: project,
      sessionStore: sessionStore,
      repository: EditorStorageWorkspaceRepository(storage),
    );
  }
  final host = EditorMcpHostController(
    storage: storage,
    store: store,
    aiSettingsRepository: aiRepo,
    agentSessionStore: sessionStore,
    loreProvider: withLore ? _FakeLoreProvider() : null,
    previewServiceOverride: previewService,
    officialThumbnailLoader: thumbnailLoader,
    auth: auth,
  );
  host.attachEditor(
    McpLiveEditorBinding(
      activeProjectId: activeProjectId ?? () => project.id,
      workspaceForProject: sharedWorkspace == null
          ? (_) => null
          : (_) => sharedWorkspace,
      liveProjectForProject:
          liveProjectForProject ?? (id) => storage.projects[id],
      isBuiltinAgentActive: builtinActive ?? (_) => isBuiltinActive,
      activeContextForProject: (_) => const EditorActiveContext(),
      onBeforePatchApply: (id) => onBeforePatchApply?.call(id),
      onMaterializeTransient: (_) {},
      onPatchApplied:
          (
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
  final client = _McpTestClient(endpointUrl: host.endpointUrl!);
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
    workspace: sharedWorkspace,
    appliedPatches: appliedPatches,
  );
}

class _GatedSessionStore extends MemoryAgentSessionStore {
  final Completer<void> gate = Completer<void>();
  final Completer<void> readEntered = Completer<void>();
  bool _gated = false;

  void release() {
    if (!gate.isCompleted) gate.complete();
  }

  @override
  Future<AgentProjectSessionData> read(String projectId) async {
    if (!_gated) {
      _gated = true;
      if (!readEntered.isCompleted) readEntered.complete();
      await gate.future;
    }
    return super.read(projectId);
  }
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
          'story_edit_session',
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
        final tool = exposed!;
        expect(tool['inputSchema'], spec.inputSchema);
        if (spec.name == 'story_patch' || spec.name == 'asset_import') {
          expect(tool['description'], startsWith(spec.description));
          expect(
            tool['description'],
            contains('story_edit_session(action="begin")'),
          );
          expect(tool['description'], contains('EDIT_INTERRUPTED'));
        } else {
          expect(tool['description'], spec.description);
        }
      }
    });

    test('省略 story_open 自动绑定当前打开作品并实时回调写入', () async {
      final env = await _setupMcpHarness();
      final init = await env.client.initialize();
      expect(init['instructions'], mcpServerEditingInstructions);
      expect(
        init['instructions'],
        contains('story_edit_session(action="begin")'),
      );
      expect(
        init['instructions'],
        contains('story_edit_session(action="end")'),
      );
      expect(init['instructions'], contains('EDIT_INTERRUPTED'));

      final readCall = await env.client.callTool('story_read', {
        'view': 'outline',
      });
      expect(readCall['isError'], isNot(true));
      final readPayload = env.client.decodeTextPayload(readCall);
      final baseRevision = readPayload['revision']! as int;

      final begun = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(begun['active'], isTrue);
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

    test(
      '写前脏输入推进版本后，旧 baseRevision 的 story_patch 返回 REVISION_CONFLICT',
      () async {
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
        await env.client.callTool('story_edit_session', {'action': 'begin'});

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
      },
    );

    test('内置助手运行中拒绝 begin 并返回 WRITER_BUSY，接管后恢复', () async {
      var builtin = true;
      final env = await _setupMcpHarness(builtinActive: (_) => builtin);
      await env.client.initialize();

      final beginCall = await env.client.callTool('story_edit_session', {
        'action': 'begin',
      });
      expect(beginCall['isError'], isTrue);
      final beginError = env.client.decodeTextPayload(beginCall);
      expect(beginError['code'], 'WRITER_BUSY');
      expect(beginError['retryable'], isTrue);
      expect(env.appliedPatches, isEmpty);

      builtin = false;
      final started = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(started['active'], isTrue);

      builtin = true;
      env.host.stopAndTakeOverProject(env.project.id);
      final interrupted = await env.client.callTool('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': '不应写入'},
        ],
      });
      expect(interrupted['isError'], isTrue);
      expect(
        env.client.decodeTextPayload(interrupted)['code'],
        'EDIT_INTERRUPTED',
      );
      expect(env.host.auth.isAuthorized(env.project.id), isTrue);
      expect(env.appliedPatches, isEmpty);

      builtin = false;
      final restarted = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(restarted['active'], isTrue);
      expect(restarted['editId'], isNot(started['editId']));
      final patchCall = await env.client.callTool('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': '内置助手结束后写入'},
        ],
      });
      expect(patchCall['isError'], isNot(true));
      expect(env.appliedPatches, hasLength(1));
    });
    test('停止并接管只打断编辑回合、释放租约，重新 begin 后恢复写入', () async {
      final env = await _setupMcpHarness(useSharedWorkspace: true);
      final workspace = env.workspace!;
      await env.client.initialize();

      final begun = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(begun['active'], isTrue);
      expect(workspace.currentWriter?.ownerKind, EditorSessionOwnerKind.mcp);

      final firstPatch = await env.client.callTool('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': '第一次写入'},
        ],
      });
      expect(firstPatch['isError'], isNot(true));
      expect(env.appliedPatches, hasLength(1));

      final sessionId = env.client.sessionId!;
      env.host.stopAndTakeOverSession(sessionId);
      expect(workspace.currentWriter?.ownerKind, EditorSessionOwnerKind.manual);
      expect(env.host.auth.activeEditForProject(env.project.id), isNull);

      final blocked = await env.client.callTool('story_patch', {
        'baseRevision': 1,
        'operations': [
          {'op': 'set_metadata', 'title': '接管后不应写入'},
        ],
      });
      expect(blocked['isError'], isTrue);
      final blockedError = env.client.decodeTextPayload(blocked);
      expect(blockedError['code'], 'EDIT_INTERRUPTED');
      expect(blockedError['retryable'], isFalse);
      final endBlocked = await env.client.callTool('story_edit_session', {
        'action': 'end',
      });
      expect(endBlocked['isError'], isTrue);
      expect(
        env.client.decodeTextPayload(endBlocked)['code'],
        'EDIT_INTERRUPTED',
      );

      final restarted = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(restarted['active'], isTrue);
      expect(restarted['editId'], isNot(begun['editId']));
      expect(workspace.currentWriter?.ownerKind, EditorSessionOwnerKind.mcp);

      final allowed = await env.client.callTool('story_patch', {
        'baseRevision': 1,
        'operations': [
          {'op': 'set_metadata', 'title': '重新开始后写入'},
        ],
      });
      expect(allowed['isError'], isNot(true));
      expect(env.appliedPatches, hasLength(2));
    });
    test('story_undo 仅能撤回本会话最新批次，中间有手动修改时返回 REVISION_CONFLICT', () async {
      final env = await _setupMcpHarness();
      await env.client.initialize();
      await env.client.callTool('story_edit_session', {'action': 'begin'});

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
      await env.client.callTool('story_edit_session', {'action': 'begin'});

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
      expect(
        env.appliedPatches.last.project.assets.containsKey(assetKey),
        isTrue,
      );
    });

    test('连续及跨客户端重复调用 asset_preview 与 lore_search 均不会去重（#29）', () async {
      final env = await _setupMcpHarness();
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

      for (var i = 0; i < 2; i++) {
        final preview = await env.client.callTool('asset_preview', {
          'assetKey': asset.key,
        });
        expect(preview['isError'], isNot(true));
        final content = (preview['content']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(content.any((block) => block['type'] == 'image'), isTrue);
      }

      for (var i = 0; i < 2; i++) {
        final search = await env.client.callTool('lore_search', {
          'query': '阿米娅',
        });
        expect(search['isError'], isNot(true));
        final payload = env.client.decodeTextPayload(search);
        expect(payload['characters'], isNotEmpty);
      }

      final otherClient = _McpTestClient(endpointUrl: env.host.endpointUrl!);
      addTearDown(otherClient.close);
      await otherClient.initialize();
      final otherSearch = await otherClient.callTool('lore_search', {
        'query': '阿米娅',
      });
      expect(otherSearch['isError'], isNot(true));
      expect(
        otherClient.decodeTextPayload(otherSearch)['characters'],
        isNotEmpty,
      );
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
      await aiRepo.saveChatConfig(aiRepo.current.chat.copyWith(enabled: true));
      var tookOverFromMcp = false;
      final fakeModel = FakeChatModelAdapter([
        (_) async =>
            const ChatTurnResult(text: '已完成检查。', modelId: 'demo-model'),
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

    test('停止并接管后修改其他 MCP 配置不会绕过或恢复被打断的编辑回合', () async {
      final env = await _setupMcpHarness();
      await env.client.initialize();
      final begun = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(begun['active'], isTrue);

      final readPayload = env.client.decodeTextPayload(
        await env.client.callTool('story_read', {'view': 'outline'}),
      );
      final rev0 = readPayload['revision'] as int;

      env.host.stopAndTakeOverProject(env.project.id);
      await env.host.authorizeProject('other-project', title: '其他作品');

      final rejected = await env.client.callTool('story_patch', {
        'baseRevision': rev0,
        'operations': [
          {'op': 'set_metadata', 'title': '不应被绕过写入'},
        ],
      });
      expect(rejected['isError'], isTrue);
      expect(
        env.client.decodeTextPayload(rejected)['code'],
        'EDIT_INTERRUPTED',
      );
      expect(env.host.auth.isAuthorized(env.project.id), isTrue);
      expect(env.appliedPatches, isEmpty);

      final restarted = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(restarted['active'], isTrue);
      expect(restarted['editId'], isNot(begun['editId']));
      final allowed = await env.client.callTool('story_patch', {
        'baseRevision': rev0,
        'operations': [
          {'op': 'set_metadata', 'title': '重新同意后写入'},
        ],
      });
      expect(allowed['isError'], isNot(true));
      expect(env.appliedPatches, hasLength(1));
    });

    test('修改导入目录后执行 story_read 不会破坏可写会话，随后 story_undo 仍成功', () async {
      final env = await _setupMcpHarness();
      await env.client.initialize();
      await env.client.callTool('story_edit_session', {'action': 'begin'});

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

      await env.host.addImportDir(Directory.systemTemp.path);
      final readAgain = await env.client.callTool('story_read', {
        'view': 'outline',
      });
      expect(readAgain['isError'], isNot(true));

      final undoRes = await env.client.callTool('story_undo', {});
      expect(undoRes['isError'], isNot(true));
      expect(env.appliedPatches.last.isUndo, isTrue);
      expect(env.appliedPatches.last.project.title, 'MCP 集成测试作品');
    });

    test(
      'story_status 与 story_open 响应不泄露内部 leaseToken 或 workspaceSessionId',
      () async {
        final env = await _setupMcpHarness();
        await env.client.initialize();

        final openPayload = env.client.decodeTextPayload(
          await env.client.callTool('story_open', {
            'projectId': env.project.id,
          }),
        );
        expect(openPayload.containsKey('leaseToken'), isFalse);
        expect(openPayload.containsKey('workspaceSessionId'), isFalse);

        final statusPayload = env.client.decodeTextPayload(
          await env.client.callTool('story_status', {}),
        );
        expect(statusPayload.containsKey('writeRevoked'), isFalse);
        final sessionJson = statusPayload['session'] as Map<String, dynamic>;
        expect(sessionJson.containsKey('leaseToken'), isFalse);
        expect(sessionJson.containsKey('workspaceSessionId'), isFalse);
        expect(sessionJson.containsKey('writeRevoked'), isFalse);
        expect(statusPayload['isEditing'], isFalse);
        expect(statusPayload['activeEdit'], isNull);
      },
    );

    test('并发修改 MCP 配置保持原子性不丢失更新（#25）', () async {
      final env = await _setupMcpHarness(authorizeProject: false);
      await Future.wait([
        env.host.authorizeProject('p1', title: '作品一'),
        env.host.authorizeProject('p2', title: '作品二'),
        env.host.revokeProject('p1'),
        env.host.addImportDir('/tmp/mcp-a'),
        env.host.addImportDir('/tmp/mcp-b'),
      ]);
      final saved = env.aiRepo.current.mcp;
      expect(saved.authorizedProjectIds, contains('p2'));
      expect(saved.authorizedProjectIds, isNot(contains('p1')));
      expect(
        saved.allowedImportDirs,
        containsAll(<String>['/tmp/mcp-a', '/tmp/mcp-b']),
      );
    });

    test('删除前中止 MCP 在途写入并阻止作品复活（#26）', () async {
      final patchEntered = Completer<void>();
      final releasePatch = Completer<void>();
      final env = await _setupMcpHarness(
        activeProjectId: () => null,
        onBeforePatchApply: (_) async {
          if (!patchEntered.isCompleted) patchEntered.complete();
          await releasePatch.future;
        },
      );
      await env.client.initialize();
      await env.client.callTool('story_open', {'projectId': env.project.id});
      await env.client.callTool('story_edit_session', {'action': 'begin'});

      final pendingPatch = env.client.callToolRaw('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': '删除前在途写入'},
        ],
      });
      await patchEntered.future.timeout(const Duration(seconds: 5));

      await env.host.prepareForProjectDeletion(env.project.id);
      releasePatch.complete();
      final raw = await pendingPatch.timeout(const Duration(seconds: 5));
      expect(raw['error'], isNotNull);
      expect((raw['error']! as Map)['code'], -32800);

      await env.storage.save(
        env.storage.projects[env.project.id]!.copyWith(
          deletedAt: DateTime.now(),
        ),
      );
      await env.host.handleProjectDeleted(env.project.id);
      final after = env.storage.projects[env.project.id];
      expect(after?.deletedAt, isNotNull);
      expect(after?.title, env.project.title);
      expect(env.appliedPatches, isEmpty);
      expect(
        env.aiRepo.current.mcp.authorizedProjectIds,
        isNot(contains(env.project.id)),
      );
      expect(env.host.auth.isAuthorized(env.project.id), isFalse);
    });

    test('后台补丁落盘与删除竞态时等待写停且不覆盖 deletedAt（#26）', () async {
      final patchSaveStarted = Completer<void>();
      final releasePatchSave = Completer<void>();
      final env = await _setupMcpHarness(
        activeProjectId: () => null,
        beforeSave: (project) async {
          if (project.title == '后台补丁' && !patchSaveStarted.isCompleted) {
            patchSaveStarted.complete();
            await releasePatchSave.future;
          }
        },
      );
      await env.client.initialize();
      await env.client.callTool('story_open', {'projectId': env.project.id});
      await env.client.callTool('story_edit_session', {'action': 'begin'});
      final patchCall = env.client.callToolRaw('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': '后台补丁'},
        ],
      });
      await patchSaveStarted.future.timeout(const Duration(seconds: 5));

      var prepareCompleted = false;
      final prepareFuture = env.host
          .prepareForProjectDeletion(env.project.id)
          .then((_) => prepareCompleted = true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(prepareCompleted, isFalse);

      releasePatchSave.complete();
      await prepareFuture;
      await patchCall;
      expect(prepareCompleted, isTrue);

      final beforeDelete = env.storage.projects[env.project.id]!;
      await env.storage.save(beforeDelete.copyWith(deletedAt: DateTime.now()));
      final after = env.storage.projects[env.project.id];
      expect(after?.deletedAt, isNotNull);
      expect(after?.title, '后台补丁');
      expect(env.appliedPatches, isEmpty);
    });

    test('owned 工作区异步打开期间的手改会被对账并保护版本（#27）', () async {
      final sessionStore = _GatedSessionStore();
      final env = await _setupMcpHarness(agentSessionStore: sessionStore);
      await env.client.initialize();

      final readFuture = env.client.callTool('story_read', {'view': 'outline'});
      await sessionStore.readEntered.future.timeout(const Duration(seconds: 5));
      final updated = env.project.copyWith(
        scenes: [
          env.project.scenes.first.copyWith(title: '窗口期手改场景'),
          ...env.project.scenes.skip(1),
        ],
      );
      env.host.syncManualProject(updated);
      sessionStore.release();

      final readPayload = env.client.decodeTextPayload(await readFuture);
      expect(readPayload['revision'], 1);
      final items = (readPayload['items']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(items.first['title'], '窗口期手改场景');

      await env.client.callTool('story_edit_session', {'action': 'begin'});

      final stalePatch = await env.client.callTool('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': '旧基线不应写入'},
        ],
      });
      expect(stalePatch['isError'], isTrue);
      expect(
        env.client.decodeTextPayload(stalePatch)['code'],
        'REVISION_CONFLICT',
      );
    });

    test('备份恢复中止在途写入、作废旧租约并校验代际（#28）', () async {
      final patchEntered = Completer<void>();
      final releasePatch = Completer<void>();
      final env = await _setupMcpHarness(
        onBeforePatchApply: (_) async {
          if (!patchEntered.isCompleted) patchEntered.complete();
          await releasePatch.future;
        },
      );
      await env.client.initialize();
      await env.client.callTool('story_open', {'projectId': env.project.id});
      await env.client.callTool('story_edit_session', {'action': 'begin'});
      final session = env.host.auth.activeSessions.single;
      expect(session.leaseToken, isNotNull);

      final pendingPatch = env.client.callToolRaw('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': '恢复前旧数据'},
        ],
      });
      await patchEntered.future.timeout(const Duration(seconds: 5));

      await env.host.prepareForExternalReload();
      expect(session.workspaceSessionId, isNull);
      expect(env.host.auth.activeEditForProject(env.project.id), isNull);
      expect(session.leaseToken, isNull);
      releasePatch.complete();
      final raw = await pendingPatch.timeout(const Duration(seconds: 5));
      expect(raw['error'], isNotNull);
      expect((raw['error']! as Map)['code'], -32800);
      expect((raw['error']! as Map)['message'], 'projects reloaded');
      expect(env.appliedPatches, isEmpty);

      await env.storage.save(env.project.copyWith(title: '备份恢复后的作品'));
      env.host.handleExternalProjectsReloaded();

      final readAfter = await env.client.callTool('story_read', {
        'view': 'outline',
      });
      expect(readAfter['isError'], isNot(true));
      expect(env.storage.projects[env.project.id]?.title, '备份恢复后的作品');
      expect(env.appliedPatches, isEmpty);
    });

    test('MCP 与编辑器共享同一工作区及版本真源（共享工作区集成）', () async {
      final env = await _setupMcpHarness(useSharedWorkspace: true);
      final workspace = env.workspace!;
      await env.client.initialize();
      final open = env.client.decodeTextPayload(
        await env.client.callTool('story_open', {'projectId': env.project.id}),
      );
      expect(open['revision'], 0);

      final begun = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(begun['active'], isTrue);

      final patch = await env.client.callTool('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': 'MCP 修改共享工作区'},
        ],
      });
      expect(patch['isError'], isNot(true));
      expect(workspace.revision, 1);
      expect(workspace.project.title, 'MCP 修改共享工作区');
      expect(env.storage.projects[env.project.id]?.title, 'MCP 修改共享工作区');

      final manual = workspace.project.copyWith(title: '编辑器手动修改');
      workspace.syncExternalProject(manual, bumpRevision: true);
      env.host.syncManualProject(manual);
      expect(workspace.revision, 2);

      final stale = await env.client.callTool('story_patch', {
        'baseRevision': 1,
        'operations': [
          {'op': 'set_metadata', 'title': '旧版本覆盖'},
        ],
      });
      expect(stale['isError'], isTrue);
      expect(env.client.decodeTextPayload(stale)['code'], 'REVISION_CONFLICT');
      expect(workspace.project.title, '编辑器手动修改');
    });
    test('显式编辑回合完整闭环覆盖写入、导入、撤销与结束后拒绝', () async {
      final env = await _setupMcpHarness();
      final tempDir = await Directory.systemTemp.createTemp('mcp_edit_cycle_');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final file = File('${tempDir.path}${Platform.pathSeparator}bg.png')
        ..writeAsBytesSync(kTinyPngBytes);
      await env.host.addImportDir(tempDir.path);
      await env.client.initialize();

      final read = env.client.decodeTextPayload(
        await env.client.callTool('story_read', {'view': 'outline'}),
      );
      expect(read['revision'], 0);
      final withoutEdit = await env.client.callTool('story_patch', {
        'baseRevision': 0,
        'operations': [
          {'op': 'set_metadata', 'title': '未开启'},
        ],
      });
      expect(withoutEdit['isError'], isTrue);
      expect(
        env.client.decodeTextPayload(withoutEdit)['code'],
        'EDIT_SESSION_REQUIRED',
      );

      final begun = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(begun['active'], isTrue);
      expect(
        env.host.hasActiveWritableSessionForProject(env.project.id),
        isTrue,
      );
      expect(
        env.host.activeSessionsForProject(env.project.id).single.canWrite,
        isTrue,
      );

      final patched = env.client.decodeTextPayload(
        await env.client.callTool('story_patch', {
          'baseRevision': 0,
          'operations': [
            {'op': 'set_metadata', 'title': '闭环修改'},
          ],
        }),
      );
      expect(patched['applied'], isTrue);
      final rev1 = patched['revision']! as int;

      final undone = env.client.decodeTextPayload(
        await env.client.callTool('story_undo', {'expectedBaseRevision': rev1}),
      );
      expect(undone['applied'], isTrue);
      expect(env.appliedPatches.last.isUndo, isTrue);

      final imported = env.client.decodeTextPayload(
        await env.client.callTool('asset_import', {'filePath': file.path}),
      );
      expect(imported['ok'], isTrue);
      expect(imported['assetKey'], startsWith('local_'));

      final ended = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'end'}),
      );
      expect(ended['ended'], isTrue);
      expect(ended['writeCount'], 3);
      expect(
        env.host.hasActiveWritableSessionForProject(env.project.id),
        isFalse,
      );

      for (final call in <MapEntry<String, Map<String, Object?>>>[
        MapEntry('story_patch', {
          'baseRevision': 0,
          'operations': [
            {'op': 'set_metadata', 'title': '结束后不应写入'},
          ],
        }),
        MapEntry('asset_import', {'filePath': file.path}),
        MapEntry('story_undo', {'expectedBaseRevision': 0}),
      ]) {
        final result = await env.client.callTool(call.key, call.value);
        expect(result['isError'], isTrue, reason: call.key);
        expect(
          env.client.decodeTextPayload(result)['code'],
          'EDIT_SESSION_REQUIRED',
          reason: call.key,
        );
      }
      expect(env.appliedPatches, hasLength(2));
    });

    test('多 MCP 会话并发互斥，end 或超时后让出编辑回合', () async {
      var now = DateTime(2026, 1, 1, 12);
      final auth = McpAuthManager(clock: () => now);
      final env = await _setupMcpHarness(auth: auth, useSharedWorkspace: true);
      final workspace = env.workspace!;
      await env.client.initialize();
      final second = _McpTestClient(endpointUrl: env.host.endpointUrl!);
      addTearDown(second.close);
      await second.initialize();

      final beganA = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': env.project.id,
        }),
      );
      expect(beganA['active'], isTrue);
      expect(workspace.currentWriter?.ownerKind, EditorSessionOwnerKind.mcp);

      final busy = await second.callTool('story_edit_session', {
        'action': 'begin',
        'projectId': env.project.id,
      });
      expect(busy['isError'], isTrue);
      final busyError = second.decodeTextPayload(busy);
      expect(busyError['code'], 'WRITER_BUSY');
      expect(busyError['retryable'], isTrue);

      final endedA = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'end'}),
      );
      expect(endedA['ended'], isTrue);
      expect(workspace.currentWriter?.ownerKind, EditorSessionOwnerKind.manual);

      final beganB = second.decodeTextPayload(
        await second.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': env.project.id,
        }),
      );
      expect(beganB['active'], isTrue);
      expect(beganB['editId'], isNot(beganA['editId']));
      expect(workspace.currentWriter?.ownerKind, EditorSessionOwnerKind.mcp);

      now = now.add(const Duration(minutes: 5));
      final timedOut = await second.callTool('story_patch', {
        'projectId': env.project.id,
      });
      expect(timedOut['isError'], isTrue);
      final timeoutError = second.decodeTextPayload(timedOut);
      expect(timeoutError['code'], 'EDIT_SESSION_TIMEOUT');
      expect(timeoutError['message'], contains('空闲超时'));
      expect(workspace.currentWriter?.ownerKind, EditorSessionOwnerKind.manual);
      expect(
        env.host.hasActiveWritableSessionForProject(env.project.id),
        isFalse,
      );

      final beganAAgain = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': env.project.id,
        }),
      );
      expect(beganAAgain['active'], isTrue);
      final busyAgain = await second.callTool('story_edit_session', {
        'action': 'begin',
        'projectId': env.project.id,
      });
      expect(second.decodeTextPayload(busyAgain)['code'], 'WRITER_BUSY');
    });

    test('空闲超时后活跃态消失，重新 begin 返回超时恢复原因', () async {
      var now = DateTime(2026, 1, 1, 12);
      final auth = McpAuthManager(clock: () => now);
      final env = await _setupMcpHarness(auth: auth, useSharedWorkspace: true);
      final workspace = env.workspace!;
      await env.client.initialize();
      final firstBegin = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(firstBegin['active'], isTrue);
      expect(firstBegin['idleTimeoutSeconds'], 300);
      expect(
        env.host.hasActiveWritableSessionForProject(env.project.id),
        isTrue,
      );
      expect(env.host.activeSessionViews.single.canWrite, isTrue);
      expect(
        env.host
            .buildProjectEntries([env.project])
            .single
            .hasActiveWriterSession,
        isTrue,
      );

      now = now.add(const Duration(minutes: 5));
      expect(
        env.host.hasActiveWritableSessionForProject(env.project.id),
        isFalse,
      );
      expect(env.host.activeSessionViews.single.canWrite, isFalse);
      expect(
        env.host
            .buildProjectEntries([env.project])
            .single
            .hasActiveWriterSession,
        isFalse,
      );

      final expiredWrite = await env.client.callTool('story_patch', {
        'projectId': env.project.id,
      });
      expect(expiredWrite['isError'], isTrue);
      final expiredError = env.client.decodeTextPayload(expiredWrite);
      expect(expiredError['code'], 'EDIT_SESSION_TIMEOUT');
      expect(expiredError['message'], contains('空闲超时'));
      expect(workspace.currentWriter?.ownerKind, EditorSessionOwnerKind.manual);

      final restarted = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(restarted['active'], isTrue);
      expect(restarted['editId'], isNot(firstBegin['editId']));
      expect(restarted['reason'], 'restarted_after_timeout');
      expect(
        env.host.hasActiveWritableSessionForProject(env.project.id),
        isTrue,
      );
      expect(workspace.currentWriter?.ownerKind, EditorSessionOwnerKind.mcp);
    });

    test('撤销授权、吊销会话、切换作品与外部重载均清理编辑回合', () async {
      final env = await _setupMcpHarness();
      await env.client.initialize();
      final p2 = env.project.copyWith(id: 'b' * 32, title: '第二作品');
      env.storage.projects[p2.id] = p2;
      await env.host.authorizeProject(p2.id, title: p2.title);

      final firstBegin = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': env.project.id,
        }),
      );
      expect(firstBegin['active'], isTrue);

      await env.client.callTool('story_open', {'projectId': p2.id});
      expect(env.host.auth.activeEditForProject(env.project.id), isNull);
      expect(
        env.host.auth.session(env.client.sessionId!)!.boundProjectId,
        p2.id,
      );

      final secondBegin = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {'action': 'begin'}),
      );
      expect(secondBegin['active'], isTrue);
      expect(env.host.auth.activeEditForProject(p2.id), isNotNull);
      await env.host.revokeProject(p2.id);
      expect(env.host.auth.activeEditForProject(p2.id), isNull);
      expect(env.host.hasActiveWritableSessionForProject(p2.id), isFalse);
      expect(env.host.auth.isAuthorized(p2.id), isFalse);

      await env.client.callTool('story_edit_session', {
        'action': 'begin',
        'projectId': env.project.id,
      });
      expect(env.host.auth.activeEditForProject(env.project.id), isNotNull);
      final sessionId = env.client.sessionId!;
      env.host.revokeSession(sessionId);
      expect(env.host.auth.session(sessionId)!.revoked, isTrue);
      expect(env.host.auth.activeEditForProject(env.project.id), isNull);

      final other = _McpTestClient(endpointUrl: env.host.endpointUrl!);
      addTearDown(other.close);
      await other.initialize();
      final otherBegin = other.decodeTextPayload(
        await other.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': env.project.id,
        }),
      );
      expect(otherBegin['active'], isTrue);
      await env.host.prepareForExternalReload();
      expect(env.host.auth.activeEditForProject(env.project.id), isNull);
      final otherSession = env.host.auth.session(other.sessionId!)!;
      expect(otherSession.workspaceSessionId, isNull);
      expect(otherSession.leaseToken, isNull);
    });

    test('begin 传入 reason 会同步到会话视图，且其他会话只读不刷新当前编辑者超时', () async {
      var now = DateTime(2026, 6, 1, 10, 0, 0);
      final env = await _setupMcpHarness(auth: McpAuthManager(clock: () => now));
      await env.client.initialize();

      final begin = env.client.decodeTextPayload(
        await env.client.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': env.project.id,
          'reason': '润色第一幕对白',
        }),
      );
      expect(begin['active'], isTrue);
      expect(begin['editReason'], '润色第一幕对白');
      final activeView = env.host.activeSessionsForProject(env.project.id).single;
      expect(activeView.isEditing, isTrue);
      expect(activeView.editReason, '润色第一幕对白');

      // 另一客户端在 4 分钟时只读查询，不应延长原编辑者的空闲超时。
      final observer = _McpTestClient(endpointUrl: env.host.endpointUrl!);
      addTearDown(observer.close);
      await observer.initialize();
      now = now.add(const Duration(minutes: 4));
      await observer.callTool('story_open', {'projectId': env.project.id});
      await observer.callTool('story_status', {});

      // 再过 1 分钟（距原编辑者上次活动满 5 分钟），原编辑回合应已超时。
      now = now.add(const Duration(minutes: 1));
      expect(
        env.host.hasActiveEditingSessionForProject(env.project.id),
        isFalse,
      );
      final views = env.host.activeSessionsForProject(env.project.id);
      final editorView = views.firstWhere(
        (view) => view.sessionId == env.client.sessionId,
      );
      expect(editorView.isEditing, isFalse);
      expect(editorView.editReason, isEmpty);
    });
  });
}
