import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/project/editor_prts_bundle.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

Future<T> _bounded<T>(Future<T> future, String operation) => future.timeout(
  const Duration(seconds: 15),
  onTimeout: () => throw TimeoutException('Web storage timeout: $operation'),
);

void main() {
  test('Web 草稿将素材单独持久化并可删除', () async {
    final storage = EditorStorage();
    final asset = EditorAsset.create(
      'sample.png',
      Uint8List.fromList([1, 2, 3]),
      width: 1,
      height: 1,
    );
    final project = EditorProject.create('Web 存储回归')
        .copyWith(assets: {asset.key: asset});
    addTearDown(() => _bounded(storage.delete(project.id), 'clean up'));

    await _bounded(storage.save(project), 'save');
    const position = EditorPosition(scene: 1, beat: 2, command: 3);
    await _bounded(
      storage.savePosition(project.id, project.updatedAt, position),
      'save position',
    );
    final restored = (await _bounded(
      storage.list(),
      'list after save',
    )).singleWhere((item) => item.id == project.id);
    expect(restored.assets[asset.key]?.bytes, asset.bytes);
    expect(restored.lastPosition?.toJson(), position.toJson());

    final newer = project.copyWith(
      updatedAt: project.updatedAt.add(const Duration(seconds: 1)),
    );
    await _bounded(storage.save(newer), 'save newer draft');
    final latest = (await _bounded(
      storage.list(),
      'list new draft',
    )).singleWhere((item) => item.id == project.id);
    expect(latest.lastPosition, isNull);

    await _bounded(storage.delete(project.id), 'delete');
    expect(
      (await _bounded(
        storage.list(),
        'list after delete',
      )).any((item) => item.id == project.id),
      isFalse,
    );
  }, skip: kIsWeb ? false : '仅在浏览器中运行 CacheStorage 测试');
  test('超限作品在写入浏览器存储前被拒绝', () async {
    final storage = EditorStorage();
    final project = EditorProject.create('原始草稿');
    await _bounded(storage.save(project), 'save initial draft');
    addTearDown(() => _bounded(storage.delete(project.id), 'clean up'));
    final blob = Uint8List(32 * 1024 * 1024);
    final prtsAssets = {
      for (var i = 0; i < 3; i++)
        Uri.parse(
          'https://torappu.prts.wiki/assets/avg/background/$i.png',
        ): PrtsAsset(
          uri: Uri.parse(
            'https://torappu.prts.wiki/assets/avg/background/$i.png',
          ),
          kind: 'image',
          sourceKey: 'bg_$i',
          sha256: '0'.padLeft(64, '0'),
          bytes: blob,
        ),
    };

    await expectLater(
      _bounded(
        storage.save(project.copyWith(title: '超限草稿', prtsAssets: prtsAssets)),
        'reject oversized draft',
      ),
      throwsFormatException,
    );
    expect(
      (await _bounded(storage.list(), 'list after rejected save')).single.title,
      '原始草稿',
    );
  }, skip: kIsWeb ? false : '仅在浏览器中运行 CacheStorage 测试');
}
