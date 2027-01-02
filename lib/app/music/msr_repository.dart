import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/file_cache.dart';

import 'lrc_parser.dart';
import 'msr_models.dart';

/// 塞壬唱片官方公开接口仓库与按需离线音频管理。
///
/// 架构约束：
/// - 专辑与曲目目录走共享层本地轻缓存 + 后台静默刷新，不随安装包静态打包；
/// - `res01.hycdn.cn` 带短时效签名的 `sourceUrl` 仅在内存中短时复用（不落盘），
///   离线音频严格按稳定逻辑键 `msr/song/<songCid><ext>` 写入 `_msr_audio` 分区；
/// - 封面图与 UTF-8 LRC 歌词位于无签名 `web.hycdn.cn`，走共享层持久缓存。
class MsrRepository extends ChangeNotifier {
  MsrRepository(this.store, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static const officialSiteUrl = 'https://monster-siren.hypergryph.com/';
  static final albumsUri = Uri.parse(
    'https://monster-siren.hypergryph.com/api/albums',
  );
  static final songsUri = Uri.parse(
    'https://monster-siren.hypergryph.com/api/songs',
  );
  static final _manifestKey = Uri.parse(
    'https://local.invalid/msr/manifest-v1.json',
  );
  static const _signedUrlTtl = Duration(minutes: 5);

  final AssetStore store;
  final DateTime Function() _clock;

  MsrCatalog? _catalog;
  final Map<String, MsrAlbumDetail> _albumDetails = {};
  final Map<String, ({MsrSongDetail detail, DateTime fetchedAt})> _songDetails =
      {};
  final Map<String, LrcDocument> _lyricsCache = {};

  final Map<String, MsrCachedTrack> _cachedTracks = {};
  final Set<String> _cachingSongCids = {};
  bool _manifestLoaded = false;
  Future<void>? _manifestLoadFuture;
  Future<void> _manifestWrite = Future<void>.value();

  MsrCatalog? get cachedCatalog => _catalog;
  List<MsrCachedTrack> get cachedTracks {
    final list = _cachedTracks.values.toList()
      ..sort((a, b) => b.cachedAt.compareTo(a.cachedAt));
    return List.unmodifiable(list);
  }

  int get totalCachedBytes =>
      _cachedTracks.values.fold<int>(0, (sum, item) => sum + item.bytes);

  bool isSongCached(String songCid) => _cachedTracks.containsKey(songCid);
  bool isSongCaching(String songCid) => _cachingSongCids.contains(songCid);

  static Uri albumDetailUri(String albumCid) => Uri.parse(
    'https://monster-siren.hypergryph.com/api/album/$albumCid/detail',
  );

  static Uri songDetailUri(String songCid) =>
      Uri.parse('https://monster-siren.hypergryph.com/api/song/$songCid');

  static Uri albumOfficialUri(String albumCid) =>
      Uri.parse('https://monster-siren.hypergryph.com/music/$albumCid');

  static Uri offlineAudioKey(String songCid, String extension) {
    final safeExt = extension.startsWith('.') ? extension : '.$extension';
    return Uri.parse('https://local.invalid/msr/song/$songCid$safeExt');
  }

  /// 读取离线缓存索引；在清空缓存后调用 `reload: true` 同步状态。
  Future<void> loadOfflineManifest({bool reload = false}) {
    if (_manifestLoaded && !reload) return Future<void>.value();
    if (!reload && _manifestLoadFuture != null) return _manifestLoadFuture!;
    final future = _readManifest();
    _manifestLoadFuture = future;
    return future;
  }

  Future<void> _readManifest() async {
    try {
      final raw = await store.readBucket(FileCache.msrAudioBucket, _manifestKey);
      _cachedTracks.clear();
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(utf8.decode(raw));
        if (decoded is Map<String, dynamic> && decoded['tracks'] is List) {
          for (final item in decoded['tracks'] as List) {
            final parsed = MsrCachedTrack.fromJson(item);
            if (parsed == null) continue;
            final key = offlineAudioKey(parsed.songCid, parsed.extension);
            final size = await store.bucketEntrySize(
              FileCache.msrAudioBucket,
              key,
            );
            if (size != null && size > 0) {
              _cachedTracks[parsed.songCid] = parsed;
            }
          }
        }
      }
    } catch (_) {
      _cachedTracks.clear();
    } finally {
      _manifestLoaded = true;
      _manifestLoadFuture = null;
      notifyListeners();
    }
  }

  Future<void> _saveManifest() {
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'version': 1,
          'tracks': [for (final item in cachedTracks) item.toJson()],
        }),
      ),
    );
    final write = _manifestWrite
        .catchError((Object _) {})
        .then(
          (_) => store.writeBucket(
            FileCache.msrAudioBucket,
            _manifestKey,
            bytes,
          ),
        );
    _manifestWrite = write;
    return write;
  }

  /// 加载全量目录：优先命中本地共享缓存秒开，再按需远端刷新。
  Future<MsrCatalog> loadCatalog({bool forceRefresh = false}) async {
    await loadOfflineManifest();
    if (!forceRefresh && _catalog != null) return _catalog!;

    if (!forceRefresh) {
      final local = await _readCachedCatalog();
      if (local != null) {
        _catalog = local;
        notifyListeners();
        return local;
      }
    }

    return refreshCatalog();
  }

  /// 强制向塞壬唱片官方 API 拉取最新专辑与曲目目录并回写共享缓存。
  Future<MsrCatalog> refreshCatalog() async {
    final responses = await Future.wait<Uint8List>([
      store.fetchRemote(albumsUri),
      store.fetchRemote(songsUri),
    ]);
    final albums = _parseAlbums(responses[0]);
    final songs = _parseSongs(responses[1]);
    await Future.wait<void>([
      store.writeSharedCache(albumsUri, responses[0]),
      store.writeSharedCache(songsUri, responses[1]),
    ]);
    final catalog = MsrCatalog(
      albums: List.unmodifiable(albums),
      songs: List.unmodifiable(songs),
    );
    _catalog = catalog;
    notifyListeners();
    return catalog;
  }

  Future<MsrCatalog?> _readCachedCatalog() async {
    try {
      final results = await Future.wait<Uint8List?>([
        store.readCache(albumsUri),
        store.readCache(songsUri),
      ]);
      final albumsBytes = results[0];
      final songsBytes = results[1];
      if (albumsBytes == null ||
          albumsBytes.isEmpty ||
          songsBytes == null ||
          songsBytes.isEmpty) {
        return null;
      }
      final albums = _parseAlbums(albumsBytes);
      final songs = _parseSongs(songsBytes);
      if (albums.isEmpty && songs.isEmpty) return null;
      return MsrCatalog(
        albums: List.unmodifiable(albums),
        songs: List.unmodifiable(songs),
      );
    } catch (_) {
      return null;
    }
  }

  /// 加载专辑详情（含横幅封面 `coverDeUrl`、专辑简介 `intro` 与曲目列表）。
  Future<MsrAlbumDetail> loadAlbumDetail(
    String albumCid, {
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _albumDetails.containsKey(albumCid)) {
      return _albumDetails[albumCid]!;
    }
    final uri = albumDetailUri(albumCid);
    if (!forceRefresh) {
      try {
        final cached = await store.readCache(uri);
        if (cached != null && cached.isNotEmpty) {
          final parsed = _parseAlbumDetail(cached);
          _albumDetails[albumCid] = parsed;
          return parsed;
        }
      } catch (_) {}
    }
    final bytes = await store.fetchRemote(uri);
    final parsed = _parseAlbumDetail(bytes);
    await store.writeSharedCache(uri, bytes);
    _albumDetails[albumCid] = parsed;
    return parsed;
  }

  /// 实时向官方 API 换取单曲详情（含短时效签名 `sourceUrl` 与 `lyricUrl`）。
  ///
  /// 该响应不落盘，避免持久化过期签名链接。
  Future<MsrSongDetail> fetchSongDetail(
    String songCid, {
    bool forceRefresh = false,
  }) async {
    final now = _clock();
    if (!forceRefresh) {
      final entry = _songDetails[songCid];
      if (entry != null && now.difference(entry.fetchedAt) < _signedUrlTtl) {
        return entry.detail;
      }
    }
    final bytes = await store.fetchRemote(songDetailUri(songCid));
    final parsed = _parseSongDetail(bytes);
    _songDetails[songCid] = (detail: parsed, fetchedAt: now);
    return parsed;
  }

  /// 加载并解析 LRC 同步歌词（位于无签名 `web.hycdn.cn`，走共享层持久缓存）。
  Future<LrcDocument> loadLyrics(String lyricUrl) async {
    final trimmed = lyricUrl.trim();
    if (trimmed.isEmpty) return LrcDocument.empty;
    final cached = _lyricsCache[trimmed];
    if (cached != null) return cached;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'https' || uri.host != 'web.hycdn.cn') {
      return LrcDocument.empty;
    }
    final bytes = await store.loadShared(uri);
    final doc = LrcDocument.parse(utf8.decode(bytes, allowMalformed: true));
    _lyricsCache[trimmed] = doc;
    return doc;
  }

  /// 查询某曲目是否已有可用的本地离线文件 URI。
  Future<Uri?> cachedAudioPlayableUri(String songCid) async {
    await loadOfflineManifest();
    final record = _cachedTracks[songCid];
    if (record == null) return null;
    final key = offlineAudioKey(record.songCid, record.extension);
    final playable = await store.bucketPlayableUri(
      FileCache.msrAudioBucket,
      key,
    );
    if (playable == null) {
      _cachedTracks.remove(songCid);
      unawaited(_saveManifest());
      notifyListeners();
      return null;
    }
    return playable;
  }

  /// 主动离线缓存单曲音频（实时换取签名 URL 后写入 `_msr_audio` 分区）。
  Future<MsrCachedTrack> cacheSong(MsrQueueTrack track) async {
    await loadOfflineManifest();
    if (_cachedTracks.containsKey(track.cid)) {
      return _cachedTracks[track.cid]!;
    }
    if (_cachingSongCids.contains(track.cid)) {
      throw StateError('该曲目正在离线缓存中');
    }
    _cachingSongCids.add(track.cid);
    notifyListeners();
    try {
      var detail = await fetchSongDetail(track.cid, forceRefresh: true);
      if (detail.sourceUrl.isEmpty) {
        throw const FormatException('该曲目暂未提供可下载音频');
      }
      Uint8List bytes;
      try {
        bytes = await store.fetchRemote(Uri.parse(detail.sourceUrl));
      } catch (_) {
        // 遇签名临期失效时重换一次链接。
        detail = await fetchSongDetail(track.cid, forceRefresh: true);
        bytes = await store.fetchRemote(Uri.parse(detail.sourceUrl));
      }
      final sourceUri = Uri.parse(detail.sourceUrl);
      final ext =
          RegExp(r'\.[a-zA-Z0-9]{1,8}$').firstMatch(sourceUri.path)?.group(0) ??
          '.wav';
      final key = offlineAudioKey(track.cid, ext);
      await store.writeBucket(FileCache.msrAudioBucket, key, bytes);
      if (detail.hasLyrics) {
        try {
          await loadLyrics(detail.lyricUrl!);
        } catch (_) {}
      }
      final record = MsrCachedTrack(
        songCid: track.cid,
        name: track.name,
        albumCid: track.albumCid,
        albumName: track.albumName,
        coverUrl: track.coverUrl,
        artists: track.artists,
        extension: ext,
        bytes: bytes.length,
        cachedAt: _clock().toUtc(),
      );
      _cachedTracks[track.cid] = record;
      await _saveManifest();
      return record;
    } finally {
      _cachingSongCids.remove(track.cid);
      notifyListeners();
    }
  }

  /// 移除单首已离线缓存的曲目。
  Future<void> removeCachedSong(String songCid) async {
    await loadOfflineManifest();
    final record = _cachedTracks.remove(songCid);
    if (record == null) return;
    await store.deleteBucketEntry(
      FileCache.msrAudioBucket,
      offlineAudioKey(record.songCid, record.extension),
    );
    await _saveManifest();
    notifyListeners();
  }

  /// 清空全部塞壬唱片离线音频。
  Future<void> clearCachedSongs() async {
    _cachedTracks.clear();
    await store.clearBucket(FileCache.msrAudioBucket);
    _manifestLoaded = true;
    notifyListeners();
  }

  static Map<String, dynamic> _decodeEnvelope(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('塞壬唱片接口返回格式无效');
    }
    final code = decoded['code'];
    if (code is int && code != 0) {
      throw FormatException('塞壬唱片接口错误：$code ${decoded['msg'] ?? ''}');
    }
    return decoded;
  }

  static List<MsrAlbumSummary> _parseAlbums(Uint8List bytes) {
    final env = _decodeEnvelope(bytes);
    final data = env['data'];
    if (data is! List) throw const FormatException('专辑列表格式无效');
    return [
      for (final item in data)
        if (item is Map<String, dynamic>) MsrAlbumSummary.fromJson(item),
    ];
  }

  static List<MsrSongSummary> _parseSongs(Uint8List bytes) {
    final env = _decodeEnvelope(bytes);
    final data = env['data'];
    final list = data is Map<String, dynamic> ? data['list'] : data;
    if (list is! List) throw const FormatException('曲目列表格式无效');
    return [
      for (final item in list)
        if (item is Map<String, dynamic>) MsrSongSummary.fromJson(item),
    ];
  }

  static MsrAlbumDetail _parseAlbumDetail(Uint8List bytes) {
    final env = _decodeEnvelope(bytes);
    final data = env['data'];
    if (data is! Map<String, dynamic>) {
      throw const FormatException('专辑详情格式无效');
    }
    return MsrAlbumDetail.fromJson(data);
  }

  static MsrSongDetail _parseSongDetail(Uint8List bytes) {
    final env = _decodeEnvelope(bytes);
    final data = env['data'];
    if (data is! Map<String, dynamic>) {
      throw const FormatException('单曲详情格式无效');
    }
    return MsrSongDetail.fromJson(data);
  }
}
