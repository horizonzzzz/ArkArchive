import 'dart:io';

import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';

import 'directory_reader.dart';

class _BenchmarkCase {
  const _BenchmarkCase(this.label, this.query);
  final String label;
  final StorySearchQuery query;
}

Future<void> main(List<String> args) async {
  final dirPath = args.isNotEmpty ? args.first : 'build/story-index';
  final dir = Directory(dirPath);
  if (!await dir.exists()) {
    stderr.writeln('索引目录不存在：$dirPath，请先运行 build.dart');
    exitCode = 1;
    return;
  }

  final openWatch = Stopwatch()..start();
  final reader = DirectoryStoryIndexReader(dir);
  final engine = await StorySearchEngine.open(reader);
  openWatch.stop();

  stdout.writeln(
    '引擎冷启动（加载 meta.json.gz）：${(openWatch.elapsedMicroseconds / 1000).toStringAsFixed(2)} ms'
    '（${engine.meta.stories.length} 篇，${engine.meta.speakers.length} 个说话人）',
  );
  stdout.writeln('');

  final cases = <_BenchmarkCase>[
    const _BenchmarkCase('高频词：源石', StorySearchQuery(rawQuery: '源石')),
    const _BenchmarkCase('高频词：罗德岛', StorySearchQuery(rawQuery: '罗德岛')),
    const _BenchmarkCase('中频专有名词：巴别塔', StorySearchQuery(rawQuery: '巴别塔')),
    const _BenchmarkCase('中频专有名词：卡兹戴尔', StorySearchQuery(rawQuery: '卡兹戴尔')),
    const _BenchmarkCase('中频专有名词：维什戴尔', StorySearchQuery(rawQuery: '维什戴尔')),
    const _BenchmarkCase('低频名台词：不能死在这里', StorySearchQuery(rawQuery: '死在这里')),
    const _BenchmarkCase('长精确短语："我不能……"', StorySearchQuery(rawQuery: '"我不能"')),
    const _BenchmarkCase('多词 AND：凯尔希 巴别塔', StorySearchQuery(rawQuery: '凯尔希 巴别塔')),
    const _BenchmarkCase('排除词：源石 -源石技艺', StorySearchQuery(rawQuery: '源石 -源石技艺')),
    const _BenchmarkCase('英文词：PRTS', StorySearchQuery(rawQuery: 'PRTS')),
    const _BenchmarkCase('单字母代号：W', StorySearchQuery(rawQuery: 'W')),
    const _BenchmarkCase(
      '人物+关键词：阿米娅 博士',
      StorySearchQuery(rawQuery: '博士', personId: 'op:char_002_amiya'),
    ),
    const _BenchmarkCase(
      '人物全量台词：凯尔希',
      StorySearchQuery(personId: 'op:char_003_kalts'),
    ),
    const _BenchmarkCase(
      '仅博士选项：同意',
      StorySearchQuery(rawQuery: '同意', lineTypes: {StoryLineType.decision}),
    ),
    const _BenchmarkCase(
      '单字无筛选兜底：死',
      StorySearchQuery(rawQuery: '死'),
    ),
    const _BenchmarkCase('无命中词：不存在的测试词组', StorySearchQuery(rawQuery: '不存在的测试词组')),
  ];

  stdout.writeln(
    '${'用例'.padRight(22)} | ${'冷查(ms)'.padLeft(8)} | ${'热查(ms)'.padLeft(8)} | '
    '${'读桶'.padLeft(4)} | ${'候选幕'.padLeft(6)} | ${'解压块'.padLeft(6)} | '
    '${'命中幕'.padLeft(6)} | ${'命中句'.padLeft(7)}',
  );
  stdout.writeln('-' * 92);

  for (final item in cases) {
    engine.clearCaches();
    final cold = await engine.search(item.query);
    final hot = await engine.search(item.query);
    final d = cold.diagnostics;
    final coldMs = (d.elapsedMicros / 1000).toStringAsFixed(2);
    final hotMs = (hot.diagnostics.elapsedMicros / 1000).toStringAsFixed(2);
    stdout.writeln(
      '${item.label.padRight(22)} | ${coldMs.padLeft(8)} | ${hotMs.padLeft(8)} | '
      '${'${d.bucketsLoaded}'.padLeft(4)} | ${'${d.candidateStories}'.padLeft(6)} | '
      '${'${d.chunksDecompressed}'.padLeft(6)} | ${'${d.matchedStories}'.padLeft(6)} | '
      '${'${d.matchedLines}'.padLeft(7)}'
      '${d.notice != null ? '  [${d.notice}]' : ''}',
    );
  }

  final rssMb = ProcessInfo.currentRss / (1024 * 1024);
  final maxRssMb = ProcessInfo.maxRss / (1024 * 1024);
  stdout.writeln('');
  stdout.writeln(
    '进程内存占用：当前 RSS ${rssMb.toStringAsFixed(1)} MB，峰值 MaxRSS ${maxRssMb.toStringAsFixed(1)} MB',
  );
}
