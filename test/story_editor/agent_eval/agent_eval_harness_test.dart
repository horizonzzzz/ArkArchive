import 'dart:convert';
import 'dart:io';

import 'package:arknights_story_player/story_editor/agent/agent_chat_panel.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

import '../agent/agent_core_test_helpers.dart';
import '../../helpers/memory_cache.dart';
import 'eval_config.dart';
import 'eval_fixtures.dart';
import 'eval_recording_adapter.dart';
import 'eval_runner.dart';
import 'eval_scenarios.dart';

FakeChatModelAdapter _scriptedAdapter(
  Future<ChatTurnResult> Function(int index, ChatTurnRequest request) handler,
) {
  var index = 0;
  return FakeChatModelAdapter([
    (request) => handler(index++, request),
  ], repeatLast: true);
}

ChatTurnResult _turn({
  String text = '',
  List<AgentToolCall> toolCalls = const <AgentToolCall>[],
  ChatTokenUsage usage = const ChatTokenUsage(
    promptTokens: 100,
    completionTokens: 40,
    totalTokens: 140,
  ),
}) => ChatTurnResult(
  text: text,
  toolCalls: toolCalls,
  usage: usage,
  requestCount: 1,
  modelId: 'fake-eval-model',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_eval_harness_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('评测跑道自测', () {
    test('配置解析：JSON 与环境变量覆盖及密钥脱敏', () async {
      final cfgFile = File('${tempDir.path}${Platform.pathSeparator}cfg.json');
      await cfgFile.writeAsString(
        jsonEncode({
          'chat': {
            'baseUrl': 'https://file.example.com/v1',
            'apiKey': 'file-chat-secret-1234',
            'modelId': 'file-model',
            'supportsVision': false,
            'contextWindowTokens': 128000,
          },
          'image': {
            'mode': 'disabled',
            'baseUrl': 'https://file-img.example.com/v1',
            'apiKey': 'sk-fileImageSecret9999',
            'modelId': 'img-v1',
          },
          'maxModelRequestsPerTurn': 12,
          'cases': ['text_original_multiturn'],
        }),
      );

      final loaded = AgentEvalConfig.load(
        configPath: cfgFile.path,
        environment: const {
          'AGENT_EVAL_CHAT_BASE_URL': 'https://env.example.com/v1',
          'AGENT_EVAL_CHAT_API_KEY': 'env-super-secret-xyz',
          'AGENT_EVAL_SUPPORTS_VISION': 'true',
          'AGENT_EVAL_IMAGE_MODE': 'mock',
          'AGENT_EVAL_CASE_TIMEOUT_SECONDS': '0',
          'AGENT_EVAL_CASES': 'adapt_existing_story,image_gen_creation',
        },
      );

      expect(loaded.chatBaseUrl, 'https://env.example.com/v1');
      expect(loaded.chatApiKey, 'env-super-secret-xyz');
      expect(loaded.chatModelId, 'file-model');
      expect(loaded.supportsVision, isTrue);
      expect(loaded.contextWindowTokens, 128000);
      expect(loaded.imageMode, EvalImageMode.mock);
      expect(loaded.maxModelRequestsPerTurn, 12);
      expect(loaded.caseTimeoutSeconds, 0);
      expect(loaded.cases, ['adapt_existing_story', 'image_gen_creation']);

      final raw =
          'key=env-super-secret-xyz header=Bearer abcd1234.efg other=sk-abcdef1234567890';
      final redacted = redactEvalSecrets(raw, loaded.secrets);
      expect(redacted, isNot(contains('env-super-secret-xyz')));
      expect(redacted, isNot(contains('abcd1234.efg')));
      expect(redacted, isNot(contains('sk-abcdef1234567890')));
      expect(redacted, contains('Bearer ***'));
      expect(redacted, contains('***'));

      final summaryJson = jsonEncode(loaded.toSafeSummaryJson());
      expect(summaryJson, isNot(contains('env-super-secret-xyz')));
      expect(summaryJson, isNot(contains('sk-fileImageSecret9999')));
    });

    test('漫画分镜与夹具生成：校验 PNG 魔数、尺寸与非空', () async {
      final textBytes = buildTextStorySeedBytes();
      final text = utf8.decode(textBytes);
      expect(text.length, greaterThan(300));
      expect(text, contains('阿米娅'));
      expect(text, contains('凯尔希'));

      final comicBytes = await buildComicStoryboardPng();
      expect(detectImageMimeType(comicBytes), 'image/png');
      final decodedComic = img.decodePng(comicBytes);
      expect(decodedComic, isNotNull);
      expect(decodedComic!.width, 960);
      expect(decodedComic.height, 540);

      final upgradeBytes = await buildAttachmentUpgradePng();
      expect(detectImageMimeType(upgradeBytes), 'image/png');
      final decodedUpgrade = img.decodePng(upgradeBytes);
      expect(decodedUpgrade, isNotNull);
      expect(decodedUpgrade!.width, 640);
      expect(decodedUpgrade.height, 360);

      final existing = buildExistingStoryProject();
      final compiled = existing.compile();
      expect(compiled.script.commands, isNotEmpty);
      expect(existing.scenes.length, 2);

      final mockPng = buildMockGeneratedPng(width: 640, height: 360, seed: 7);
      expect(detectImageMimeType(mockPng), 'image/png');
      final decodedMock = img.decodePng(mockPng);
      expect(decodedMock, isNotNull);
      expect(decodedMock!.width, 640);
      expect(decodedMock.height, 360);
    });

    test('异常检测器：重复工具调用、未配对 tool_call_id 与图片误用 source_read', () {
      final repeatedReq = EvalModelRequestRecord(
        seq: 1,
        turnIndex: 1,
        turnRequestIndex: 1,
        startedAt: DateTime.utc(2026),
        endedAt: DateTime.utc(2026),
        durationMs: 10,
        modelId: 'm',
        inputMessageCount: 1,
        inputImageCount: 1,
        inputImageLabels: const ['comic.png'],
        toolNames: const ['story_read', 'source_read'],
        responseText: '',
        toolCalls: [
          AgentToolCall(
            id: 'c1',
            name: 'story_read',
            arguments: {'view': 'outline', 'a': 1},
          ),
          AgentToolCall(
            id: 'c2',
            name: 'story_read',
            arguments: {'a': 1, 'view': 'outline'},
          ),
          AgentToolCall(
            id: 'c3',
            name: 'story_read',
            arguments: {'view': 'outline', 'a': 1},
          ),
          AgentToolCall(
            id: 'c4',
            name: 'source_read',
            arguments: {'attachmentRef': 'att-img'},
          ),
        ],
      );

      final messages = <AgentChatMessage>[
        AgentChatMessage.assistant(
          '',
          toolCalls: [AgentToolCall(id: 'unpaired-id', name: 'story_read')],
        ),
      ];

      final anomalies = detectEvalAnomalies(
        modelRequests: [repeatedReq],
        messages: messages,
        allAttachments: [
          EvalAttachmentSpec(
            id: 'att-img',
            fileName: 'comic.png',
            mimeType: 'image/png',
            bytes: Uint8List.fromList([1, 2, 3]),
          ),
        ],
        compileOk: false,
        validationOk: false,
        hasWritePatch: true,
        hasValidPreviewAfterWrite: false,
        budgetExceeded: true,
        timedOut: true,
        stuckConfirmation: true,
        uncaughtError: false,
      );

      expect(
        anomalies,
        containsAll(<String>[
          'REPEATED_IDENTICAL_TOOL_CALL',
          'UNPAIRED_TOOL_CALL_ID',
          'SOURCE_READ_ON_IMAGE_ATTACHMENT',
          'COMPILE_FAILED',
          'VALIDATION_ERRORS',
          'NO_PREVIEW_AFTER_WRITE',
          'BUDGET_EXCEEDED',
          'TIMED_OUT',
          'STUCK_CONFIRMATION',
        ]),
      );
    });

    test('预算熔断护栏：超 maxModelRequestsPerTurn 立即终止并标记 BUDGET_EXCEEDED', () async {
      final config = AgentEvalConfig(
        chatBaseUrl: 'https://chat.example.com/v1',
        chatApiKey: 'sk-secret-budget-key-99999',
        chatModelId: 'fake-model',
        imageMode: EvalImageMode.disabled,
        maxModelRequestsPerTurn: 2,
        maxModelRequestsPerCase: 10,
        outputDir: tempDir.path,
        enableOfficialAssetDownload: false,
      );

      final scenario = EvalScenario(
        id: 'budget_case',
        title: '预算熔断测试',
        description: '持续返回工具调用触发单轮硬预算熔断',
        initialProject: buildEmptyStoryProject(
          id: 'e7a10000000000000000000000000901',
          title: '预算作品',
        ),
        turns: const [EvalTurn(prompt: '请不停读取大纲')],
      );

      final runner = AgentEvalRunner(
        config: config,
        runId: 'run_budget',
        assetStoreFactory: (_) => AssetStore(cache: MemoryCache()),
        chatModelAdapterFactory: (_) => _scriptedAdapter(
          (index, _) async => _turn(
            toolCalls: [
              AgentToolCall(
                id: 'loop-$index',
                name: 'story_read',
                arguments: {'view': 'outline', 'cursor': index},
              ),
            ],
          ),
        ),
      );

      final batch = await runner.runBatch([scenario]);
      final result = batch.results.single;
      expect(result.status, EvalCaseStatus.failed);
      expect(result.metrics.anomalies, contains('BUDGET_EXCEEDED'));
      expect(result.metrics.modelRequestCount, 2);

      final traceText = await File(
        '${result.outputDir}${Platform.pathSeparator}trace.json',
      ).readAsString();
      expect(traceText, isNot(contains('sk-secret-budget-key-99999')));
    });

    test(
      'Mock 生图端到端：image_propose → 自动确认 → 生成合法 PNG → 自动采用 → 写入作品并落盘',
      () async {
        final config = AgentEvalConfig(
          chatBaseUrl: 'https://chat.example.com/v1',
          chatApiKey: 'sk-secret-image-key-88888',
          chatModelId: 'fake-model',
          imageMode: EvalImageMode.mock,
          outputDir: tempDir.path,
          enableOfficialAssetDownload: false,
        );

        final framePng = buildMockGeneratedPng(
          width: 320,
          height: 180,
          seed: 42,
        );
        String? adoptedAssetKey;
        final recordedMockRequests = <EvalMockImageGenRecord>[];

        final scenario = EvalScenario(
          id: 'mock_image_e2e',
          title: 'Mock 生图闭环',
          description: '验证自动确认生图、采用并写入分镜与产物脱敏落盘',
          requiresImageGen: true,
          initialProject: buildEmptyStoryProject(
            id: 'e7a10000000000000000000000000902',
            title: '生图闭环作品',
          ),
          turns: const [EvalTurn(prompt: '生成一张遗迹核心 CG 并放入开场分镜')],
        );

        final runner = AgentEvalRunner(
          config: config,
          runId: 'run_mock_img',
          assetStoreFactory: (_) => AssetStore(cache: MemoryCache()),
          previewServiceFactory: (_, _, _) => StoryPreviewService(
            renderer: FakePreviewFrameRenderer(bytes: framePng),
          ),
          imageGenServiceFactory: (_, records) => ImageGenService(
            clientFactory: () => _TrackingMockClient(
              inner: EvalMockImageGenClient(records: records),
              onRecord: () {
                recordedMockRequests
                  ..clear()
                  ..addAll(records);
              },
            ),
          ),
          chatModelAdapterFactory: (_) =>
              _scriptedAdapter((index, request) async {
                // 第 0 次：发起 image_propose
                if (index == 0) {
                  return _turn(
                    toolCalls: [
                      AgentToolCall(
                        id: 'img-prop-1',
                        name: 'image_propose',
                        arguments: {
                          'targetBeatRef': 'b1',
                          'usage': 'cg',
                          'prompt': 'sci-fi relic core glowing in blue light',
                          'size': '1024x1024',
                        },
                      ),
                    ],
                  );
                }
                // 第 1 次：生图确认后不会提前唤醒模型，采用后直接从系统通知里解析 local_* 键并写 story_patch
                if (index == 1) {
                  for (final msg in request.messages.reversed) {
                    final match = RegExp(r'local_[a-f0-9]{64}')
                        .firstMatch(msg.text);
                    if (match != null) {
                      adoptedAssetKey = match.group(0);
                      break;
                    }
                  }
                  expect(adoptedAssetKey, isNotNull);
                  return _turn(
                    toolCalls: [
                      AgentToolCall(
                        id: 'patch-cg-1',
                        name: 'story_patch',
                        arguments: {
                          'baseRevision': 1,
                          'operations': [
                            {
                              'op': 'insert_commands',
                              'beatRef': 'b1',
                              'commands': [
                                {
                                  'tag': 'image',
                                  'args': {
                                    'image': adoptedAssetKey!,
                                    'screenadapt': 'coverall',
                                  },
                                },
                                {
                                  'tag': 'dialogue',
                                  'args': {'name': '阿米娅', 'text': '核心正在发光。'},
                                },
                              ],
                            },
                          ],
                        },
                      ),
                    ],
                  );
                }
                // 第 2 次：交付
                return _turn(text: '已把生成 CG 写入开场分镜，请查看 f001。');
              }),
        );

        final batch = await runner.runBatch([scenario]);
        final result = batch.results.single;
        expect(result.metrics.compileOk, isTrue);
        expect(result.metrics.customAssetCount, 1);
        expect(result.metrics.patchCount, greaterThanOrEqualTo(2));
        expect(recordedMockRequests, hasLength(1));
        expect(recordedMockRequests.single.mode, 'generations');
        expect(result.metrics.previewFrameCount, greaterThan(0));

        // 校验所有产物存在且不含明文密钥
        final caseDir = Directory(result.outputDir);
        expect(
          await File('${caseDir.path}${Platform.pathSeparator}trace.json')
              .exists(),
          isTrue,
        );
        expect(
          await File('${caseDir.path}${Platform.pathSeparator}final_story.txt')
              .exists(),
          isTrue,
        );
        expect(
          await File('${caseDir.path}${Platform.pathSeparator}project.json')
              .exists(),
          isTrue,
        );
        expect(
          await Directory('${caseDir.path}${Platform.pathSeparator}frames')
              .exists(),
          isTrue,
        );
        expect(await File(batch.summaryMarkdownPath).exists(), isTrue);
        expect(await File(batch.summaryJsonPath).exists(), isTrue);

        final summaryMd = await File(batch.summaryMarkdownPath).readAsString();
        final summaryJson = await File(batch.summaryJsonPath).readAsString();
        final traceJson = await File(
          '${caseDir.path}${Platform.pathSeparator}trace.json',
        ).readAsString();
        for (final text in [summaryMd, summaryJson, traceJson]) {
          expect(text, isNot(contains('sk-secret-image-key-88888')));
        }

        // 导出的 project.json 应能被 App 直接反序列化
        final projectBytes = await File(
          '${caseDir.path}${Platform.pathSeparator}project.json',
        ).readAsBytes();
        final decodedProject = EditorProject.decode(projectBytes);
        expect(decodedProject.assets, hasLength(1));
        expect(decodedProject.compile().source, contains(adoptedAssetKey!));

        // trace.json 中应记录自动确认和自动采用事件
        final traceData = jsonDecode(traceJson) as Map<String, dynamic>;
        final confirmEvents = traceData['confirmEvents'] as List<dynamic>;
        expect(
          confirmEvents.map((e) => (e as Map)['action']).toList(),
          containsAll(['confirm', 'adopt']),
        );
      },
    );

    test('附件用途升级：attachment_usage_propose → 自动接受 → 导入并写入作品', () async {
      final config = AgentEvalConfig(
        chatBaseUrl: 'https://chat.example.com/v1',
        chatApiKey: 'sk-secret-upgrade-77777',
        chatModelId: 'fake-model',
        imageMode: EvalImageMode.disabled,
        outputDir: tempDir.path,
        enableOfficialAssetDownload: false,
      );
      final upgradePng = await buildAttachmentUpgradePng(
        width: 320,
        height: 180,
      );
      String? importedAssetKey;

      final scenario = EvalScenario(
        id: 'upgrade_e2e',
        title: '附件用途升级闭环',
        description: '验证自动接受附件用途升级并导入作品',
        initialProject: buildEmptyStoryProject(
          id: 'e7a10000000000000000000000000903',
          title: '升级作品',
        ),
        turns: [
          EvalTurn(
            prompt: '把附件作为开场 CG 插入第一镜',
            attachments: [
              EvalAttachmentSpec(
                id: 'att-upgrade-test',
                fileName: 'custom_cg.png',
                mimeType: 'image/png',
                bytes: upgradePng,
                usages: const {AttachmentUsage.understandingReference},
                assetCategory: AgentAssetCategory.scene,
              ),
            ],
          ),
        ],
      );

      final runner = AgentEvalRunner(
        config: config,
        runId: 'run_upgrade',
        assetStoreFactory: (_) => AssetStore(cache: MemoryCache()),
        chatModelAdapterFactory: (_) => _scriptedAdapter((
          index,
          request,
        ) async {
          if (index == 0) {
            return _turn(
              toolCalls: [
                AgentToolCall(
                  id: 'upg-1',
                  name: 'attachment_usage_propose',
                  arguments: {
                    'attachmentRef': 'att-upgrade-test',
                    'targetBeatRef': 'b1',
                    'assetCategory': 'scene',
                    'reason': '用户要求作为开场 CG 插入第一镜',
                  },
                ),
              ],
            );
          }
          if (index == 1) {
            return _turn(
              toolCalls: [
                AgentToolCall(
                  id: 'imp-1',
                  name: 'asset_import',
                  arguments: {'attachmentRef': 'att-upgrade-test'},
                ),
              ],
            );
          }
          if (index == 2) {
            for (final msg in request.messages.reversed) {
              if (msg.role == AgentMessageRole.tool &&
                  msg.toolName == 'asset_import') {
                final decoded = jsonDecode(msg.text) as Map<String, dynamic>;
                importedAssetKey = decoded['assetKey'] as String?;
                break;
              }
            }
            expect(importedAssetKey, isNotNull);
            return _turn(
              toolCalls: [
                AgentToolCall(
                  id: 'patch-upg-1',
                  name: 'story_patch',
                  arguments: {
                    'baseRevision': 0,
                    'operations': [
                      {
                        'op': 'attach_asset',
                        'assetRef': importedAssetKey!,
                        'name': 'custom_cg.png',
                        'type': 'cg',
                      },
                      {
                        'op': 'insert_commands',
                        'beatRef': 'b1',
                        'commands': [
                          {
                            'tag': 'image',
                            'args': {'image': importedAssetKey!},
                          },
                        ],
                      },
                    ],
                  },
                ),
              ],
            );
          }
          return _turn(text: '已完成附件用途升级、导入并插入开场 CG。');
        }),
      );

      final batch = await runner.runBatch([scenario]);
      final result = batch.results.single;
      expect(result.metrics.compileOk, isTrue);
      expect(result.metrics.customAssetCount, 1);
      expect(result.metrics.patchCount, 1);

      final traceJson = await File(
        '${result.outputDir}${Platform.pathSeparator}trace.json',
      ).readAsString();
      expect(traceJson, isNot(contains('sk-secret-upgrade-77777')));
      final traceData = jsonDecode(traceJson) as Map<String, dynamic>;
      final confirmEvents = traceData['confirmEvents'] as List<dynamic>;
      expect(
        confirmEvents.map((e) => (e as Map)['action']).toList(),
        contains('accept'),
      );
    });

    test('isToolErrorMessage：成功响应不因嵌套字段误判为工具报错', () {
      expect(
        AgentEvalRunner.isToolErrorMessage(
          jsonEncode({
            'ok': true,
            'revision': 2,
            'preview': {'note': 'contains "ok":false inside summary'},
          }),
        ),
        isFalse,
      );
      expect(
        AgentEvalRunner.isToolErrorMessage(
          jsonEncode({'ok': true, 'error': 'non-fatal'}),
        ),
        isFalse,
      );
      expect(
        AgentEvalRunner.isToolErrorMessage(
          jsonEncode({
            'success': true,
            'nested': {'ok': false},
          }),
        ),
        isFalse,
      );
      expect(
        AgentEvalRunner.isToolErrorMessage(
          jsonEncode({'error': null, 'revision': 1}),
        ),
        isFalse,
      );
      expect(
        AgentEvalRunner.isToolErrorMessage(
          jsonEncode({'error': '  ', 'revision': 1}),
        ),
        isFalse,
      );
      expect(
        AgentEvalRunner.isToolErrorMessage(
          jsonEncode({'ok': false, 'error': 'INVALID_OPERATION'}),
        ),
        isTrue,
      );
      expect(
        AgentEvalRunner.isToolErrorMessage(jsonEncode({'success': false})),
        isTrue,
      );
      expect(
        AgentEvalRunner.isToolErrorMessage(
          jsonEncode({'error': 'MISSING_ASSET'}),
        ),
        isTrue,
      );
      expect(
        AgentEvalRunner.isToolErrorMessage('not json {"ok":false}'),
        isTrue,
      );
    });

    test('resolveOfficialAsset：支持官方背景、CG 回退与立绘主图拉取', () async {
      final pngBytes = buildMockGeneratedPng(width: 16, height: 16, seed: 3);
      final requestedPaths = <String>[];
      final catalogJson = jsonEncode({
        'variables': const <String, String>{},
        'backgroundPpu': const {'bg_cave_2': 100},
        'characters': const {
          'char_002_amiya': {
            'size': {'x': 1, 'y': 1},
            'pos': {'x': 0, 'y': 0},
            'array': [
              {'image': 'char/amiya_0', 'body': 0, 'index': 0, 'alias': ''},
            ],
          },
        },
      });
      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient((request) async {
          requestedPaths.add(request.url.path);
          if (request.url.path.contains('bg_cave_2') ||
              request.url.path.contains('amiya_0')) {
            return http.Response.bytes(pngBytes, 200);
          }
          if (request.url.path.contains('cg_only') &&
              request.url.path.contains('images')) {
            return http.Response.bytes(pngBytes, 200);
          }
          return http.Response('not found', 404);
        }),
      );
      final previewResources = EditorPreviewResources(
        store,
        bundle: _FakeCatalogBundle(catalogJson),
      );
      try {
        final bg = await AgentEvalRunner.resolveOfficialAsset(
          'bg_cave_2',
          store,
          previewResources,
        );
        expect(bg, isNotNull);
        expect(detectImageMimeType(bg!), 'image/png');

        final charArt = await AgentEvalRunner.resolveOfficialAsset(
          'char_002_amiya',
          store,
          previewResources,
        );
        expect(charArt, isNotNull);
        expect(detectImageMimeType(charArt!), 'image/png');

        final missing = await AgentEvalRunner.resolveOfficialAsset(
          'nonexistent_asset_xyz',
          store,
          previewResources,
        );
        expect(missing, isNull);
        expect(requestedPaths, isNotEmpty);
      } finally {
        previewResources.dispose();
        store.close();
      }
    });
  });
}

class _FakeCatalogBundle extends CachingAssetBundle {
  _FakeCatalogBundle(this._catalogJson);

  final String _catalogJson;

  @override
  Future<ByteData> load(String key) async {
    if (key == EditorPreviewResources.bundledMediaCatalogAsset) {
      final bytes = Uint8List.fromList(utf8.encode(_catalogJson));
      return ByteData.sublistView(bytes);
    }
    throw FlutterError('Asset not found: $key');
  }
}

class _TrackingMockClient extends http.BaseClient {
  _TrackingMockClient({required this.inner, required this.onRecord});

  final EvalMockImageGenClient inner;
  final void Function() onRecord;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await inner.send(request);
    onRecord();
    return response;
  }
}
