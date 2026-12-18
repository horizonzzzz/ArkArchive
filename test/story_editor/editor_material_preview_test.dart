import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/memory_cache.dart';

class _MapAssetBundle extends CachingAssetBundle {
  _MapAssetBundle(this.strings);

  final Map<String, String> strings;

  @override
  Future<ByteData> load(String key) async {
    final text = strings[key];
    if (text == null) {
      throw FlutterError('Unable to load asset: "$key".');
    }
    final bytes = Uint8List.fromList(utf8.encode(text));
    return ByteData.sublistView(bytes);
  }
}

Future<Uint8List> _solidPng(int width, int height, ui.Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return Uint8List.sublistView(byteData!);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<({int width, int height, Uint8List rgba})> _decodeMemoryImage(
  ImageProvider? provider,
) async {
  expect(provider, isA<MemoryImage>());
  final bytes = (provider! as MemoryImage).bytes;
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return (
        width: image.width,
        height: image.height,
        rgba: Uint8List.sublistView(data!),
      );
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

List<int> _pixelAt(
  ({int width, int height, Uint8List rgba}) img,
  int x,
  int y,
) {
  final offset = (y * img.width + x) * 4;
  return [
    img.rgba[offset],
    img.rgba[offset + 1],
    img.rgba[offset + 2],
    img.rgba[offset + 3],
  ];
}

Map<String, dynamic> _overlayCharacterEntry({
  required String bodyName,
  required List<String> faces,
  int faceX = 120,
  int faceY = 80,
  int faceW = 160,
  int faceH = 100,
}) => {
  'size': {'x': 480, 'y': 360},
  'pos': {'x': 0, 'y': 0},
  'groups': [
    {
      'mode': 'face_overlay',
      'base': bodyName,
      'faceRect': {'x': faceX, 'y': faceY, 'w': faceW, 'h': faceH},
    },
  ],
  'array': [
    for (var i = 0; i < faces.length; i++)
      {'index': i, 'body': 0, 'group': 0, 'face': faces[i]},
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('face_overlay 离屏缩略图合成像素准确、按 240px 等比缩放且离线目录零网络查表', () async {
    final bodyPng = await _solidPng(480, 360, const ui.Color(0xFF0000FF));
    final face1Png = await _solidPng(160, 100, const ui.Color(0xFFFF0000));
    final face2Png = await _solidPng(160, 100, const ui.Color(0xFF00FF00));

    final bundle = _MapAssetBundle({
      EditorPreviewResources.bundledMediaCatalogAsset: jsonEncode({
        'characters': {
          'avg_kalts_1': _overlayCharacterEntry(
            bodyName: 'kalts_body',
            faces: ['kalts_face_1', 'kalts_face_2'],
          ),
        },
        'variables': <String, dynamic>{},
        'backgroundPpu': <String, dynamic>{},
      }),
    });

    final requests = <Uri>[];
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        requests.add(request.url);
        if (request.url.path.endsWith('/kalts_body.png')) {
          return http.Response.bytes(bodyPng, 200);
        }
        if (request.url.path.endsWith('/kalts_face_1.png')) {
          return http.Response.bytes(face1Png, 200);
        }
        if (request.url.path.endsWith('/kalts_face_2.png')) {
          return http.Response.bytes(face2Png, 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(store.close);

    final resources = EditorPreviewResources(store, bundle: bundle);
    addTearDown(resources.dispose);

    final p1 = await resources.loadThumbnail(
      'avg_kalts_1#1',
      isCharacter: true,
    );
    final p2 = await resources.loadThumbnail(
      'avg_kalts_1#2',
      isCharacter: true,
    );

    // 未触碰任何在线目录表请求。
    for (final tableUri in MediaCatalog.tableUris) {
      expect(requests, isNot(contains(tableUri)));
    }

    final img1 = await _decodeMemoryImage(p1);
    final img2 = await _decodeMemoryImage(p2);

    // 480x360 等比缩放到宽 240 -> 240x180，faceRect(120,80,160,100) -> (60,40,80,50)。
    expect((img1.width, img1.height), (240, 180));
    expect((img2.width, img2.height), (240, 180));

    // faceRect 外像素为蓝色 body；faceRect 内中心 (100, 65) 分别为红 / 绿。
    expect(_pixelAt(img1, 10, 10), [0, 0, 255, 255]);
    expect(_pixelAt(img1, 100, 65), [255, 0, 0, 255]);

    expect(_pixelAt(img2, 10, 10), [0, 0, 255, 255]);
    expect(_pixelAt(img2, 100, 65), [0, 255, 0, 255]);
  });

  test('同角色多差分并发仅请求一次 body，且同图不同键共享缩略图缓存', () async {
    final bodyPng = await _solidPng(240, 240, const ui.Color(0xFF102030));
    final face1Png = await _solidPng(80, 80, const ui.Color(0xFFFF0000));
    final face2Png = await _solidPng(80, 80, const ui.Color(0xFF00FF00));
    final face3Png = await _solidPng(80, 80, const ui.Color(0xFFFFFF00));

    final entry = _overlayCharacterEntry(
      bodyName: 'shared_body',
      faces: ['f1', 'f2', 'f3'],
      faceX: 40,
      faceY: 40,
      faceW: 80,
      faceH: 80,
    );
    final bundle = _MapAssetBundle({
      EditorPreviewResources.bundledMediaCatalogAsset: jsonEncode({
        'characters': {'avg_amiya_1': entry, 'char_amiya_1': entry},
        'variables': <String, dynamic>{},
        'backgroundPpu': <String, dynamic>{},
      }),
    });

    var bodyRequests = 0;
    final faceRequests = <String, int>{};
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        final name = request.url.pathSegments.last;
        if (name == 'shared_body.png') {
          bodyRequests++;
          return http.Response.bytes(bodyPng, 200);
        }
        faceRequests[name] = (faceRequests[name] ?? 0) + 1;
        return switch (name) {
          'f1.png' => http.Response.bytes(face1Png, 200),
          'f2.png' => http.Response.bytes(face2Png, 200),
          'f3.png' => http.Response.bytes(face3Png, 200),
          _ => http.Response('not found', 404),
        };
      }),
    );
    addTearDown(store.close);

    final resources = EditorPreviewResources(store, bundle: bundle);
    addTearDown(resources.dispose);

    final results = await Future.wait([
      resources.loadThumbnail('avg_amiya_1#1', isCharacter: true),
      resources.loadThumbnail('avg_amiya_1#2', isCharacter: true),
      resources.loadThumbnail('avg_amiya_1#3', isCharacter: true),
      // 与 avg_amiya_1#1 解析到相同 (body, face, faceRect)，并发去重。
      resources.loadThumbnail('char_amiya_1#1', isCharacter: true),
    ]);

    expect(results[0], isA<MemoryImage>());
    expect(identical(results[0], results[3]), isTrue);
    expect(bodyRequests, 1);
    expect(faceRequests, {'f1.png': 1, 'f2.png': 1, 'f3.png': 1});
    expect(resources.cachedThumbnailBodyCount, 1);

    // 同步 peek 命中别名键。
    expect(
      identical(
        resources.peekThumbnail('char_amiya_1#2', isCharacter: true),
        results[1],
      ),
      isTrue,
    );
    expect(bodyRequests, 1);
  });

  test('releaseThumbnailBodies 释放 body 池但不破坏已有缩略图，且超过 4 个 body 触发 LRU 淘汰', () async {
    final bodyPng = await _solidPng(240, 240, const ui.Color(0xFF0000FF));
    final face1Png = await _solidPng(60, 60, const ui.Color(0xFFFF0000));
    final face2Png = await _solidPng(60, 60, const ui.Color(0xFF00FF00));

    final characters = <String, dynamic>{
      for (var i = 1; i <= 5; i++)
        'avg_op_$i': _overlayCharacterEntry(
          bodyName: 'body_$i',
          faces: ['face_${i}_1', 'face_${i}_2'],
          faceX: 20,
          faceY: 20,
          faceW: 60,
          faceH: 60,
        ),
    };
    final bundle = _MapAssetBundle({
      EditorPreviewResources.bundledMediaCatalogAsset: jsonEncode({
        'characters': characters,
        'variables': <String, dynamic>{},
        'backgroundPpu': <String, dynamic>{},
      }),
    });

    final bodyHits = <String, int>{};
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        final name = request.url.pathSegments.last;
        if (name.startsWith('body_')) {
          bodyHits[name] = (bodyHits[name] ?? 0) + 1;
          return http.Response.bytes(bodyPng, 200);
        }
        if (name.endsWith('_1.png')) {
          return http.Response.bytes(face1Png, 200);
        }
        if (name.endsWith('_2.png')) {
          return http.Response.bytes(face2Png, 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(store.close);

    final resources = EditorPreviewResources(store, bundle: bundle);
    addTearDown(resources.dispose);

    final firstThumb = await resources.loadThumbnail(
      'avg_op_1#1',
      isCharacter: true,
    );
    expect(bodyHits['body_1.png'], 1);
    expect(resources.cachedThumbnailBodyCount, 1);

    // 显式释放 body 池后，已合成 PNG 缩略图仍可安全解码；新差分会重新拉取 body。
    resources.releaseThumbnailBodies();
    expect(resources.cachedThumbnailBodyCount, 0);

    final cachedAfterRelease = resources.peekThumbnail(
      'avg_op_1#1',
      isCharacter: true,
    );
    expect(identical(cachedAfterRelease, firstThumb), isTrue);
    final decoded = await _decodeMemoryImage(cachedAfterRelease);
    expect(_pixelAt(decoded, 50, 50), [255, 0, 0, 255]);

    final secondThumb = await resources.loadThumbnail(
      'avg_op_1#2',
      isCharacter: true,
    );
    expect(bodyHits['body_1.png'], 2);
    expect(resources.cachedThumbnailBodyCount, 1);
    final decoded2 = await _decodeMemoryImage(secondThumb);
    expect(_pixelAt(decoded2, 50, 50), [0, 255, 0, 255]);

    // 再加载 4 个不同角色（总计 5 个），body 池上限保持为 4，最早的 body_1 被淘汰。
    for (var i = 2; i <= 5; i++) {
      await resources.loadThumbnail('avg_op_$i#1', isCharacter: true);
    }
    expect(resources.cachedThumbnailBodyCount, 4);
    expect(bodyHits['body_1.png'], 2);

    // body_5 仍在池中，加载其 #2 不重新下载 body_5。
    await resources.loadThumbnail('avg_op_5#2', isCharacter: true);
    expect(bodyHits['body_5.png'], 1);
  });

  test('face 下载失败或字节损坏时优雅降级为仅显示 body 缩略图', () async {
    final bodyPng = await _solidPng(480, 360, const ui.Color(0xFF0000FF));

    final bundle = _MapAssetBundle({
      EditorPreviewResources.bundledMediaCatalogAsset: jsonEncode({
        'characters': {
          'avg_degrade_1': _overlayCharacterEntry(
            bodyName: 'degrade_body',
            faces: ['missing_face', 'corrupt_face'],
          ),
        },
        'variables': <String, dynamic>{},
        'backgroundPpu': <String, dynamic>{},
      }),
    });

    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        final name = request.url.pathSegments.last;
        if (name == 'degrade_body.png') {
          return http.Response.bytes(bodyPng, 200);
        }
        if (name == 'corrupt_face.png') {
          return http.Response.bytes(Uint8List.fromList([1, 2, 3, 4]), 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(store.close);

    final resources = EditorPreviewResources(store, bundle: bundle);
    addTearDown(resources.dispose);

    final missingFaceThumb = await resources.loadThumbnail(
      'avg_degrade_1#1',
      isCharacter: true,
    );
    final corruptFaceThumb = await resources.loadThumbnail(
      'avg_degrade_1#2',
      isCharacter: true,
    );

    final img1 = await _decodeMemoryImage(missingFaceThumb);
    final img2 = await _decodeMemoryImage(corruptFaceThumb);
    expect((img1.width, img1.height), (240, 180));
    expect(_pixelAt(img1, 100, 65), [0, 0, 255, 255]);
    expect((img2.width, img2.height), (240, 180));
    expect(_pixelAt(img2, 100, 65), [0, 0, 255, 255]);
  });

  test('pickerCatalog 优先离线包，refreshPickerCatalog 失败回退、成功合并并生效于缩略图', () async {
    final newBodyPng = await _solidPng(240, 240, const ui.Color(0xFF0088FF));
    final newFacePng = await _solidPng(80, 80, const ui.Color(0xFFFF00FF));

    final bundle = _MapAssetBundle({
      EditorPreviewResources.bundledMediaCatalogAsset: jsonEncode({
        'characters': {
          'avg_bundled_only': _overlayCharacterEntry(
            bodyName: 'bundled_body',
            faces: ['bundled_face'],
          ),
          'avg_shared': _overlayCharacterEntry(
            bodyName: 'old_body',
            faces: ['old_face'],
          ),
        },
        'variables': {'bgm_old': 'Sound_Beta_2/Music/old'},
        'backgroundPpu': {'bg_bundled': 100},
      }),
    });

    var onlineAvailable = false;
    var tableRequests = 0;
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        if (MediaCatalog.tableUris.contains(request.url)) {
          tableRequests++;
          if (!onlineAvailable) return http.Response('offline', 503);
          if (request.url.path.endsWith('story_variables.json')) {
            return http.Response(
              jsonEncode({'bgm_new': 'Sound_Beta_2/Music/new'}),
              200,
            );
          }
          if (request.url.path.endsWith('character.json')) {
            return http.Response(
              jsonEncode({
                'avg_shared': _overlayCharacterEntry(
                  bodyName: 'updated_body',
                  faces: ['updated_face'],
                ),
                'avg_online_new': _overlayCharacterEntry(
                  bodyName: 'new_body',
                  faces: ['new_face'],
                  faceX: 40,
                  faceY: 40,
                  faceW: 80,
                  faceH: 80,
                ),
              }),
              200,
            );
          }
          if (request.url.path.endsWith('background.json')) {
            return http.Response(jsonEncode({'bg_online': 100}), 200);
          }
        }
        if (request.url.path.endsWith('/new_body.png')) {
          return http.Response.bytes(newBodyPng, 200);
        }
        if (request.url.path.endsWith('/new_face.png')) {
          return http.Response.bytes(newFacePng, 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(store.close);

    final resources = EditorPreviewResources(store, bundle: bundle);
    addTearDown(resources.dispose);

    // 1) 离线包优先，零网络请求。
    final offlineCatalog = await resources.pickerCatalog();
    expect(tableRequests, 0);
    expect(offlineCatalog.characters.keys, contains('avg_bundled_only'));
    expect(offlineCatalog.backgroundPpu.keys, contains('bg_bundled'));

    // 2) 在线刷新失败时平滑回退到离线包，不抛异常。
    final fallbackCatalog = await resources.refreshPickerCatalog();
    expect(tableRequests, greaterThan(0));
    expect(fallbackCatalog.characters.keys, contains('avg_bundled_only'));
    expect(fallbackCatalog.characters.keys, isNot(contains('avg_online_new')));

    // 刷新前查不到的新角色不会被永久缓存为 null。
    expect(
      await resources.loadThumbnail('avg_online_new#1', isCharacter: true),
      isNull,
    );

    // 3) 网络恢复后刷新：在线与包内合并（在线覆盖同名键，保留包内独有键）。
    onlineAvailable = true;
    final merged = await resources.refreshPickerCatalog();
    expect(merged.characters.keys, containsAll([
      'avg_bundled_only',
      'avg_shared',
      'avg_online_new',
    ]));
    expect(
      merged.character('avg_shared#1')?.body.pathSegments.last,
      'updated_body.png',
    );
    expect(merged.backgroundPpu.keys, containsAll(['bg_bundled', 'bg_online']));
    expect(merged.variables.keys, containsAll(['bgm_old', 'bgm_new']));

    // 4) 合并后缩略图立刻解析新角色并正确合成。
    final newThumb = await resources.loadThumbnail(
      'avg_online_new#1',
      isCharacter: true,
    );
    final decoded = await _decodeMemoryImage(newThumb);
    expect(_pixelAt(decoded, 10, 10), [0, 136, 255, 255]);
    expect(_pixelAt(decoded, 80, 80), [255, 0, 255, 255]);

    // 5) 已合并目录在会话内复用，再次调用不再请求远端表。
    final countAfterMerge = tableRequests;
    final cachedMerged = await resources.pickerCatalog();
    expect(identical(cachedMerged, merged), isTrue);
    expect(tableRequests, countAfterMerge);
  });

  test('无随包 media_catalog.json 时 pickerCatalog 回退到 prts()', () async {
    final emptyBundle = _MapAssetBundle(const {});
    final requests = <Uri>[];
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        requests.add(request.url);
        if (request.url.path.endsWith('background.json')) {
          return http.Response(jsonEncode({'bg_remote': 100}), 200);
        }
        if (MediaCatalog.tableUris.contains(request.url)) {
          return http.Response('{}', 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(store.close);

    final resources = EditorPreviewResources(store, bundle: emptyBundle);
    addTearDown(resources.dispose);

    final catalog = await resources.pickerCatalog();
    expect(catalog.backgroundPpu.keys, ['bg_remote']);
    expect(requests, containsAll(MediaCatalog.tableUris));
  });

  test('cgImages 离线回退静态 CG 清单并置 cgOffline，联网后合并并复原状态', () async {
    final bundle = _MapAssetBundle({
      'assets/editor/material_index.json': jsonEncode({
        'schema': 1,
        'cgs': {
          'cg_static_b': {'scriptCount': 3},
          'cg_shared': {'scriptCount': 5},
        },
      }),
    });

    var onlineAvailable = false;
    var exploreCalls = 0;
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        if (request.url.path.endsWith('/story-resources/explore')) {
          exploreCalls++;
          if (!onlineAvailable) return http.Response('offline', 503);
          return http.Response(
            jsonEncode({
              'pageCount': 1,
              'entries': [
                {
                  'resource': {'type': 'image', 'id': 'CG_ONLINE_A'},
                },
                {
                  'resource': {'type': 'image', 'id': 'cg_shared'},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(store.close);

    final resources = EditorPreviewResources(store, bundle: bundle);
    addTearDown(resources.dispose);

    expect(resources.cgOffline, isFalse);

    // 1) 断网回退到静态 CG 清单。
    final offlineList = await resources.cgImages();
    expect(offlineList, ['cg_shared', 'cg_static_b']);
    expect(resources.cgOffline, isTrue);
    expect(exploreCalls, 1);

    // 2) 联网后合并在线与静态清单，cgOffline 复原为 false，并缓存结果。
    onlineAvailable = true;
    final mergedList = await resources.cgImages();
    expect(mergedList, ['cg_online_a', 'cg_shared', 'cg_static_b']);
    expect(resources.cgOffline, isFalse);
    expect(exploreCalls, 2);

    // 3) 再次调用直接命中缓存，不再请求 explore API。
    expect(await resources.cgImages(), mergedList);
    expect(exploreCalls, 2);
  });

  test('cgImages 在线失败且无静态清单时抛出异常', () async {
    final emptyBundle = _MapAssetBundle(const {});
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((_) async => http.Response('offline', 503)),
    );
    addTearDown(store.close);

    final resources = EditorPreviewResources(store, bundle: emptyBundle);
    addTearDown(resources.dispose);

    await expectLater(resources.cgImages(), throwsException);
    expect(resources.cgOffline, isFalse);
  });

  test('body 加载在途时调用 releaseThumbnailBodies 不崩溃且不留驻池内', () async {
    final bodyPng = await _solidPng(240, 240, const ui.Color(0xFF0000FF));
    final facePng = await _solidPng(80, 80, const ui.Color(0xFFFF0000));

    final bundle = _MapAssetBundle({
      EditorPreviewResources.bundledMediaCatalogAsset: jsonEncode({
        'characters': {
          'avg_race_1': _overlayCharacterEntry(
            bodyName: 'race_body',
            faces: ['race_face'],
            faceX: 40,
            faceY: 40,
            faceW: 80,
            faceH: 80,
          ),
        },
        'variables': <String, dynamic>{},
        'backgroundPpu': <String, dynamic>{},
      }),
    });

    final bodyStarted = Completer<void>();
    final allowBodyFinish = Completer<void>();
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        final name = request.url.pathSegments.last;
        if (name == 'race_body.png') {
          if (!bodyStarted.isCompleted) bodyStarted.complete();
          await allowBodyFinish.future;
          return http.Response.bytes(bodyPng, 200);
        }
        if (name == 'race_face.png') {
          return http.Response.bytes(facePng, 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(store.close);

    final resources = EditorPreviewResources(store, bundle: bundle);
    addTearDown(resources.dispose);

    final future = resources.loadThumbnail('avg_race_1#1', isCharacter: true);
    await bodyStarted.future;

    // body 尚在下载时释放 body 池。
    resources.releaseThumbnailBodies();
    allowBodyFinish.complete();

    final provider = await future;
    final img = await _decodeMemoryImage(provider);
    expect(_pixelAt(img, 10, 10), [0, 0, 255, 255]);
    expect(_pixelAt(img, 80, 80), [255, 0, 0, 255]);
    // 过期代际的 body 不会重新写入已清空的池内。
    expect(resources.cachedThumbnailBodyCount, 0);
  });

  test('非 face_overlay 立绘、背景与 CG 缩略图保持降采样与同步 peek 行为', () async {
    final png = await _solidPng(320, 200, const ui.Color(0xFF336699));
    final bundle = _MapAssetBundle({
      EditorPreviewResources.bundledMediaCatalogAsset: jsonEncode({
        'characters': {
          'avg_plain_1': {
            'size': {'x': 320, 'y': 200},
            'pos': {'x': 0, 'y': 0},
            'array': [
              {'index': 0, 'body': 0, 'group': -1, 'image': 'plain_single'},
            ],
          },
        },
        'variables': <String, dynamic>{},
        'backgroundPpu': {'bg_plain': 100},
      }),
    });

    final requests = <String>[];
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        requests.add(request.url.pathSegments.last);
        return http.Response.bytes(png, 200);
      }),
    );
    addTearDown(store.close);

    final resources = EditorPreviewResources(store, bundle: bundle);
    addTearDown(resources.dispose);

    final charThumb = await resources.loadThumbnail(
      'avg_plain_1#1',
      isCharacter: true,
    );
    final bgThumb = await resources.loadThumbnail('bg_plain');
    final cgThumb = await resources.loadThumbnail('cg_plain', cg: true);

    expect(charThumb, isA<ResizeImage>());
    expect(bgThumb, isA<ResizeImage>());
    expect(cgThumb, isA<ResizeImage>());
    expect(
      identical(
        resources.peekThumbnail('avg_plain_1#1', isCharacter: true),
        charThumb,
      ),
      isTrue,
    );
    expect(identical(resources.peekThumbnail('bg_plain'), bgThumb), isTrue);
    expect(
      identical(resources.peekThumbnail('cg_plain', cg: true), cgThumb),
      isTrue,
    );
    expect(requests, ['plain_single.png', 'bg_plain.png', 'cg_plain.png']);
  });
}
