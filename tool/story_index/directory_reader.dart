import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/app/story_index/story_search_engine.dart';

/// 基于本地目录的索引读取实现（用于 CLI 基准测试与离线验收）。
class DirectoryStoryIndexReader implements StoryIndexReader {
  DirectoryStoryIndexReader(this.directory);
  final Directory directory;

  String _pad(int value) => value.toString().padLeft(2, '0');

  @override
  Future<Uint8List> readMetaCompressed() =>
      File('${directory.path}/meta.json.gz').readAsBytes();

  @override
  Future<Uint8List> readPostingBucketCompressed(int bucketId) =>
      File('${directory.path}/postings/b_${_pad(bucketId)}.bin.gz')
          .readAsBytes();

  @override
  Future<Uint8List> readChunkCompressed(int chunkId) =>
      File('${directory.path}/chunks/c_${_pad(chunkId)}.bin.gz').readAsBytes();
}
