import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../character_index/build.dart' as characters;
import '../character_index/bundle.dart';
import '../editor_materials/build.dart' as editor;
import '../story_index/build.dart' as story;
import 'publish.dart';
import 'remote_verify.dart';
import 'snapshot.dart';
import 'verify.dart';

const usage = '''
在仓库根目录运行 dart tool/build_assets.dart [模式] [选项]
  --verify-only    离线检查随包资源，不写文件（默认）
  --offline        从已验收快照或旧缓存重建
  --sync           更新上游表，复用已有脚本与图片校验结果
  --refresh        从空缓存抓取全部数据并重建
  --verify-remote  独立探测随包资源链接，写入远程检查报告
  --full           扩大在线探测范围至全部图片和联动语音
  --dry-run        完成构建及验收但不发布，单独使用等同 --offline --dry-run
  --recover        恢复一次被中断的发布
''';

class Options {
  Options(List<String> args) {
    final modes = args
        .where((v) => !['--dry-run', '--full'].contains(v))
        .toList();
    dryRun = args.contains('--dry-run');
    full = args.contains('--full');
    if (modes.length > 1) throw const FormatException('只能指定一个模式');
    mode = modes.firstOrNull ?? (dryRun ? '--offline' : '--verify-only');
    if (![
          '--verify-only',
          '--verify-remote',
          '--recover',
          '--offline',
          '--sync',
          '--refresh',
        ].contains(mode) ||
        (dryRun && build == null) ||
        full && !online) {
      throw FormatException('无效参数 ${args.join(" ")}\n$usage');
    }
  }
  late final String mode;
  late final bool full, dryRun;
  bool get online => ['--verify-remote', '--sync', '--refresh'].contains(mode);
  BuildMode? get build =>
      BuildMode.values.where((m) => '--${m.name}' == mode).firstOrNull;
}

void _printSummary(AssetSummary summary) {
  stdout.writeln('版本 ${jsonEncode(summary.versions)}');
  stdout.writeln('统计 ${jsonEncode(summary.counts)}');
  for (final warning in summary.warnings) {
    stdout.writeln('提示 $warning');
  }
}

/// 若只有生成时间或耗时不同，保留整批旧元数据，避免无意义的 Git 差异。
void _preserveMetadata(Directory assets, Directory stage) {
  const files = [
    'characters/index.json',
    'characters/manifest.json',
    'lore_extra/manifest.json',
    'story_index/manifest.json',
  ];
  for (final path in files) {
    Json stable(Directory root) => readJson('${root.path}/$path')
      ..remove('generatedAt')
      ..remove('buildElapsedMs')
      ..remove('indexSha256');
    if (jsonEncode(stable(assets)) != jsonEncode(stable(stage))) return;
  }
  for (final path in files) {
    File('${assets.path}/$path').copySync('${stage.path}/$path');
  }
}

Future<void> _checkQueries(Directory stage) async {
  final process = await Process.start(
    'flutter',
    [
      'test',
      '--no-pub',
      '-r',
      'expanded',
      '--dart-define=ARK_ASSET_STAGE=${stage.absolute.path}',
      'test/tool/asset_query_contract_test.dart',
    ],
    runInShell: Platform.isWindows,
    mode: ProcessStartMode.inheritStdio,
  );
  if (await process.exitCode != 0) throw StateError('共享考据工具验收失败');
}

class AssetPipeline {
  final assets = Directory('assets');
  final cache = Directory('.cache/assets');
  final output = Directory('build/assets');
  late final publication = AssetPublication(assets, cache);
  File report(String name) => File('${output.path}/reports/$name.json');

  Future<void> run(Options options) async {
    require(
      File('tool/build_assets.dart').existsSync() &&
          File('pubspec.yaml').existsSync(),
      '请在仓库根目录运行',
    );
    if (options.mode == '--verify-only') {
      require(!publication.journal.existsSync(), '上次发布中断，请先执行 --recover');
      _printSummary(verifyAssets(assets));
      return;
    }
    cache.createSync(recursive: true);
    final lock = File('${cache.path}/pipeline.lock')
        .openSync(mode: FileMode.append);
    final client = http.Client();
    try {
      lock.lockSync(FileLock.exclusive);
      if (options.mode == '--recover') {
        publication.recover();
        _printSummary(verifyAssets(assets));
        return;
      }
      if (options.dryRun || options.mode == '--verify-remote') {
        require(!publication.journal.existsSync(), '上次发布中断，请先执行 --recover');
      } else {
        publication.recover();
      }
      final state = <String, dynamic>{
        'mode': options.mode,
        'dryRun': options.dryRun,
      };
      try {
        if (options.mode == '--verify-remote') {
          verifyAssets(assets);
          await _remote(client, assets, options.full);
        } else {
          await _build(options, client, state);
        }
        state['status'] = options.dryRun ? 'preview' : 'passed';
      } catch (error) {
        state['status'] = 'failed';
        state['error'] = error.toString();
        rethrow;
      } finally {
        writeJson(
          report(options.mode == '--verify-remote' ? 'health' : 'result'),
          state,
        );
      }
    } finally {
      client.close();
      lock.closeSync();
    }
  }

  Future<void> _remote(
    http.Client client,
    Directory root,
    bool full, {
    Directory? previous,
  }) async {
    final data = await verifyRemote(
      root,
      client,
      previous: previous,
      full: full,
    );
    writeJson(report('remote'), data);
    stdout.writeln('联网探测 ${data["checked"]}，${data["summary"]}');
    if ((data['failures'] as List).isNotEmpty) {
      throw StateError('远程检查异常，详见 ${report("remote").path}');
    }
  }

  Future<void> _build(Options options, http.Client client, Json state) async {
    final original = inventory(assets);
    AssetSummary? before;
    try {
      before = verifyAssets(assets);
    } on Object catch (error) {
      stdout.writeln('旧产物未通过验收，将全量重建 $error');
      state['previousError'] = error.toString();
    }
    final mode = options.build!;
    final work = Directory('${cache.path}/work');
    prepareInputs(work, publication.current, mode);
    final stage = Directory('${output.path}/staging');
    if (stage.existsSync()) stage.deleteSync(recursive: true);
    stage.createSync(recursive: true);
    final archive = Directory('${output.path}/archive');
    final charDir = Directory('${stage.path}/characters');
    final dataDir = Directory('${work.path}/data');
    final shared = [
      '--cache',
      work.path,
      '--stories-cache',
      '${work.path}/stories',
    ];

    state['step'] = 'characters';
    final code = await characters.buildArchive(
      characters.BuildOptions([
        ...shared,
        '--out',
        archive.path,
        '--verify-art',
        if (mode == BuildMode.offline) '--offline',
      ]),
      client,
      dataDir: dataDir,
    );
    require(code == 0, '人物构建失败，详见 ${archive.path}-failed/report.json');
    final report1 = readJson('${archive.path}/report.json');
    final stats = report1['statistics'];
    require(
      report1['releaseReady'] == true &&
          stats['artVerification'] != null &&
          stats['loreExtra'] != null,
      '人物/扩展验收失败 ${report1["remainingGates"]}，详见 ${archive.path}/report.json',
    );
    await bundleArchive(archive, charDir);

    state['step'] = 'story_index';
    final storyCode = await story.runBuild(
      story.StoryIndexBuildOptions([
        ...shared,
        '--characters-index',
        '${charDir.path}/index.json',
        '--npc-extra',
        '${dataDir.path}/npc_extra.json',
        '--strict',
        '--out',
        '${stage.path}/story_index',
      ]),
    );
    require(storyCode == 0, '剧情索引构建失败');

    state['step'] = 'editor';
    final materials = await editor.buildEditorMaterials(
      editor.EditorMaterialsBuildOptions([
        ...shared,
        '--story-review',
        '${work.path}/story_review_table.json',
        '--characters-dir',
        charDir.path,
        '--data-dir',
        dataDir.path,
        '--out',
        '${stage.path}/editor',
        '--report-dir',
        '${output.path}/reports/editor',
        if (mode == BuildMode.offline) '--offline',
      ]),
      client,
    );
    require(
      materials.exitCode == 0 &&
          materials.report['stories']['scanned'] == stats['scannedStories'],
      '素材索引未覆盖同一批剧情',
    );
    final snapshot = sealInputs(work, report1, materials.report);
    state['snapshotId'] = snapshot['snapshotId'];
    writeJson(report('snapshot'), snapshot);

    state['step'] = 'verify';
    final after = verifyAssets(stage, inputs: work);
    for (final e in after.scripts.entries) {
      require(
        snapshot['files']['stories/${e.key}.txt'] == e.value,
        '快照与剧情脚本不一致 ${e.key}',
      );
    }
    if (before != null) _preserveMetadata(assets, stage);
    final diff = after.changes(before ?? AssetSummary());
    final next = inventory(stage);
    diff['bytesBefore'] = original.keys.fold<int>(
      0,
      (n, p) => n + File('${assets.path}/$p').lengthSync(),
    );
    diff['bytesAfter'] = next.keys.fold<int>(
      0,
      (n, p) => n + File('${stage.path}/$p').lengthSync(),
    );
    diff['changedFiles'] = [
      for (final p in {...original.keys, ...next.keys})
        if (original[p] != next[p]) p,
    ];
    writeJson(report('changes'), diff);
    stdout.writeln(
      '变更文件 ${diff["changedFiles"].length}，数量下降项 ${diff["decreases"]}，详见 ${report("changes").path}',
    );
    _printSummary(after);
    state['step'] = 'queries';
    await _checkQueries(stage);
    if (options.online) {
      state['step'] = 'remote';
      await _remote(
        client,
        stage,
        options.full,
        previous: before == null ? null : assets,
      );
    }
    if (options.dryRun) {
      stdout.writeln('预览完成，未发布资源与快照');
      return;
    }
    state['step'] = 'publish';
    publication.publish(
      staging: stage,
      snapshot: work,
      original: original,
      check: () {
        verifyAssets(assets);
      },
    );
    stdout.writeln('已发布并复核随包资源，快照 ${state["snapshotId"]}');
  }
}
