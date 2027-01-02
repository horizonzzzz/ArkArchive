import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';

/// 衍生馆藏（《泰拉记事社》漫画、塞壬唱片专辑与单曲）收藏持久化存储。
///
/// 写入 `AssetStore.mediaFavoritesUri`，清空媒体缓存时保留。
class MediaFavoritesStore extends ChangeNotifier {
  MediaFavoritesStore(this._store);

  final AssetStore _store;
  final List<String> _comicCids = <String>[];
  final List<String> _albumCids = <String>[];
  final List<String> _songCids = <String>[];
  Future<void> _pendingWrite = Future<void>.value();
  bool _loaded = false;

  bool get loaded => _loaded;
  List<String> get comicCids => List.unmodifiable(_comicCids);
  List<String> get albumCids => List.unmodifiable(_albumCids);
  List<String> get songCids => List.unmodifiable(_songCids);

  bool isComicFavorited(String cid) => _comicCids.contains(cid);
  bool isAlbumFavorited(String cid) => _albumCids.contains(cid);
  bool isSongFavorited(String cid) => _songCids.contains(cid);

  Future<void> load() async {
    try {
      final raw = await _store.readLocalRecord(AssetStore.mediaFavoritesUri);
      _comicCids.clear();
      _albumCids.clear();
      _songCids.clear();
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(utf8.decode(raw));
        if (decoded is Map<String, dynamic>) {
          _readList(decoded['comics'], _comicCids);
          _readList(decoded['albums'], _albumCids);
          _readList(decoded['songs'], _songCids);
        }
      }
    } catch (_) {
      _comicCids.clear();
      _albumCids.clear();
      _songCids.clear();
    }
    _loaded = true;
    notifyListeners();
  }

  static void _readList(Object? raw, List<String> target) {
    if (raw is! List) return;
    final seen = <String>{};
    for (final item in raw) {
      if (item is String && item.isNotEmpty && seen.add(item)) {
        target.add(item);
      }
    }
  }

  Future<bool> toggleComic(String cid) => _toggle(_comicCids, cid);
  Future<bool> toggleAlbum(String cid) => _toggle(_albumCids, cid);
  Future<bool> toggleSong(String cid) => _toggle(_songCids, cid);

  Future<bool> _toggle(List<String> target, String cid) async {
    if (cid.isEmpty) return false;
    final existed = target.remove(cid);
    if (!existed) {
      target.insert(0, cid);
    }
    notifyListeners();
    await _persist();
    return !existed;
  }

  Future<void> _persist() {
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'version': 1,
          'comics': List<String>.of(_comicCids),
          'albums': List<String>.of(_albumCids),
          'songs': List<String>.of(_songCids),
        }),
      ),
    );
    final write = _pendingWrite
        .catchError((Object _) {})
        .then((_) => _store.writeLocalRecord(AssetStore.mediaFavoritesUri, bytes));
    _pendingWrite = write;
    return write;
  }
}
