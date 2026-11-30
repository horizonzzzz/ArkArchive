import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:arknights_story_player/story_player/data/file_cache.dart';

class MemoryCache extends FileCache {
  /// 共享层：设置、目录与表格等全局资源（兼容旧版按 URI 平铺存放的语义）。
  final Map<Uri, Uint8List> data = {};

  /// 每个剧情的独立层。
  final Map<String, Map<Uri, Uint8List>> stories = {};

  /// 供断言读取某剧情目录下的素材。
  Map<Uri, Uint8List> storyData(String story) => stories[story] ?? const {};

  @override
  Future<void> clear({Set<Uri> keep = const {}}) async {
    data.removeWhere((uri, _) => !keep.contains(uri));
    stories.clear();
  }

  @override
  Future<void> delete(Uri uri, {String? story}) async {
    if (story == null) {
      data.remove(uri);
    } else {
      stories[story]?.remove(uri);
    }
  }

  @override
  Future<void> deleteStory(String story) async {
    stories.remove(story);
  }

  @override
  Future<int> size() async {
    var bytes = 0;
    for (final layer in [data, ...stories.values]) {
      for (final chunk in layer.values) {
        bytes += chunk.length;
      }
    }
    return bytes;
  }

  @override
  Future<String?> location() async => null;

  @override
  Future<Uint8List?> read(
    Uri uri, {
    String? story,
    bool allowShared = true,
  }) async =>
      stories[story]?[uri] ?? (story == null || allowShared ? data[uri] : null);

  @override
  Future<void> write(Uri uri, Uint8List bytes, {String? story}) async {
    (story == null ? data : stories.putIfAbsent(story, () => {}))[uri] = bytes;
  }

  @override
  Future<int?> sizeOf(Uri uri, {String? story}) async =>
      (stories[story]?[uri] ?? (story == null ? null : data[uri]))?.length;

  @override
  Future<Uri> playableUri(Uri uri, {String? story}) async => uri;
}

class AbortAwareClient extends http.BaseClient {
  final started = Completer<void>();
  bool aborted = false;
  var requests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (++requests > 1) return http.StreamedResponse(Stream.value([1, 2]), 200);
    started.complete();
    await (request as http.AbortableRequest).abortTrigger;
    aborted = true;
    throw http.RequestAbortedException(request.url);
  }
}

class FailingCache extends MemoryCache {
  @override
  Future<void> write(Uri uri, Uint8List bytes, {String? story}) async =>
      throw StateError('磁盘已满');
}

class FailingDeleteCache extends MemoryCache {
  bool failDeletion = true;

  @override
  Future<void> deleteStory(String story) async {
    if (failDeletion) throw StateError('删除失败');
    await super.deleteStory(story);
  }
}
