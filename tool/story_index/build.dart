import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/story_player/script.dart';

const _help = '''全量剧情全文索引离线构建工具
dart run tool/story_index/build.dart [选项]
  --cache DIR              下载缓存目录，默认 .cache/character-archive
  --stories-cache DIR      剧情脚本目录，默认 <cache>/stories
  --characters-index FILE  人物索引路径，默认 assets/characters/index.json
  --npc-extra FILE         NPC 合并表路径，默认 tool/data/npc_extra.json
  --out DIR                输出目录，默认 build/story-index
  --bundle DIR             构建成功后同步覆盖到指定打包目录（如 assets/story_index）
  --per-chunk N            每个文本分片包含的幕数，默认 24
  --buckets N              倒排桶数量，默认 32
  --concurrency N          联网增量同步脚本的并发数（1-16），默认 8
  --sync                   联网刷新最新 story_review_table.json 并增量下载新增脚本
  --limit N                仅构建前 N 篇（调试用）
  --strict                 任意目录脚本缺失或解析失败时返回非零退出码
  --help                   显示帮助
''';

class StoryIndexBuildOptions {
  StoryIndexBuildOptions(List<String> args) {
    for (var i = 0; i < args.length; i++) {
      final key = args[i];
      if (key == '--help' || key == '--strict' || key == '--sync') {
        flags.add(key);
      } else if ([
        '--cache',
        '--stories-cache',
        '--characters-index',
        '--npc-extra',
        '--out',
        '--bundle',
        '--per-chunk',
        '--buckets',
        '--concurrency',
        '--limit',
      ].contains(key)) {
        if (++i >= args.length || args[i].startsWith('--')) {
          throw FormatException('$key 缺少参数');
        }
        values[key] = args[i];
      } else {
        throw FormatException('未知选项：$key');
      }
    }
  }

  final Map<String, String> values = {};
  final Set<String> flags = {};

  bool get help => flags.contains('--help');
  bool get strict => flags.contains('--strict');
  bool get sync => flags.contains('--sync');
  String get cache => values['--cache'] ?? '.cache/character-archive';
  String get storiesCache => values['--stories-cache'] ?? '$cache/stories';
  String get charactersIndex =>
      values['--characters-index'] ?? 'assets/characters/index.json';
  String get npcExtra => values['--npc-extra'] ?? 'tool/data/npc_extra.json';
  String get out => values['--out'] ?? 'build/story-index';
  String? get bundle => values['--bundle'];
  int get perChunk =>
      int.parse(values['--per-chunk'] ?? '$defaultStoriesPerChunk');
  int get buckets =>
      int.parse(values['--buckets'] ?? '$defaultPostingBucketCount');
  int get concurrency =>
      int.parse(values['--concurrency'] ?? '8').clamp(1, 16);
  int? get limit =>
      values['--limit'] == null ? null : int.parse(values['--limit']!);
}

String _normalizeSpeakerKey(String value) =>
    value.trim().replaceAll('（', '(').replaceAll('）', ')');

/// 从已验收的人物档案索引与 npc_extra 加载「说话人称呼 -> 人物 ID」映射。
Future<Map<String, String>> loadSpeakerPersonMap(
  File charactersIndexFile,
  File npcExtraFile,
) async {
  final map = <String, String>{};
  void register(String raw, String personId) {
    final key = _normalizeSpeakerKey(raw);
    if (key.isEmpty) return;
    map.putIfAbsent(key, () => personId);
  }

  if (await charactersIndexFile.exists()) {
    final decoded =
        jsonDecode(await charactersIndexFile.readAsString())
            as Map<String, dynamic>;
    final people = decoded['people'] as List<dynamic>? ?? const [];
    for (final item in people) {
      final person = item as Map<String, dynamic>;
      final id = person['id'] as String? ?? '';
      if (id.isEmpty) continue;
      register(person['name'] as String? ?? '', id);
      for (final alias in (person['aliases'] as List<dynamic>? ?? const [])) {
        if (alias is String) register(alias, id);
      }
      for (final form in (person['forms'] as List<dynamic>? ?? const [])) {
        if (form is Map<String, dynamic>) {
          register(form['name'] as String? ?? '', id);
        }
      }
    }
  }

  if (await npcExtraFile.exists()) {
    final decoded =
        jsonDecode(await npcExtraFile.readAsString()) as Map<String, dynamic>;
    for (final entry in decoded.entries) {
      final spec = entry.value;
      if (spec is! Map<String, dynamic>) continue;
      final mergeInto = spec['mergeInto'] as String?;
      if (mergeInto != null && mergeInto.isNotEmpty) {
        register(entry.key, mergeInto);
      }
    }
  }
  return map;
}

/// 从已解析脚本中提取全部可检索文本行。
List<ExtractedLine> extractIndexableLines(StoryScript script) {
  final lines = <ExtractedLine>[];
  for (var index = 0; index < script.commands.length; index++) {
    final cmd = script.commands[index];
    switch (cmd.tag) {
      case 'dialogue':
        final text = cleanStoryText(cmd.text);
        if (text.isEmpty) continue;
        final speaker = _normalizeSpeakerKey(cmd.value('name'));
        lines.add(
          ExtractedLine(
            commandIndex: index,
            line: cmd.line,
            type: speaker.isEmpty
                ? StoryLineType.narration
                : StoryLineType.dialogue,
            speaker: speaker,
            text: text,
          ),
        );
      case 'decision':
        final options = cmd.value('options');
        if (options.isEmpty) continue;
        for (final part in options.split(';')) {
          final text = cleanStoryText(part);
          if (text.isEmpty) continue;
          lines.add(
            ExtractedLine(
              commandIndex: index,
              line: cmd.line,
              type: StoryLineType.decision,
              speaker: '',
              text: text,
            ),
          );
        }
      case 'subtitle':
        final text = cleanStoryText(cmd.value('text'));
        if (text.isEmpty) continue;
        lines.add(
          ExtractedLine(
            commandIndex: index,
            line: cmd.line,
            type: StoryLineType.subtitle,
            speaker: '',
            text: text,
          ),
        );
      case 'sticker':
        final text = cleanStoryText(cmd.value('text'));
        if (text.isEmpty) continue;
        lines.add(
          ExtractedLine(
            commandIndex: index,
            line: cmd.line,
            type: StoryLineType.sticker,
            speaker: '',
            text: text,
          ),
        );
    }
  }
  return lines;
}

class ExtractedLine {
  const ExtractedLine({
    required this.commandIndex,
    required this.line,
    required this.type,
    required this.speaker,
    required this.text,
  });

  final int commandIndex;
  final int line;
  final StoryLineType type;
  final String speaker;
  final String text;
}

class _CatalogStoryEntry {
  const _CatalogStoryEntry({
    required this.path,
    required this.groupType,
    required this.chapter,
    required this.code,
    required this.name,
    required this.tag,
  });

  final String path;
  final String groupType;
  final String chapter;
  final String code;
  final String name;
  final String tag;
}

List<_CatalogStoryEntry> _parseStoryReviewTable(Map<String, dynamic> source) {
  final seen = <String>{};
  final entries = <_CatalogStoryEntry>[];
  for (final value in source.values) {
    if (value is! Map<String, dynamic>) continue;
    final groupType = value['entryType'] as String? ?? '';
    final chapter = value['name'] as String? ?? '';
    final infos = value['infoUnlockDatas'] as List<dynamic>? ?? const [];
    for (final info in infos) {
      if (info is! Map<String, dynamic>) continue;
      final path = info['storyTxt'] as String? ?? '';
      if (path.isEmpty || !seen.add(path)) continue;
      entries.add(
        _CatalogStoryEntry(
          path: path,
          groupType: groupType,
          chapter: chapter,
          code: info['storyCode'] as String? ?? '',
          name: info['storyName'] as String? ?? '',
          tag: info['avgTag'] as String? ?? '',
        ),
      );
    }
  }
  return entries;
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}

final _reviewTableUris = [
  Uri.parse(
    'https://torappu.prts.wiki/gamedata/latest/excel/story_review_table.json',
  ),
  Uri.parse(
    'https://cdn.jsdelivr.net/gh/yuanyan3060/ArknightsGameResource@main/gamedata/excel/story_review_table.json',
  ),
  Uri.parse(
    'https://raw.githubusercontent.com/yuanyan3060/ArknightsGameResource/main/gamedata/excel/story_review_table.json',
  ),
];

final _storyBases = [
  Uri.parse('https://torappu.prts.wiki/gamedata/latest/story/'),
  Uri.parse(
    'https://cdn.jsdelivr.net/gh/yuanyan3060/ArknightsGameResource@main/gamedata/story/',
  ),
  Uri.parse(
    'https://raw.githubusercontent.com/yuanyan3060/ArknightsGameResource/main/gamedata/story/',
  ),
];

Future<List<int>> _downloadBytes(
  http.Client client,
  List<Uri> candidates, {
  required bool expectJson,
}) async {
  Object? lastError;
  for (final uri in candidates) {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final response = await client
            .get(uri, headers: {'User-Agent': 'ArkArchive-StoryIndex/1.0'})
            .timeout(const Duration(seconds: 30));
        if (response.statusCode == 404) {
          lastError = HttpException('HTTP 404', uri: uri);
          break;
        }
        if (response.statusCode != 200) {
          throw HttpException('HTTP ${response.statusCode}', uri: uri);
        }
        final text = utf8
            .decode(response.bodyBytes)
            .replaceFirst('\uFEFF', '')
            .trim();
        if (text.isEmpty || text.startsWith('<')) {
          throw FormatException('上游返回空内容或 HTML：$uri');
        }
        if (expectJson) jsonDecode(text);
        return response.bodyBytes;
      } on Exception catch (error) {
        lastError = error;
        if (attempt < 2) {
          await Future<void>.delayed(
            Duration(milliseconds: 300 * (attempt + 1)),
          );
        }
      }
    }
  }
  throw StateError('下载失败：${candidates.first}；$lastError');
}

Future<void> _atomicWriteBytes(File target, List<int> bytes) async {
  await target.parent.create(recursive: true);
  final tmp = File('${target.path}.tmp');
  await tmp.writeAsBytes(bytes, flush: true);
  if (await target.exists()) await target.delete();
  await tmp.rename(target.path);
}

Future<void> _syncLatestScripts(
  StoryIndexBuildOptions options,
  File tableFile,
) async {
  final client = http.Client();
  try {
    stdout.writeln('联网刷新最新 story_review_table.json…');
    final tableBytes = await _downloadBytes(
      client,
      _reviewTableUris,
      expectJson: true,
    );
    await _atomicWriteBytes(tableFile, tableBytes);

    final reviewTable =
        jsonDecode(utf8.decode(tableBytes)) as Map<String, dynamic>;
    var entries = _parseStoryReviewTable(reviewTable);
    if (options.limit != null && options.limit! < entries.length) {
      entries = entries.sublist(0, options.limit!);
    }

    final missing = <_CatalogStoryEntry>[];
    for (final entry in entries) {
      if (!await File('${options.storiesCache}/${entry.path}.txt').exists()) {
        missing.add(entry);
      }
    }
    stdout.writeln(
      '目录共 ${entries.length} 篇，本地已缓存 ${entries.length - missing.length} 篇，'
      '待增量下载 ${missing.length} 篇…',
    );
    if (missing.isEmpty) return;

    var next = 0;
    var downloaded = 0;
    var failed = 0;
    await Future.wait([
      for (var w = 0; w < options.concurrency; w++)
        () async {
          while (next < missing.length) {
            final entry = missing[next++];
            try {
              final bytes = await _downloadBytes(
                client,
                _storyBases.map((b) => b.resolve('${entry.path}.txt')).toList(),
                expectJson: false,
              );
              await _atomicWriteBytes(
                File('${options.storiesCache}/${entry.path}.txt'),
                bytes,
              );
              downloaded++;
            } on Object catch (error) {
              failed++;
              stderr.writeln('下载失败 ${entry.path}：$error');
            }
          }
        }(),
    ]);
    stdout.writeln('增量下载完成：成功 $downloaded 篇，失败 $failed 篇。');
  } finally {
    client.close();
  }
}

Future<void> _copyDirectory(Directory source, Directory target) async {
  if (await target.exists()) {
    await target.delete(recursive: true);
  }
  await target.create(recursive: true);
  await for (final entity in source.list(recursive: true, followLinks: false)) {
    final relative = entity.path
        .substring(source.path.length)
        .replaceFirst(RegExp(r'^[/\\]'), '');
    if (entity is Directory) {
      await Directory('${target.path}/$relative').create(recursive: true);
    } else if (entity is File) {
      final dest = File('${target.path}/$relative');
      await dest.parent.create(recursive: true);
      await entity.copy(dest.path);
    }
  }
}

Future<String?> _readCharacterArchiveVersion(File charactersIndexFile) async {
  if (await charactersIndexFile.exists()) {
    try {
      final decoded = jsonDecode(await charactersIndexFile.readAsString());
      if (decoded is Map<String, dynamic>) {
        final version = (decoded['version'] as String? ?? '').trim();
        if (version.isNotEmpty) return version;
      }
    } catch (_) {}
  }
  final manifestFile = File('${charactersIndexFile.parent.path}/manifest.json');
  if (await manifestFile.exists()) {
    try {
      final decoded = jsonDecode(await manifestFile.readAsString());
      if (decoded is Map<String, dynamic>) {
        final version = (decoded['version'] as String? ?? '').trim();
        if (version.isNotEmpty) return version;
      }
    } catch (_) {}
  }
  return null;
}

Future<int> runBuild(StoryIndexBuildOptions options) async {
  final watch = Stopwatch()..start();
  final tableFile = File('${options.cache}/story_review_table.json');
  if (options.sync) {
    await _syncLatestScripts(options, tableFile);
  }
  if (!await tableFile.exists()) {
    stderr.writeln('缺少剧情目录缓存：${tableFile.path}');
    return 1;
  }

  final reviewTable =
      jsonDecode(await tableFile.readAsString()) as Map<String, dynamic>;
  var catalogEntries = _parseStoryReviewTable(reviewTable);
  if (options.limit != null && options.limit! < catalogEntries.length) {
    catalogEntries = catalogEntries.sublist(0, options.limit!);
  }

  final charactersIndexFile = File(options.charactersIndex);
  final characterArchiveVersion = await _readCharacterArchiveVersion(
    charactersIndexFile,
  );
  final speakerPersonMap = await loadSpeakerPersonMap(
    charactersIndexFile,
    File(options.npcExtra),
  );

  final speakerDict = <String, int>{};
  final speakers = <SpeakerEntry>[];
  int internSpeaker(String rawName) {
    if (rawName.isEmpty) return -1;
    final existing = speakerDict[rawName];
    if (existing != null) return existing;
    final id = speakers.length;
    speakerDict[rawName] = id;
    speakers.add(
      SpeakerEntry(
        id: id,
        rawName: rawName,
        personId: speakerPersonMap[rawName],
      ),
    );
    return id;
  }

  final storiesMeta = <IndexedStoryMeta>[];
  final chunkBuckets = <int, List<IndexedStoryBlock>>{};
  final postings = <String, List<int>>{};
  final personStories = <String, List<int>>{};
  final missingScripts = <String>[];
  final failedScripts = <String, String>{};

  var rawScriptBytesTotal = 0;
  var extractedTextBytesTotal = 0;
  var totalLines = 0;
  var namedLines = 0;
  var attributedLines = 0;
  final lineTypeCounts = <StoryLineType, int>{
    for (final t in StoryLineType.values) t: 0,
  };

  for (final entry in catalogEntries) {
    final scriptFile = File('${options.storiesCache}/${entry.path}.txt');
    if (!await scriptFile.exists()) {
      missingScripts.add(entry.path);
      continue;
    }
    try {
      final bytes = await scriptFile.readAsBytes();
      rawScriptBytesTotal += bytes.length;
      final scriptHash = sha256.convert(bytes).toString();
      final script = StoryScript.parse(utf8.decode(bytes));
      final extracted = extractIndexableLines(script);

      final storyId = storiesMeta.length;
      final chunkId = storyId ~/ options.perChunk;
      final indexedLines = <IndexedLine>[];
      final storyTokens = <String>{};
      final storyPersons = <String>{};

      for (final item in extracted) {
        final speakerId = internSpeaker(item.speaker);
        if (speakerId >= 0) {
          namedLines++;
          final pid = speakers[speakerId].personId;
          if (pid != null) {
            attributedLines++;
            storyPersons.add(pid);
          }
        }
        lineTypeCounts[item.type] = lineTypeCounts[item.type]! + 1;
        extractedTextBytesTotal += utf8.encode(item.text).length;
        storyTokens.addAll(tokenizeForIndex(item.text));
        indexedLines.add(
          IndexedLine(
            commandIndex: item.commandIndex,
            line: item.line,
            type: item.type,
            speakerId: speakerId,
            text: item.text,
          ),
        );
      }

      for (final token in storyTokens) {
        postings.putIfAbsent(token, () => []).add(storyId);
      }
      for (final pid in storyPersons) {
        personStories.putIfAbsent(pid, () => []).add(storyId);
      }

      totalLines += indexedLines.length;
      storiesMeta.add(
        IndexedStoryMeta(
          storyId: storyId,
          path: entry.path,
          groupType: entry.groupType,
          chapter: entry.chapter,
          code: entry.code,
          name: entry.name,
          tag: entry.tag,
          scriptHash: scriptHash,
          chunkId: chunkId,
          lineCount: indexedLines.length,
        ),
      );
      chunkBuckets
          .putIfAbsent(chunkId, () => [])
          .add(IndexedStoryBlock(storyId: storyId, lines: indexedLines));
    } on Object catch (error) {
      failedScripts[entry.path] = error.toString();
    }
  }

  if (options.strict &&
      (missingScripts.isNotEmpty || failedScripts.isNotEmpty)) {
    stderr.writeln(
      '严格模式构建失败：缺失 ${missingScripts.length} 篇，解析失败 ${failedScripts.length} 篇。',
    );
    return 1;
  }

  // 写出输出目录（使用 gzip level 9 压缩）。
  final outDir = Directory(options.out);
  if (await outDir.exists()) {
    await outDir.delete(recursive: true);
  }
  final chunksDir = Directory('${outDir.path}/chunks');
  final postingsDir = Directory('${outDir.path}/postings');
  await chunksDir.create(recursive: true);
  await postingsDir.create(recursive: true);

  final codec = GZipCodec(level: 9);
  final manifestFiles = <String, Map<String, dynamic>>{};

  String pad(int n) => n.toString().padLeft(2, '0');

  // 1. 写出文本分片。
  var chunksRawTotal = 0;
  var chunksGzTotal = 0;
  final sortedChunkIds = chunkBuckets.keys.toList()..sort();
  for (final chunkId in sortedChunkIds) {
    final raw = encodeStoryChunk(chunkBuckets[chunkId]!);
    final compressed = codec.encode(raw);
    chunksRawTotal += raw.length;
    chunksGzTotal += compressed.length;
    final rel = 'chunks/c_${pad(chunkId)}.bin.gz';
    await File('${outDir.path}/$rel').writeAsBytes(compressed, flush: true);
    manifestFiles[rel] = {
      'size': compressed.length,
      'rawSize': raw.length,
      'sha256': sha256.convert(compressed).toString(),
    };
  }

  // 2. 写出倒排桶。
  final bucketedPostings = <int, Map<String, List<int>>>{
    for (var b = 0; b < options.buckets; b++) b: <String, List<int>>{},
  };
  var totalPostingEntries = 0;
  for (final entry in postings.entries) {
    final bucketId = postingBucketOf(entry.key, options.buckets);
    bucketedPostings[bucketId]![entry.key] = entry.value;
    totalPostingEntries += entry.value.length;
  }

  var postingsRawTotal = 0;
  var postingsGzTotal = 0;
  for (var b = 0; b < options.buckets; b++) {
    final raw = encodePostingBucket(bucketedPostings[b]!);
    final compressed = codec.encode(raw);
    postingsRawTotal += raw.length;
    postingsGzTotal += compressed.length;
    final rel = 'postings/b_${pad(b)}.bin.gz';
    await File('${outDir.path}/$rel').writeAsBytes(compressed, flush: true);
    manifestFiles[rel] = {
      'size': compressed.length,
      'rawSize': raw.length,
      'sha256': sha256.convert(compressed).toString(),
    };
  }

  // 3. 写出元数据。
  final meta = StoryIndexMeta(
    version: storyIndexFormatVersion,
    bucketCount: options.buckets,
    storiesPerChunk: options.perChunk,
    stories: storiesMeta,
    speakers: speakers,
    personStories: personStories,
  );
  final metaRaw = utf8.encode(jsonEncode(meta.toJson()));
  final metaGz = codec.encode(metaRaw);
  await File('${outDir.path}/meta.json.gz').writeAsBytes(metaGz, flush: true);
  manifestFiles['meta.json.gz'] = {
    'size': metaGz.length,
    'rawSize': metaRaw.length,
    'sha256': sha256.convert(metaGz).toString(),
  };

  final totalGzBytes = metaGz.length + chunksGzTotal + postingsGzTotal;
  watch.stop();

  final manifest = {
    'formatVersion': storyIndexFormatVersion,
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'characterArchiveVersion': ?characterArchiveVersion,
    'buildElapsedMs': watch.elapsedMilliseconds,
    'coverage': {
      'catalogStories': catalogEntries.length,
      'indexedStories': storiesMeta.length,
      'missingScripts': missingScripts.length,
      'failedScripts': failedScripts.length,
    },
    'statistics': {
      'totalLines': totalLines,
      'lineTypes': {
        for (final entry in lineTypeCounts.entries)
          entry.key.name: entry.value,
      },
      'uniqueSpeakers': speakers.length,
      'namedLines': namedLines,
      'attributedLines': attributedLines,
      'attributionRate': namedLines == 0 ? 0.0 : attributedLines / namedLines,
      'uniqueTokens': postings.length,
      'totalPostingEntries': totalPostingEntries,
      'chunkCount': sortedChunkIds.length,
      'bucketCount': options.buckets,
    },
    'sizes': {
      'rawScriptsBytes': rawScriptBytesTotal,
      'extractedTextUtf8Bytes': extractedTextBytesTotal,
      'metaRawBytes': metaRaw.length,
      'metaGzBytes': metaGz.length,
      'chunksRawBytes': chunksRawTotal,
      'chunksGzBytes': chunksGzTotal,
      'postingsRawBytes': postingsRawTotal,
      'postingsGzBytes': postingsGzTotal,
      'totalPackagedBytes': totalGzBytes,
    },
    'files': manifestFiles,
  };

  await File('${outDir.path}/manifest.json').writeAsString(
    '${const JsonEncoder.withIndent('  ').convert(manifest)}\n',
  );

  stdout.writeln('=== 全量剧情索引构建完成 (${watch.elapsedMilliseconds} ms) ===');
  stdout.writeln(
    '覆盖篇数：${storiesMeta.length}/${catalogEntries.length}'
    '（本地缺失 ${missingScripts.length}，解析失败 ${failedScripts.length}）',
  );
  stdout.writeln(
    '总可检索行数：$totalLines（对白 ${lineTypeCounts[StoryLineType.dialogue]}，'
    '旁白 ${lineTypeCounts[StoryLineType.narration]}，'
    '选项 ${lineTypeCounts[StoryLineType.decision]}，'
    '字幕 ${lineTypeCounts[StoryLineType.subtitle]}，'
    '贴纸 ${lineTypeCounts[StoryLineType.sticker]}）',
  );
  stdout.writeln(
    '说话人词典：${speakers.length} 个称呼；具名台词归属率：'
    '${namedLines == 0 ? '0.0' : (attributedLines * 100 / namedLines).toStringAsFixed(2)}%',
  );
  stdout.writeln(
    '倒排词元：${postings.length} 个唯一 token，共 $totalPostingEntries 条幕次倒排项',
  );
  stdout.writeln('--- 体积明细 ---');
  stdout.writeln('原始脚本总计：      ${_formatBytes(rawScriptBytesTotal)}');
  stdout.writeln('清洗后纯文本 UTF-8：${_formatBytes(extractedTextBytesTotal)}');
  stdout.writeln(
    '元数据 (meta)：     ${_formatBytes(metaGz.length)}（未压缩 ${_formatBytes(metaRaw.length)}）',
  );
  stdout.writeln(
    '文本分片 (${sortedChunkIds.length} 块)：  ${_formatBytes(chunksGzTotal)}（未压缩 ${_formatBytes(chunksRawTotal)}）',
  );
  stdout.writeln(
    '倒排桶 (${options.buckets} 桶)：    ${_formatBytes(postingsGzTotal)}（未压缩 ${_formatBytes(postingsRawTotal)}）',
  );
  stdout.writeln(
    '索引包总体积：      ${_formatBytes(totalGzBytes)}'
    '（相对原始脚本 ${(totalGzBytes * 100 / rawScriptBytesTotal).toStringAsFixed(1)}%）',
  );

  if (options.bundle != null && options.bundle!.isNotEmpty) {
    final bundleDir = Directory(options.bundle!);
    await _copyDirectory(outDir, bundleDir);
    stdout.writeln('已同步打包至：${bundleDir.path}');
  }

  return 0;
}

Future<void> main(List<String> args) async {
  try {
    final options = StoryIndexBuildOptions(args);
    if (options.help) {
      stdout.write(_help);
      return;
    }
    exitCode = await runBuild(options);
  } on FormatException catch (error) {
    stderr.writeln('参数错误：${error.message}');
    stdout.write(_help);
    exitCode = 2;
  }
}
