import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/file_cache.dart';

import 'terra_models.dart';

/// 《泰拉记事社》官方免费漫画仓库与有界页面缓存。
///
/// 架构约束：
/// - 漫画列表与详情目录在线直连官方公开 API 并写入共享层轻缓存，后台静默刷新；
/// - 单页图片来自带短时效签名的 `res01.hycdn.cn`，绝不拿签名 URL 当缓存键，
///   统一使用稳定逻辑键 `terra/page/<comicCid>/<epCid>/<pageNum>.jpg` 写入
///   `_comic_pages` 有界分区（默认 LRU 上限 200 MB），遇 403/410 自动重换链重试一次；
/// - 不提供整部漫画批量打包导出 ZIP 功能，页面缓存可在缓存页一键清空。
class TerraComicRepository extends ChangeNotifier {
  TerraComicRepository(
    this.store, {
    this.pageCacheLimitBytes = defaultPageCacheLimitBytes,
    this.detailCacheTtl = defaultDetailCacheTtl,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const officialSiteUrl = 'https://terra-historicus.hypergryph.com/';
  static const defaultPageCacheLimitBytes = 200 * 1024 * 1024;
  static const defaultDetailCacheTtl = Duration(minutes: 30);
  static const _maxMemoryPages = 24;

  static final comicsUri = Uri.parse(
    'https://terra-historicus.hypergryph.com/api/comic',
  );
  static final _detailMetaUri = Uri.parse(
    'https://local.invalid/terra/detail-meta-v1.json',
  );

  static Uri comicDetailUri(String comicCid) =>
      Uri.parse('https://terra-historicus.hypergryph.com/api/comic/$comicCid');

  static Uri comicOfficialUri(String comicCid) =>
      Uri.parse('https://terra-historicus.hypergryph.com/comic/$comicCid');

  static Uri episodeDetailUri(String comicCid, String episodeCid) => Uri.parse(
    'https://terra-historicus.hypergryph.com/api/comic/$comicCid/episode/$episodeCid',
  );

  static Uri pageMetaUri(String comicCid, String episodeCid, int pageNum) =>
      Uri.parse(
        'https://terra-historicus.hypergryph.com/api/comic/$comicCid/episode/$episodeCid/page?pageNum=$pageNum',
      );

  static Uri pageLogicalKey(String comicCid, String episodeCid, int pageNum) =>
      Uri.parse(
        'https://local.invalid/terra/page/$comicCid/$episodeCid/$pageNum.jpg',
      );

  final AssetStore store;
  final int pageCacheLimitBytes;
  final Duration detailCacheTtl;
  final DateTime Function() _clock;

  List<TerraComicSummary>? _comics;
  final Map<String, TerraComicDetail> _comicDetails = {};
  final Map<String, DateTime> _comicDetailFetchedAt = {};
  bool _detailMetaLoaded = false;
  final Map<String, TerraEpisodeDetail> _episodeDetails = {};
  final LinkedHashMap<String, Uint8List> _memoryPages =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List>> _inflightPages = {};

  List<TerraComicSummary>? get cachedComics => _comics;

  bool _isComicDetailFresh(String comicCid) {
    final fetchedAt = _comicDetailFetchedAt[comicCid];
    if (fetchedAt == null) return false;
    final age = _clock().difference(fetchedAt);
    return !age.isNegative && age < detailCacheTtl;
  }

  Future<void> _loadDetailMeta() async {
    if (_detailMetaLoaded) return;
    _detailMetaLoaded = true;
    try {
      final raw = await store.readCache(_detailMetaUri);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(utf8.decode(raw));
      if (decoded is! Map<String, dynamic>) return;
      for (final entry in decoded.entries) {
        final ms = (entry.value as num?)?.toInt();
        if (ms == null) continue;
        _comicDetailFetchedAt.putIfAbsent(
          entry.key,
          () => DateTime.fromMillisecondsSinceEpoch(ms),
        );
      }
    } catch (_) {}
  }

  Future<void> _saveDetailMeta() async {
    try {
      final encoded = utf8.encode(
        jsonEncode({
          for (final entry in _comicDetailFetchedAt.entries)
            entry.key: entry.value.millisecondsSinceEpoch,
        }),
      );
      await store.writeSharedCache(_detailMetaUri, Uint8List.fromList(encoded));
    } catch (_) {}
  }

  /// 加载漫画列表：优先命中共享层本地缓存秒开，再按需远端刷新。
  Future<List<TerraComicSummary>> loadComics({bool forceRefresh = false}) async {
    if (!forceRefresh && _comics != null) return _comics!;
    if (!forceRefresh) {
      try {
        final cached = await store.readCache(comicsUri);
        if (cached != null && cached.isNotEmpty) {
          final parsed = _parseComics(cached);
          if (parsed.isNotEmpty) {
            _comics = List.unmodifiable(parsed);
            notifyListeners();
            return _comics!;
          }
        }
      } catch (_) {}
    }
    return refreshComics();
  }

  /// 强制刷新官方漫画列表并回写共享缓存；同时标记已有详情缓存待下次访问重新校验。
  Future<List<TerraComicSummary>> refreshComics() async {
    final bytes = await store.fetchRemote(comicsUri);
    final parsed = _parseComics(bytes);
    await store.writeSharedCache(comicsUri, bytes);
    _comics = List.unmodifiable(parsed);
    _comicDetailFetchedAt.clear();
    _detailMetaLoaded = true;
    unawaited(_saveDetailMeta());
    notifyListeners();
    return _comics!;
  }

  /// 加载单部漫画详情与话数列表（TTL 有效期内命中缓存，超时联网刷新并保留离线回退）。
  Future<TerraComicDetail> loadComicDetail(
    String comicCid, {
    bool forceRefresh = false,
  }) async {
    await _loadDetailMeta();
    final memHit = _comicDetails[comicCid];
    if (!forceRefresh && memHit != null && _isComicDetailFresh(comicCid)) {
      return memHit;
    }
    final uri = comicDetailUri(comicCid);
    TerraComicDetail? cachedDetail = memHit;
    if (cachedDetail == null) {
      try {
        final cached = await store.readCache(uri);
        if (cached != null && cached.isNotEmpty) {
          cachedDetail = _parseComicDetail(cached);
        }
      } catch (_) {}
    }
    if (!forceRefresh && cachedDetail != null && _isComicDetailFresh(comicCid)) {
      _comicDetails[comicCid] = cachedDetail;
      return cachedDetail;
    }
    try {
      final bytes = await store.fetchRemote(uri);
      final parsed = _parseComicDetail(bytes);
      await store.writeSharedCache(uri, bytes);
      _comicDetails[comicCid] = parsed;
      _comicDetailFetchedAt[comicCid] = _clock();
      unawaited(_saveDetailMeta());
      return parsed;
    } catch (_) {
      if (!forceRefresh && cachedDetail != null) {
        _comicDetails[comicCid] = cachedDetail;
        return cachedDetail;
      }
      rethrow;
    }
  }

  /// 加载单话详情（含每页精确宽高与 `doublePage` 跨页标记）。
  Future<TerraEpisodeDetail> loadEpisodeDetail(
    String comicCid,
    String episodeCid, {
    bool forceRefresh = false,
  }) async {
    final memKey = '$comicCid/$episodeCid';
    if (!forceRefresh && _episodeDetails.containsKey(memKey)) {
      return _episodeDetails[memKey]!;
    }
    final uri = episodeDetailUri(comicCid, episodeCid);
    if (!forceRefresh) {
      try {
        final cached = await store.readCache(uri);
        if (cached != null && cached.isNotEmpty) {
          final parsed = _parseEpisodeDetail(cached);
          _episodeDetails[memKey] = parsed;
          return parsed;
        }
      } catch (_) {}
    }
    final bytes = await store.fetchRemote(uri);
    final parsed = _parseEpisodeDetail(bytes);
    await store.writeSharedCache(uri, bytes);
    _episodeDetails[memKey] = parsed;
    return parsed;
  }

  Uint8List? peekPage(String comicCid, String episodeCid, int pageNum) {
    final memKey = '$comicCid/$episodeCid/$pageNum';
    final hit = _memoryPages.remove(memKey);
    if (hit != null) {
      _memoryPages[memKey] = hit;
    }
    return hit;
  }

  /// 按稳定逻辑键读取单页漫画字节；未命中磁盘有界缓存时实时向官方接口换链下载。
  Future<Uint8List> loadPageBytes(
    String comicCid,
    String episodeCid,
    int pageNum,
  ) {
    final memKey = '$comicCid/$episodeCid/$pageNum';
    final memHit = peekPage(comicCid, episodeCid, pageNum);
    if (memHit != null) return Future<Uint8List>.value(memHit);
    final pending = _inflightPages[memKey];
    if (pending != null) return pending;

    late final Future<Uint8List> future;
    future = _fetchPageBytes(comicCid, episodeCid, pageNum, memKey)
        .whenComplete(() {
          if (identical(_inflightPages[memKey], future)) {
            _inflightPages.remove(memKey);
          }
        });
    _inflightPages[memKey] = future;
    return future;
  }

  Future<Uint8List> _fetchPageBytes(
    String comicCid,
    String episodeCid,
    int pageNum,
    String memKey,
  ) async {
    final logicalKey = pageLogicalKey(comicCid, episodeCid, pageNum);
    try {
      final cached = await store.readBucket(
        FileCache.comicPagesBucket,
        logicalKey,
      );
      if (cached != null && cached.isNotEmpty) {
        _rememberPage(memKey, cached);
        return cached;
      }
    } catch (_) {}

    Uint8List bytes;
    try {
      bytes = await _fetchSignedPageOnce(comicCid, episodeCid, pageNum);
    } catch (_) {
      // 签名临期（403/410）或瞬时波动时重新换链重试一次。
      bytes = await _fetchSignedPageOnce(comicCid, episodeCid, pageNum);
    }

    _rememberPage(memKey, bytes);
    try {
      await store.writeBucket(
        FileCache.comicPagesBucket,
        logicalKey,
        bytes,
        maxBytes: pageCacheLimitBytes,
      );
    } catch (_) {
      // 磁盘写失败不阻断本次阅读。
    }
    return bytes;
  }

  Future<Uint8List> _fetchSignedPageOnce(
    String comicCid,
    String episodeCid,
    int pageNum,
  ) async {
    final metaBytes = await store.fetchRemote(
      pageMetaUri(comicCid, episodeCid, pageNum),
    );
    final env = _decodeEnvelope(metaBytes);
    final data = env['data'];
    final rawUrl = data is Map<String, dynamic> ? '${data['url'] ?? ''}'.trim() : '';
    final imageUri = Uri.tryParse(rawUrl);
    if (imageUri == null ||
        imageUri.scheme != 'https' ||
        rawUrl.isEmpty) {
      throw const FormatException('漫画单页图片地址无效');
    }
    return store.fetchRemote(imageUri);
  }

  void _rememberPage(String memKey, Uint8List bytes) {
    _memoryPages.remove(memKey);
    _memoryPages[memKey] = bytes;
    while (_memoryPages.length > _maxMemoryPages) {
      _memoryPages.remove(_memoryPages.keys.first);
    }
  }

  /// 滑窗预取指定范围内的页码（静默吞掉单页异常，避免影响主阅读流）。
  void prefetchPages(
    String comicCid,
    String episodeCid,
    Iterable<int> pageNumbers,
    int totalPages,
  ) {
    for (final pageNum in pageNumbers) {
      if (pageNum < 1 || pageNum > totalPages) continue;
      if (_memoryPages.containsKey('$comicCid/$episodeCid/$pageNum')) continue;
      unawaited(
        loadPageBytes(comicCid, episodeCid, pageNum).catchError(
          (_) => Uint8List(0),
        ),
      );
    }
  }

  Future<int> comicPagesCacheBytes() =>
      store.bucketSize(FileCache.comicPagesBucket);

  Future<void> clearComicPagesCache() async {
    _memoryPages.clear();
    await store.clearBucket(FileCache.comicPagesBucket);
    notifyListeners();
  }

  static Map<String, dynamic> _decodeEnvelope(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('泰拉记事社接口返回格式无效');
    }
    final code = decoded['code'];
    if (code is int && code != 0) {
      throw FormatException('泰拉记事社接口错误：$code ${decoded['msg'] ?? ''}');
    }
    return decoded;
  }

  static List<TerraComicSummary> _parseComics(Uint8List bytes) {
    final env = _decodeEnvelope(bytes);
    final data = env['data'];
    if (data is! List) throw const FormatException('漫画列表格式无效');
    return [
      for (final item in data)
        if (item is Map<String, dynamic>) TerraComicSummary.fromJson(item),
    ];
  }

  static TerraComicDetail _parseComicDetail(Uint8List bytes) {
    final env = _decodeEnvelope(bytes);
    final data = env['data'];
    if (data is! Map<String, dynamic>) {
      throw const FormatException('漫画详情格式无效');
    }
    return TerraComicDetail.fromJson(data);
  }

  static TerraEpisodeDetail _parseEpisodeDetail(Uint8List bytes) {
    final env = _decodeEnvelope(bytes);
    final data = env['data'];
    if (data is! Map<String, dynamic>) {
      throw const FormatException('漫画话数详情格式无效');
    }
    return TerraEpisodeDetail.fromJson(data);
  }
}
