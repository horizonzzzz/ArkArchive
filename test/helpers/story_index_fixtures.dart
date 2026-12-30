import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';

/// 内存中的剧情索引读取器，供测试用 gzip 索引夹具复用。
class MemoryStoryIndexReader implements StoryIndexReader {
  MemoryStoryIndexReader(
    this.metaGz,
    this.bucketsGz,
    this.chunksGz, {
    this.onChunkRead,
  });

  final Uint8List metaGz;
  final Map<int, Uint8List> bucketsGz;
  final Map<int, Uint8List> chunksGz;
  final void Function(int chunkId)? onChunkRead;

  @override
  Future<Uint8List> readMetaCompressed() async => metaGz;

  @override
  Future<Uint8List> readPostingBucketCompressed(int bucketId) async =>
      bucketsGz[bucketId]!;

  @override
  Future<Uint8List> readChunkCompressed(int chunkId) async {
    onChunkRead?.call(chunkId);
    return chunksGz[chunkId]!;
  }
}

/// 按元数据与剧情块生成 gzip 压缩索引与内存读取器。
MemoryStoryIndexReader buildTestStoryIndexReader({
  required StoryIndexMeta meta,
  required List<IndexedStoryBlock> blocks,
  void Function(int chunkId)? onChunkRead,
}) {
  final bucketCount = meta.bucketCount;
  final buckets = <int, Map<String, List<int>>>{
    for (var b = 0; b < bucketCount; b++) b: <String, List<int>>{},
  };
  for (final block in blocks) {
    final tokens = <String>{};
    for (final line in block.lines) {
      tokens.addAll(tokenizeForIndex(line.text));
    }
    for (final token in tokens) {
      buckets[postingBucketOf(token, bucketCount)]!
          .putIfAbsent(token, () => [])
          .add(block.storyId);
    }
  }
  final chunkBlocks = <int, List<IndexedStoryBlock>>{};
  for (final block in blocks) {
    final story = meta.stories.firstWhere((s) => s.storyId == block.storyId);
    chunkBlocks.putIfAbsent(story.chunkId, () => []).add(block);
  }
  return MemoryStoryIndexReader(
    Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(meta.toJson())))),
    {
      for (final entry in buckets.entries)
        entry.key: Uint8List.fromList(
          gzip.encode(encodePostingBucket(entry.value)),
        ),
    },
    {
      for (final entry in chunkBlocks.entries)
        entry.key: Uint8List.fromList(
          gzip.encode(encodeStoryChunk(entry.value)),
        ),
    },
    onChunkRead: onChunkRead,
  );
}

/// 直接打开一份内存剧情搜索索引。
Future<StorySearchEngine> openTestStorySearchEngine({
  required StoryIndexMeta meta,
  required List<IndexedStoryBlock> blocks,
  void Function(int chunkId)? onChunkRead,
}) =>
    StorySearchEngine.open(
      buildTestStoryIndexReader(
        meta: meta,
        blocks: blocks,
        onChunkRead: onChunkRead,
      ),
    );
