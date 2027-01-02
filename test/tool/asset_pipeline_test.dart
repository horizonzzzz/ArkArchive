import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/asset_pipeline/pipeline.dart';
import '../../tool/asset_pipeline/publish.dart';
import '../../tool/asset_pipeline/snapshot.dart';
import '../../tool/asset_pipeline/verify.dart';

void main() {
  late Directory root;
  late Directory assets;
  late Directory stage;
  late Directory work;
  late AssetPublication transaction;
  File put(Directory dir, String name, String text) {
    final file = File('${dir.path}/$name');
    file.parent.createSync(recursive: true);
    return file..writeAsStringSync(text);
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('assets-test-');
    assets = Directory('${root.path}/assets');
    stage = Directory('${root.path}/stage');
    final cache = Directory('${root.path}/cache');
    work = Directory('${cache.path}/work');
    transaction = AssetPublication(assets, cache);
  });
  tearDown(() => root.deleteSync(recursive: true));

  group('统一资源入口与上游快照', () {
    test('默认只读，未指定模式的预览离线，拒绝矛盾参数', () {
      expect(Options([]).mode, '--verify-only');
      expect(Options(['--dry-run']).build, BuildMode.offline);
      expect(Options(['--sync', '--dry-run']).online, isTrue);
      for (final args in [
        ['--refresh', '--offline'],
        ['--limit'],
        ['--full', '--offline'],
        ['--dry-run', '--recover'],
      ]) {
        expect(() => Options(args), throwsFormatException);
      }
    });

    test('迁移旧缓存只采用人物侧剧情目录，更新模式复用脚本，刷新模式不继承旧表', () {
      final legacy = Directory('${root.path}/legacy');
      final config = Directory('${root.path}/data');
      put(config, 'form_merge.json', '[]');
      put(legacy, 'character-archive/story_review_table.json', 'canonical');
      put(legacy, 'editor-materials/story_review_table.json', 'stale');
      put(legacy, 'editor-materials/character.json', 'editor');
      put(legacy, 'character-archive/stories/one.txt', 'script');
      void prepare(BuildMode mode) => prepareInputs(
        work,
        transaction.current,
        mode,
        legacyCache: legacy.path,
        dataDir: config.path,
      );
      prepare(BuildMode.offline);
      expect(
        File('${work.path}/story_review_table.json').readAsStringSync(),
        'canonical',
      );
      expect(File('${work.path}/character.json').readAsStringSync(), 'editor');
      final report = {'sources': <String, dynamic>{}};
      final manifest = sealInputs(work, report, report);
      expect(sealInputs(work, report, report), manifest);
      work.renameSync(transaction.current.path);
      prepare(BuildMode.sync);
      expect(File('${work.path}/stories/one.txt').readAsStringSync(), 'script');
      expect(
        File('${work.path}/story_review_table.json').existsSync(),
        isFalse,
      );
      put(transaction.current, 'stories/one.txt', 'changed');
      expect(() => prepare(BuildMode.offline), throwsFormatException);
      prepare(BuildMode.refresh);
      expect(File('${work.path}/stories/one.txt').existsSync(), isFalse);
      expect(File('${work.path}/data/form_merge.json').existsSync(), isTrue);
    });

    test('人物版本漂移和清单摘要错误在读取分片前失败', () {
      for (final name in [
        'characters/manifest',
        'lore_extra/manifest',
        'story_index/manifest',
        'editor/material_index',
      ]) {
        writeJson(File('${assets.path}/$name.json'), {
          'version': 'v',
          'schema': 1,
          'formatVersion': 1,
          'characterArchiveVersion': name.startsWith('editor') ? 'old' : 'v',
        });
      }
      expect(
        () => verifyAssets(assets),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            '版本',
            contains('editor'),
          ),
        ),
      );
      writeJson(File('${assets.path}/editor/material_index.json'), {
        'schema': 1,
        'version': 'v',
        'characterArchiveVersion': 'v',
      });
      put(assets, 'characters/index.json', '{}');
      expect(
        () => verifyAssets(assets),
        throwsA(
          isA<FormatException>().having((e) => e.message, '哈希', contains('哈希')),
        ),
      );
    });
  });

  group('发布和中断恢复', () {
    const first = 'characters/index.json';
    const second = 'editor/material_index.json';
    const old = 'story_index/chunks/c_98.bin.gz';
    const extra = 'editor/curated.txt';
    setUp(() {
      put(assets, first, 'old');
      put(assets, old, 'obsolete');
      put(assets, extra, 'manual');
      put(stage, first, 'new');
      put(stage, second, 'added');
      put(work, 'snapshot.json', 'new');
      put(transaction.current, 'snapshot.json', 'old');
    });
    String text(Directory dir, String name) =>
        File('${dir.path}/$name').readAsStringSync();
    test('跨目录替换只处理生成文件并移除旧分片', () {
      transaction.publish(
        staging: stage,
        snapshot: work,
        original: inventory(assets),
        check: () {
          expect(text(assets, first), 'new');
          expect(text(assets, second), 'added');
          expect(inventory(assets), isNot(contains(old)));
        },
      );
      expect(text(assets, extra), 'manual');
      expect(text(transaction.current, 'snapshot.json'), 'new');
      expect(transaction.journal.existsSync(), isFalse);
    });
    test('末尾验证失败时恢复覆盖、删除和新增的文件以及输入快照', () {
      final original = inventory(assets);
      expect(
        () => transaction.publish(
          staging: stage,
          snapshot: work,
          original: original,
          check: () => throw StateError('模拟校验失败'),
        ),
        throwsStateError,
      );
      expect(inventory(assets), original);
      expect(text(transaction.current, 'snapshot.json'), 'old');
      expect(text(assets, extra), 'manual');
      expect(transaction.journal.existsSync(), isFalse);
    });
    test('中断后只恢复已替换的路径，可重复恢复', () {
      put(transaction.backup, first, 'old');
      put(assets, first, 'new');
      put(assets, second, 'added');
      writeJson(transaction.journal, {
        'files': {first: true, second: false, old: true},
        'current': true,
      });
      transaction.recover();
      transaction.recover();
      expect(text(assets, first), 'old');
      expect(text(assets, old), 'obsolete');
      expect(File('${assets.path}/$second').existsSync(), isFalse);
      expect(text(transaction.current, 'snapshot.json'), 'old');
    });
    test('正式文件在构建期间变化时拒绝覆盖', () {
      final original = inventory(assets);
      put(assets, first, 'user edit');
      expect(
        () => transaction.publish(
          staging: stage,
          snapshot: work,
          original: original,
          check: () {},
        ),
        throwsFormatException,
      );
      expect(text(assets, first), 'user edit');
    });
  });
}
