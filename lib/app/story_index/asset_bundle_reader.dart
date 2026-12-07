import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;

import 'story_search_engine.dart';

/// 从随应用打包的 `assets/story_index/` 读取索引分片。
class AssetBundleStoryIndexReader implements StoryIndexReader {
  AssetBundleStoryIndexReader({
    AssetBundle? bundle,
    this.prefix = 'assets/story_index',
  }) : _bundle = bundle ?? rootBundle;

  final AssetBundle _bundle;
  final String prefix;

  String _pad(int value) => value.toString().padLeft(2, '0');

  Future<Uint8List> _load(String path) async {
    final data = await _bundle.load(path);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  @override
  Future<Uint8List> readMetaCompressed() => _load('$prefix/meta.json.gz');

  @override
  Future<Uint8List> readPostingBucketCompressed(int bucketId) =>
      _load('$prefix/postings/b_${_pad(bucketId)}.bin.gz');

  @override
  Future<Uint8List> readChunkCompressed(int chunkId) =>
      _load('$prefix/chunks/c_${_pad(chunkId)}.bin.gz');
}
