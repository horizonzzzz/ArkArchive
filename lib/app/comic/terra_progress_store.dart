import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';

import 'terra_models.dart';

/// 《泰拉记事社》漫画阅读进度与阅读器偏好持久化存储。
///
/// 写入 `AssetStore.terraProgressUri`，清空媒体缓存时永久保留。
class TerraProgressStore extends ChangeNotifier {
  TerraProgressStore(this._store, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final AssetStore _store;
  final DateTime Function() _clock;
  final Map<String, TerraReadingProgress> _records = {};
  bool _doublePageEnabled = true;
  bool _loaded = false;
  Future<void> _pendingWrite = Future<void>.value();

  bool get loaded => _loaded;
  bool get doublePageEnabled => _doublePageEnabled;

  TerraReadingProgress? progressOf(String comicCid) => _records[comicCid];

  /// 最近阅读的一部漫画记录（用于「继续阅读」快捷横条）。
  TerraReadingProgress? get latestProgress {
    if (_records.isEmpty) return null;
    TerraReadingProgress? latest;
    for (final item in _records.values) {
      if (latest == null || item.updatedAt.isAfter(latest.updatedAt)) {
        latest = item;
      }
    }
    return latest;
  }

  Future<void> load() async {
    try {
      final raw = await _store.readLocalRecord(AssetStore.terraProgressUri);
      _records.clear();
      _doublePageEnabled = true;
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(utf8.decode(raw));
        if (decoded is Map<String, dynamic>) {
          if (decoded['doublePageEnabled'] is bool) {
            _doublePageEnabled = decoded['doublePageEnabled'] as bool;
          }
          if (decoded['records'] is List) {
            for (final item in decoded['records'] as List) {
              final parsed = TerraReadingProgress.fromJson(item);
              if (parsed != null) _records[parsed.comicCid] = parsed;
            }
          }
        }
      }
    } catch (_) {
      _records.clear();
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> setDoublePageEnabled(bool value) async {
    if (_doublePageEnabled == value) return;
    _doublePageEnabled = value;
    notifyListeners();
    await _persist();
  }

  Future<void> recordProgress({
    required String comicCid,
    required String comicTitle,
    required String coverUrl,
    required String episodeCid,
    required String episodeLabel,
    required int pageNum,
    required int totalPages,
  }) async {
    final existing = _records[comicCid];
    final readSet = <String>{...?existing?.readEpisodeCids, episodeCid};
    _records[comicCid] = TerraReadingProgress(
      comicCid: comicCid,
      comicTitle: comicTitle,
      coverUrl: coverUrl,
      episodeCid: episodeCid,
      episodeLabel: episodeLabel,
      pageNum: pageNum < 1 ? 1 : pageNum,
      totalPages: totalPages < 1 ? 1 : totalPages,
      readEpisodeCids: Set.unmodifiable(readSet),
      updatedAt: _clock().toUtc(),
    );
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() {
    final sorted = _records.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'version': 1,
          'doublePageEnabled': _doublePageEnabled,
          'records': [for (final item in sorted) item.toJson()],
        }),
      ),
    );
    final write = _pendingWrite
        .catchError((Object _) {})
        .then(
          (_) => _store.writeLocalRecord(AssetStore.terraProgressUri, bytes),
        );
    _pendingWrite = write;
    return write;
  }
}
