import 'dart:convert';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:image/image.dart' as img;
import 'package:flutter_test/flutter_test.dart';

import 'agent_core_test_helpers.dart';

void main() {
  group('素材检索与 Contact Sheet 预览', () {
    test('asset_search 官方目录、分页、category 过滤与语义元数据', () async {
      // 场景：12. asset_search 默认搜索官方素材目录并透传 limit/cursor
      {
        final index = EditorMaterialIndex(
          data: const EditorMaterialIndexData(
            backgrounds: {'bg_offline': MaterialMetadata(label: '离线背景')},
          ),
        );
        final env = await openAgentTestEnv(
          materialIndex: index,
          catalog: testMediaCatalog(),
        );
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('a1', 'asset_search', {
                'keyword': '离线',
                'type': 'background',
                'limit': 1.0,
                'cursor': 0.0,
              }),
              agentCall('a2', 'asset_search', {
                'keyword': '离线',
                'type': 'background',
                'includeMaterials': false,
              }),
            ],
          ),
          (_) async => agentTurn(text: '检索完成'),
        ]);
        final controller = env.controller(adapter);
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('搜索官方背景素材');

        final spec = adapter.requests[0].tools.firstWhere(
          (tool) => tool.name == 'asset_search',
        );
        final properties = spec.inputSchema['properties'] as Map;
        expect(
          (properties['includeMaterials'] as Map)['description'],
          contains('默认 true'),
        );
        expect((properties['limit'] as Map)['description'], contains('默认 20'));
        expect((properties['cursor'] as Map)['description'], contains('分页'));
        final tools = agentToolMessages(controller);
        expect(tools, hasLength(2));
        final first = jsonDecode(tools[0].text) as Map<String, Object?>;
        expect(first['totalCount'], 1);
        expect(first['note'], contains('online'));
        expect(
          (first['items'] as List).single.toString(),
          contains('bg_offline'),
        );
        final second = jsonDecode(tools[1].text) as Map<String, Object?>;
        expect(second['items'], isEmpty);
        expect(second['note'], contains('includeMaterials=true'));
      }
      // 场景：53. asset_search 工具透传 category 过滤并返回受控分类分布与语义元数据
      {
        final catalog = MediaCatalog(
          variables: const {},
          characters: const {},
          backgroundPpu: const {'bg_room': 100, 'bg_street': 100},
        );
        final materialIndex = EditorMaterialIndex(
          data: const EditorMaterialIndexData(
            backgrounds: {
              'bg_room': MaterialMetadata(
                label: '罗德岛病房',
                category: '室内·建筑',
                summary: '柔和灯光的医疗病房',
                tags: ['室内', '温暖'],
                scriptCount: 12,
              ),
              'bg_street': MaterialMetadata(
                label: '雨夜街角',
                category: '城邦·街景',
                summary: '霓虹映照的潮湿街道',
                tags: ['夜晚', '雨'],
                scriptCount: 8,
              ),
            },
          ),
        );
        final env = await openAgentTestEnv(
          catalog: catalog,
          materialIndex: materialIndex,
        );
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('as-cat', 'asset_search', {
                'type': 'background',
                'category': '室内',
              }),
            ],
          ),
          (_) async => agentTurn(text: '已选定 bg_room'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(visionOk: true),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('找一个室内病房背景');

        final toolMsg = agentToolMessages(controller)
            .singleWhere((m) => m.toolCallId == 'as-cat');
        final payload = jsonDecode(toolMsg.text) as Map<String, Object?>;
        final items = (payload['items'] as List).cast<Map<String, Object?>>();
        expect(items.map((e) => e['key']).toList(), ['bg_room']);
        expect(items.single['category'], '室内·建筑');
        expect(items.single['summary'], '柔和灯光的医疗病房');
        expect(items.single['tags'], ['室内', '温暖']);
        expect(payload['categories'], {'室内·建筑': 1, '城邦·街景': 1});
      }
    });

    test('asset_preview 差分中文元数据与 2×2 / 3×3 Contact Sheet 拼图尺寸', () async {
      // 场景：34. asset_preview 返回人物形象、差分键与用法提示
      {
        final catalog = MediaCatalog(
          variables: const {},
          characters: const {
            'char_002_amiya': {
              'size': {'x': 1, 'y': 1},
              'pos': {'x': 0, 'y': 0},
              'array': [
                {'image': 'char/0', 'body': 0, 'index': 0, 'alias': ''},
                {'image': 'char/1', 'body': 0, 'index': 1, 'alias': ''},
              ],
            },
          },
          backgroundPpu: const {},
        );
        final env = await openAgentTestEnv(
          catalog: catalog,
          materialIndex: EditorMaterialIndex(
            data: const EditorMaterialIndexData(),
          ),
        );
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('ap-1', 'asset_preview', {
                'assetKey': 'char_002_amiya#2',
              }),
            ],
          ),
          (_) async => agentTurn(text: '已确认立绘差分键'),
        ]);
        final controller = env.controller(adapter);
        await controller.sendUserMessage('查看阿米娅立绘差分');

        final msg = agentToolMessages(controller)
            .firstWhere((m) => m.toolCallId == 'ap-1');
        final decoded = jsonDecode(msg.text) as Map<String, Object?>;
        expect(decoded['key'], 'char_002_amiya');
        expect(decoded['kind'], 'character');
        expect(decoded['variantCount'], 2);
        expect(decoded['appearances'], isA<List>());
        expect(decoded['variants'], isA<List>());
        expect(decoded['usageHint'], contains('charslot.name'));
      }
      // 场景：50. asset_preview(assetKeys) 视觉模式下拼为单张 Contact Sheet，失败降级且非视觉模式不外发
      {
        final wideImage = img.Image(width: 960, height: 540);
        img.fill(wideImage, color: img.ColorRgb8(40, 120, 200));
        final widePng = Uint8List.fromList(img.encodePng(wideImage));

        final catalog = MediaCatalog(
          variables: const {'bgm_1': 'sound_beta_2/bgm/test'},
          characters: const {
            'char_002_amiya': {
              'size': {'x': 1, 'y': 1},
              'pos': {'x': 0, 'y': 0},
              'array': [
                {'image': 'char/0', 'body': 0, 'index': 0, 'alias': ''},
              ],
            },
          },
          backgroundPpu: const {'bg_cave_2': 100, 'bg_room': 100},
        );
        final materialIndex = EditorMaterialIndex(
          data: const EditorMaterialIndexData(
            backgrounds: {
              'bg_cave_2': MaterialMetadata(label: '洞窟二号', scriptCount: 2),
              'bg_room': MaterialMetadata(label: '房间', scriptCount: 3),
            },
            cgs: {'cg_fail': MaterialMetadata(label: '失败插图', scriptCount: 1)},
            audio: {'bgm_1': MaterialMetadata(label: '测试曲目', scriptCount: 1)},
          ),
        );
        final loadedKeys = <String>[];
        final env = await openAgentTestEnv(
          catalog: catalog,
          materialIndex: materialIndex,
        );
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('ap-batch', 'asset_preview', {
                'assetKeys': [
                  'bg_cave_2',
                  'bg_cave_2',
                  'cg_fail',
                  'char_002_amiya',
                  'bgm_1',
                  'bg_room',
                  'extra_1',
                  'extra_2',
                  'extra_3',
                  'extra_4',
                  'extra_5',
                ],
              }),
            ],
          ),
          (_) async => agentTurn(text: '已看过缩略图并选定 bg_cave_2'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(visionOk: true),
          assetThumbnailLoader: (key) async {
            loadedKeys.add(key);
            if (key == 'cg_fail') {
              throw StateError('network failed');
            }
            return widePng;
          },
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('对比几个候选背景和立绘');

        final previewSpec = adapter.requests.first.tools.firstWhere(
          (tool) => tool.name == 'asset_preview',
        );
        final previewProps = previewSpec.inputSchema['properties'] as Map;
        expect((previewProps['assetKeys'] as Map)['type'], 'array');
        expect((previewProps['force'] as Map)['type'], 'boolean');

        final toolMsg = agentToolMessages(controller)
            .singleWhere((m) => m.toolCallId == 'ap-batch');
        final decoded = jsonDecode(toolMsg.text) as Map<String, Object?>;
        expect(decoded['ok'], isTrue);
        // 去重后上限 9 个键，extra_5 被截断。
        final items = (decoded['items'] as List).cast<Map<String, Object?>>();
        expect(items.map((e) => e['requestedKey']).toList(), [
          'bg_cave_2',
          'cg_fail',
          'char_002_amiya',
          'bgm_1',
          'bg_room',
          'extra_1',
          'extra_2',
          'extra_3',
          'extra_4',
        ]);
        expect(decoded['note'], contains('9'));
        // 音频不请求缩略图，cg_fail 失败优雅降级，剩余 3 张成功拼为 2×2 Contact Sheet。
        expect(
          loadedKeys,
          containsAll(['bg_cave_2', 'cg_fail', 'char_002_amiya', 'bg_room']),
        );
        expect(loadedKeys, isNot(contains('bgm_1')));
        expect(loadedKeys, isNot(contains('extra_1')));
        expect(loadedKeys, hasLength(4));
        expect(decoded['visualThumbnailsQueued'], 3);
        expect(decoded['gridMode'], 'contact_sheet');
        final visualGrid = (decoded['visualGrid'] as List)
            .cast<Map<String, Object?>>();
        expect(visualGrid.map((e) => e['gridIndex']).toList(), [1, 2, 3]);
        expect(visualGrid.map((e) => e['key']).toList(), [
          'bg_cave_2',
          'char_002_amiya',
          'bg_room',
        ]);
        final gridByKey = {
          for (final entry in visualGrid)
            entry['key'] as String: entry['gridIndex'],
        };
        final itemByKey = {
          for (final item in items) item['requestedKey'] as String: item,
        };
        expect(itemByKey['bg_cave_2']!['gridIndex'], gridByKey['bg_cave_2']);
        expect(
          itemByKey['char_002_amiya']!['gridIndex'],
          gridByKey['char_002_amiya'],
        );
        expect(itemByKey['bg_room']!['gridIndex'], gridByKey['bg_room']);
        expect(itemByKey['cg_fail']!.containsKey('gridIndex'), isFalse);
        expect(itemByKey['bgm_1']!.containsKey('gridIndex'), isFalse);

        // 验证第二次模型请求消息顺序：assistant(toolCalls) -> tool -> user(previewFeedback 单张拼图)
        final reqMessages = adapter.requests[1].messages;
        final assistantIndex = reqMessages.indexWhere(
          (m) =>
              m.role == AgentMessageRole.assistant &&
              m.toolCalls.any((c) => c.id == 'ap-batch'),
        );
        final toolIndex = reqMessages.indexWhere(
          (m) => m.role == AgentMessageRole.tool && m.toolCallId == 'ap-batch',
        );
        final previewIndex = reqMessages.indexWhere(
          (m) =>
              m.role == AgentMessageRole.user &&
              m.displayKind == AgentMessageDisplayKind.previewFeedback &&
              m.images.isNotEmpty,
        );
        expect(assistantIndex, greaterThanOrEqualTo(0));
        expect(toolIndex, assistantIndex + 1);
        expect(previewIndex, toolIndex + 1);
        final sheetAttachments = reqMessages[previewIndex].images;
        expect(sheetAttachments, hasLength(1));
        expect(sheetAttachments.single.mimeType, 'image/jpeg');
        final decodedSheet = img.decodeJpg(sheetAttachments.single.bytes);
        expect(decodedSheet, isNotNull);
        // 3 张成功图使用 2×2 网格：宽 2*320 + 3*6 = 658，高 2*180 + 3*6 = 378。
        expect(decodedSheet!.width, 658);
        expect(decodedSheet.height, 378);
        final feedbackText = reqMessages[previewIndex].text;
        expect(feedbackText, contains('共 3 项'));
        expect(feedbackText, contains('[1] bg_cave_2'));
        expect(feedbackText, contains('[2] char_002_amiya'));
        expect(feedbackText, contains('[3] bg_room'));

        // 非视觉模式：绝不加载也不外发图片。
        final textOnlyLoaded = <String>[];
        final textOnlyEnv = await openAgentTestEnv(
          catalog: catalog,
          materialIndex: materialIndex,
        );
        final textOnlyAdapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('ap-novision', 'asset_preview', {
                'assetKeys': ['bg_cave_2', 'char_002_amiya'],
              }),
            ],
          ),
          (_) async => agentTurn(text: '纯文本完成'),
        ]);
        final textOnlyController = textOnlyEnv.controller(
          textOnlyAdapter,
          settings: testAiSettings(visionOk: false),
          assetThumbnailLoader: (key) async {
            textOnlyLoaded.add(key);
            return widePng;
          },
        );
        textOnlyController.attachSession(textOnlyEnv.writeSession());
        await textOnlyController.sendUserMessage('非视觉对比素材');
        expect(textOnlyLoaded, isEmpty);
        expect(
          textOnlyAdapter.requests[1].messages.every((m) => m.images.isEmpty),
          isTrue,
        );
        final novisionTool = agentToolMessages(textOnlyController)
            .singleWhere((m) => m.toolCallId == 'ap-novision');
        final novisionJson =
            jsonDecode(novisionTool.text) as Map<String, Object?>;
        expect(novisionJson['visualThumbnailsQueued'], 0);
      }
      // 场景：52. asset_preview 9 张候选合并为 3×3 Contact Sheet
      {
        final wideImage = img.Image(width: 960, height: 540);
        img.fill(wideImage, color: img.ColorRgb8(40, 120, 200));
        final widePng = Uint8List.fromList(img.encodePng(wideImage));
        final backgrounds = <String, MaterialMetadata>{
          for (var i = 1; i <= 9; i++)
            'bg_$i': MaterialMetadata(label: '图$i', scriptCount: 1),
        };
        final catalog = MediaCatalog(
          variables: const {},
          characters: const {},
          backgroundPpu: {for (var i = 1; i <= 9; i++) 'bg_$i': 100},
        );
        final materialIndex = EditorMaterialIndex(
          data: EditorMaterialIndexData(backgrounds: backgrounds),
        );
        final env = await openAgentTestEnv(
          catalog: catalog,
          materialIndex: materialIndex,
        );
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('ap-nine', 'asset_preview', {
                'assetKeys': [for (var i = 1; i <= 9; i++) 'bg_$i'],
              }),
            ],
          ),
          (_) async => agentTurn(text: '九宫格已查看'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(visionOk: true),
          assetThumbnailLoader: (_) async => widePng,
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('九宫格对比');

        final toolMsg = agentToolMessages(controller)
            .singleWhere((m) => m.toolCallId == 'ap-nine');
        final decoded = jsonDecode(toolMsg.text) as Map<String, Object?>;
        expect(decoded['visualThumbnailsQueued'], 9);
        expect(decoded['gridMode'], 'contact_sheet');
        final visualGrid = (decoded['visualGrid'] as List)
            .cast<Map<String, Object?>>();
        expect(visualGrid.map((e) => e['gridIndex']).toList(), [
          for (var i = 1; i <= 9; i++) i,
        ]);
        expect(visualGrid.map((e) => e['key']).toList(), [
          for (var i = 1; i <= 9; i++) 'bg_$i',
        ]);

        final previewMessages = adapter.requests[1].messages
            .where(
              (m) => m.displayKind == AgentMessageDisplayKind.previewFeedback,
            )
            .toList();
        expect(previewMessages, hasLength(1));
        expect(previewMessages.single.images, hasLength(1));
        final sheet = img.decodeJpg(previewMessages.single.images.single.bytes);
        expect(sheet, isNotNull);
        // 9 张图使用 3×3 网格：宽 3*320 + 4*6 = 984，高 3*180 + 4*6 = 564。
        expect(sheet!.width, 984);
        expect(sheet.height, 564);
        expect(previewMessages.single.text, contains('[9] bg_9'));
      }
    });

    test('asset_preview 单图 single、同轮防重查与 force 强制重拉', () async {
      // 场景：51. asset_preview 单图返回 single 轻缩略图，同轮防重查且 force 允许强制重拉
      {
        final wideImage = img.Image(width: 960, height: 540);
        img.fill(wideImage, color: img.ColorRgb8(40, 120, 200));
        final widePng = Uint8List.fromList(img.encodePng(wideImage));
        final catalog = MediaCatalog(
          variables: const {},
          characters: const {},
          backgroundPpu: const {'bg_room': 100},
        );
        final materialIndex = EditorMaterialIndex(
          data: const EditorMaterialIndexData(
            backgrounds: {
              'bg_room': MaterialMetadata(label: '房间', scriptCount: 3),
            },
          ),
        );
        final loadedKeys = <String>[];
        final env = await openAgentTestEnv(
          catalog: catalog,
          materialIndex: materialIndex,
        );
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('ap-1', 'asset_preview', {
                'assetKeys': ['bg_room'],
              }),
            ],
          ),
          (_) async => agentTurn(
            toolCalls: [
              agentCall('ap-2', 'asset_preview', {
                'assetKeys': ['bg_room'],
              }),
            ],
          ),
          (_) async => agentTurn(
            toolCalls: [
              agentCall('ap-3', 'asset_preview', {
                'assetKeys': ['bg_room'],
                'force': true,
              }),
            ],
          ),
          (_) async => agentTurn(text: '单图与防重查均验证完成'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(visionOk: true),
          assetThumbnailLoader: (key) async {
            loadedKeys.add(key);
            return widePng;
          },
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('单图预览与防重查');

        // ap-2 命中同轮防重查不加载，ap-3 传 force=true 重新加载。
        expect(loadedKeys, ['bg_room', 'bg_room']);
        final toolMsgs = agentToolMessages(controller);
        final first = jsonDecode(
          toolMsgs.singleWhere((m) => m.toolCallId == 'ap-1').text,
        ) as Map<String, Object?>;
        expect(first['gridMode'], 'single');
        expect(first['visualThumbnailsQueued'], 1);
        final firstGrid = (first['visualGrid'] as List)
            .cast<Map<String, Object?>>();
        expect(firstGrid.single['gridIndex'], 1);
        expect(firstGrid.single['key'], 'bg_room');

        final second = jsonDecode(
          toolMsgs.singleWhere((m) => m.toolCallId == 'ap-2').text,
        ) as Map<String, Object?>;
        expect(second['visualThumbnailsQueued'], 0);
        expect(second['alreadyPreviewedInTurn'], isTrue);
        final secondItem = (second['items'] as List)
            .cast<Map<String, Object?>>()
            .single;
        expect(secondItem['alreadyPreviewedInTurn'], isTrue);
        expect(second['note'], contains('force=true'));

        final third = jsonDecode(
          toolMsgs.singleWhere((m) => m.toolCallId == 'ap-3').text,
        ) as Map<String, Object?>;
        expect(third['visualThumbnailsQueued'], 1);
        expect(third['gridMode'], 'single');

        // 第二次请求只带 ap-1 视觉图；ap-2 不重复追加 previewFeedback。
        final reqAfterAp2 = adapter.requests[2].messages
            .where(
              (m) => m.displayKind == AgentMessageDisplayKind.previewFeedback,
            )
            .toList();
        expect(reqAfterAp2, hasLength(1));
        expect(reqAfterAp2.single.images, hasLength(1));

        // 第三次请求同时保留 ap-1 与 ap-3 两条视觉反馈，单图宽 ≤ 480px。
        final reqAfterAp3 = adapter.requests[3].messages
            .where(
              (m) => m.displayKind == AgentMessageDisplayKind.previewFeedback,
            )
            .toList();
        expect(reqAfterAp3, hasLength(2));
        for (final feedback in reqAfterAp3) {
          expect(feedback.images, hasLength(1));
          final thumb = img.decodeJpg(feedback.images.single.bytes);
          expect(thumb, isNotNull);
          expect(thumb!.width, 480);
          expect(thumb.height, 270);
        }
      }
    });
  });
}
