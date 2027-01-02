import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'cache_control.dart';
import 'file_cache.dart';

import 'playback_settings.dart';
import 'playback_progress.dart';

class AssetStore {
  AssetStore({http.Client? client, FileCache? cache})
    : _client = client ?? http.Client(),
      _cache = cache ?? FileCache();

  final http.Client _client;
  final FileCache _cache;
  final Map<Uri, Uint8List> _memory = {};
  final Map<(Uri, Object?, Object?), Future<Uint8List>> _pending = {};
  final Map<(Uri, String?), Object> _writeErrors = {};
  Future<void> _settingsWrite = Future.value();
  static final _settingsUri = Uri.parse(
    'https://local.invalid/story-cache-settings',
  );
  static final _playbackSettingsUri = Uri.parse(
    'https://local.invalid/story-playback-settings-v1',
  );
  PlaybackSettings playbackSettings = const PlaybackSettings();
  static final _playbackProgressUri = Uri.parse(
    'https://local.invalid/story-playback-progress-v1',
  );
  static final _mobileDataApprovedUri = Uri.parse(
    'https://local.invalid/story-mobile-data-approved-v1',
  );
  final Map<String, PlaybackProgress> playbackProgresses = {};
  static final _completedStoriesUri = Uri.parse(
    'https://local.invalid/story-completed-v1',
  );
  static final _exportDirectoryUri = Uri.parse(
    'https://local.invalid/story-export-directory-v1',
  );
  static final backupConfigUri = Uri.parse(
    'https://local.invalid/story-backup-config-v1',
  );
  static final backupStateUri = Uri.parse(
    'https://local.invalid/story-backup-state-v1',
  );
  static final backupSecretFallbackUri = Uri.parse(
    'https://local.invalid/story-backup-secrets-fallback-v1',
  );

  /// 仅保存非敏感配置，清空媒体缓存时保留。
  static final aiSettingsRecordUri = Uri.parse(
    'https://local.invalid/story-editor-ai-settings-v1',
  );
  static final collectionsUri = Uri.parse(
    'https://local.invalid/story-collections-v1',
  );

  /// 泰拉记事社漫画阅读进度与阅读偏好，清空媒体缓存时保留。
  static final terraProgressUri = Uri.parse(
    'https://local.invalid/terra-comic-progress-v1',
  );

  /// 衍生馆藏收藏（漫画、塞壬唱片专辑与曲目），清空媒体缓存时保留。
  static final mediaFavoritesUri = Uri.parse(
    'https://local.invalid/media-favorites-v1',
  );
  final Set<String> completedStories = {};

  /// 用户已批准在移动数据网络下缓存；为 true 时不再弹确认框。
  bool mobileDataApproved = false;
  PlaybackProgress? getPlaybackProgress(String path) =>
      playbackProgresses[path];
  static final _cacheDownloadZone = Object();
  static final _cacheControlZone = Object();
  static final _storyScopeZone = Object();

  /// 正在播放的已缓存剧情路径：播放期间动态补下的素材归入它的独立目录；
  /// 为 null 时新下载素材进入共享层（在线试看、目录与表格等全局资源）。
  String? playbackScope;

  /// 当前资源请求应归属的剧情：缓存任务 zone 指定的剧情优先，其次播放中的剧情。
  String? _storyScope() {
    final zoned = Zone.current[_storyScopeZone] as String?;
    return zoned ?? playbackScope;
  }

  bool get isMobile =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  bool get isDesktop =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  /// 提供素材导出的平台：桌面写散文件目录，Android 打 zip 走系统分享；
  /// iOS 暂不提供。菜单入口与对话框统一由本门控控制。
  bool get supportsExport =>
      isDesktop || defaultTargetPlatform == TargetPlatform.android;

  Future<T> runCacheDownload<T>(
    Future<T> Function() action, {
    CacheControl? control,
    String? story,
  }) => runZoned(
    action,
    zoneValues: {
      _cacheDownloadZone: true,
      _cacheControlZone: control,
      _storyScopeZone: story,
    },
  );

  Future<List<ConnectivityResult>> cacheConnections() =>
      Connectivity().checkConnectivity().timeout(const Duration(seconds: 5));

  Stream<List<ConnectivityResult>> get cacheConnectionChanges =>
      Connectivity().onConnectivityChanged;

  Future<void> clearCache({Set<Uri> keep = const {}}) async {
    if (_movingCache || _pending.isNotEmpty) throw StateError('请等待当前资源加载结束');
    _movingCache = true;
    try {
      await _settingsWrite.catchError((_) {});
      await _cache.clear(
        keep: {
          _settingsUri,
          _playbackSettingsUri,
          _playbackProgressUri,
          _completedStoriesUri,
          _mobileDataApprovedUri,
          _exportDirectoryUri,
          backupConfigUri,
          backupStateUri,
          backupSecretFallbackUri,
          collectionsUri,
          aiSettingsRecordUri,
          terraProgressUri,
          mediaFavoritesUri,
          ...keep,
        },
      );
    } finally {
      releaseMemory();
      _movingCache = false;
    }
  }

  Future<String?> cacheLocation() => _cache.location();
  Future<int> cacheSize() => _cache.size();
  bool _movingCache = false;

  /// 删除单个剧情的整块独立缓存。
  Future<void> deleteStoryAssets(String story) => _cache.deleteStory(story);

  Future<void> moveCacheDirectory(String parentPath) async {
    if (_movingCache || _pending.isNotEmpty) throw StateError('请等待当前资源加载结束');
    _movingCache = true;
    try {
      await _settingsWrite.catchError((_) {});
      await _cache.setDirectory(parentPath);
      releaseMemory();
    } finally {
      _movingCache = false;
    }
  }

  Future<void> openCacheDirectory() => _cache.openDirectory();
  int _concurrency = 4;
  int _active = 0;
  final Queue<Completer<void>> _waiting = Queue();
  int get concurrency => _concurrency;
  set concurrency(int value) {
    if (value < 1 || value > 8) throw RangeError.range(value, 1, 8);
    _concurrency = value;
    _drain();
  }

  void _drain() {
    while (_active < _concurrency && _waiting.isNotEmpty) {
      _active++;
      _waiting.removeFirst().complete();
    }
  }

  Future<http.Response> _get(Uri uri) async {
    final control = Zone.current[_cacheControlZone] as CacheControl?;
    while (true) {
      await control?.checkpoint();
      final turn = Completer<void>();
      _waiting.add(turn);
      _drain();
      await turn.future;
      final abort = Completer<void>();
      var interrupted = false;
      final subscription = control?.interruptions.listen((_) {
        interrupted = true;
        if (!abort.isCompleted) abort.complete();
      });
      try {
        if (control?.cancelled == true) throw const CacheCancelled();
        if (control?.blocked == true) continue;
        final request = http.AbortableRequest(
          'GET',
          uri,
          abortTrigger: abort.future,
        );
        try {
          final response = await _client
              .send(request)
              .then(http.Response.fromStream)
              .timeout(
                const Duration(seconds: 30),
                onTimeout: () {
                  if (!abort.isCompleted) abort.complete();
                  throw TimeoutException('请求超时：$uri');
                },
              );
          if (!interrupted) return response;
        } catch (_) {
          if (!interrupted) rethrow;
        }
      } finally {
        await subscription?.cancel();
        _active--;
        _drain();
      }
    }
  }

  Future<void> loadSettings() async {
    try {
      final data = await _cache.read(_settingsUri);
      final value = data == null ? null : int.tryParse(utf8.decode(data));
      if (value != null && value >= 1 && value <= 8) concurrency = value;
    } catch (_) {
      // 存储不可用时仍允许使用默认值播放。
    }
    try {
      final data = await _cache.read(_mobileDataApprovedUri);
      mobileDataApproved = data != null && utf8.decode(data) == '1';
    } catch (_) {
      // 移动数据偏好损坏或不可读时保持默认，重新提示确认。
    }
    try {
      final data = await _cache.read(_playbackSettingsUri);
      if (data != null) {
        playbackSettings = PlaybackSettings.fromJson(
          jsonDecode(utf8.decode(data)) as Map<String, dynamic>,
        );
      }
    } catch (_) {
      // Keep defaults if saved preferences cannot be read.
    }
    try {
      final data = await _cache.read(_playbackProgressUri);
      playbackProgresses.clear();
      if (data != null) {
        final saved = jsonDecode(utf8.decode(data));
        // 兼容旧版单条记录，首次保存时迁移为路径映射。
        final records =
            saved is Map<String, dynamic> && saved.containsKey('path')
            ? [saved]
            : saved as List<dynamic>;
        for (final item in records) {
          final progress = PlaybackProgress.fromJson(
            item as Map<String, dynamic>,
          );
          playbackProgresses[progress.path] = progress;
        }
      }
    } catch (_) {
      // 损坏的观看记录不影响目录和播放设置加载。
      playbackProgresses.clear();
    }
    try {
      final data = await _cache.read(_completedStoriesUri);
      completedStories.clear();
      if (data != null) {
        final saved = jsonDecode(utf8.decode(data)) as List<dynamic>;
        completedStories.addAll(
          saved.whereType<String>().where((path) => path.isNotEmpty),
        );
      }
    } catch (_) {
      completedStories.clear();
    }
  }

  Future<void> setConcurrency(int value) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    if (value < 1 || value > 8) throw RangeError.range(value, 1, 8);
    concurrency = value;
    final write = _settingsWrite
        .catchError((_) {})
        .then(
          (_) => _cache.write(
            _settingsUri,
            Uint8List.fromList(utf8.encode('$value')),
          ),
        );
    _settingsWrite = write;
    await write;
  }

  /// 清空媒体缓存时保留导出目录记忆：它属于用户偏好而非素材。
  Future<String?> exportDirectory() async {
    try {
      final data = await _cache.read(_exportDirectoryUri);
      return data == null || data.isEmpty ? null : utf8.decode(data);
    } catch (_) {
      return null;
    }
  }

  Future<void> setExportDirectory(String path) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    final write = _settingsWrite
        .catchError((_) {})
        .then(
          (_) => _cache.write(
            _exportDirectoryUri,
            Uint8List.fromList(utf8.encode(path)),
          ),
        );
    _settingsWrite = write;
    await write;
  }

  Future<void> setMobileDataApproved(bool value) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    mobileDataApproved = value;
    final write = _settingsWrite
        .catchError((_) {})
        .then(
          (_) => _cache.write(
            _mobileDataApprovedUri,
            Uint8List.fromList(utf8.encode(value ? '1' : '0')),
          ),
        );
    _settingsWrite = write;
    await write;
  }

  Future<void> setPlaybackSettings(PlaybackSettings value) async {
    playbackSettings = value;
    if (_movingCache) throw StateError('缓存目录迁移中');
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(value.toJson())));
    final write = _settingsWrite
        .catchError((_) {})
        .then((_) => _cache.write(_playbackSettingsUri, bytes));
    _settingsWrite = write;
    await write;
  }

  Future<void> markStoryCompleted(String path) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    final write = _settingsWrite.catchError((_) {}).then((_) async {
      if (completedStories.contains(path)) return;
      final updated = {...completedStories, path};
      await _cache.write(
        _completedStoriesUri,
        Uint8List.fromList(utf8.encode(jsonEncode(updated.toList()))),
      );
      completedStories.add(path);
    });
    _settingsWrite = write;
    await write;
  }

  Future<void> setPlaybackProgress(PlaybackProgress value) async {
    final stamped = value.updatedAt == null
        ? value.withUpdatedAt(DateTime.now().toUtc())
        : value;
    await _changePlaybackProgress(stamped.path, stamped);
  }

  Future<void> removePlaybackProgress(String path) async {
    await _changePlaybackProgress(path, null);
  }

  /// 原子替换本地阅读断点与已读完剧情集合（用于远程恢复）。
  Future<void> replacePlaybackData({
    required Map<String, PlaybackProgress> progresses,
    required Set<String> completed,
  }) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    final write = _settingsWrite.catchError((_) {}).then((_) async {
      final nextProgresses = Map<String, PlaybackProgress>.of(progresses);
      final nextCompleted = Set<String>.of(completed);
      if (nextProgresses.isEmpty) {
        await _cache.delete(_playbackProgressUri);
      } else {
        final progressBytes = Uint8List.fromList(
          utf8.encode(
            jsonEncode(
              nextProgresses.values
                  .map((progress) => progress.toJson())
                  .toList(),
            ),
          ),
        );
        await _cache.write(_playbackProgressUri, progressBytes);
      }
      if (nextCompleted.isEmpty) {
        await _cache.delete(_completedStoriesUri);
      } else {
        final completedBytes = Uint8List.fromList(
          utf8.encode(jsonEncode(nextCompleted.toList()..sort())),
        );
        await _cache.write(_completedStoriesUri, completedBytes);
      }
      playbackProgresses
        ..clear()
        ..addAll(nextProgresses);
      completedStories
        ..clear()
        ..addAll(nextCompleted);
    });
    _settingsWrite = write;
    await write;
  }

  /// 读取本地持久化记录（遵循与偏好相同的串行写入队列）。
  Future<Uint8List?> readLocalRecord(Uri uri) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    await _settingsWrite.catchError((_) {});
    return _cache.read(uri);
  }

  /// 写入本地持久化记录（经串行队列落盘）。
  Future<void> writeLocalRecord(Uri uri, Uint8List bytes) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    final write = _settingsWrite
        .catchError((_) {})
        .then((_) => _cache.write(uri, bytes));
    _settingsWrite = write;
    await write;
  }

  /// 删除本地持久化记录（经串行队列落盘）。
  Future<void> deleteLocalRecord(Uri uri) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    final write = _settingsWrite
        .catchError((_) {})
        .then((_) => _cache.delete(uri));
    _settingsWrite = write;
    await write;
  }

  Future<void> _changePlaybackProgress(
    String path,
    PlaybackProgress? value,
  ) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    final write = _settingsWrite.catchError((_) {}).then((_) async {
      final updated = Map<String, PlaybackProgress>.of(playbackProgresses);
      if (value == null) {
        updated.remove(path);
      } else {
        updated[path] = value;
      }
      final bytes = Uint8List.fromList(
        utf8.encode(
          jsonEncode(
            updated.values.map((progress) => progress.toJson()).toList(),
          ),
        ),
      );
      if (updated.isEmpty) {
        await _cache.delete(_playbackProgressUri);
      } else {
        await _cache.write(_playbackProgressUri, bytes);
      }
      playbackProgresses
        ..clear()
        ..addAll(updated);
    });
    _settingsWrite = write;
    await write;
  }

  Future<Uint8List?> readCache(Uri uri) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    return _cache.read(uri);
  }

  Future<Uint8List?> readStoryCache(Uri uri, String story) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    return _cache.read(uri, story: story, allowShared: false);
  }

  Future<void> writeCache(Uri uri, Uint8List bytes) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    return _cache.write(uri, bytes);
  }

  Future<void> writeSharedCache(Uri uri, Uint8List bytes) async {
    await writeCache(uri, bytes);
    _memory[uri] = bytes;
    _writeErrors.remove((uri, null));
  }

  Future<Uint8List?> readBucket(String bucket, Uri logicalKey) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    return _cache.readBucket(bucket, logicalKey);
  }

  Future<void> writeBucket(
    String bucket,
    Uri logicalKey,
    Uint8List bytes, {
    int? maxBytes,
  }) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    await _cache.writeBucket(bucket, logicalKey, bytes, maxBytes: maxBytes);
  }

  Future<void> deleteBucketEntry(String bucket, Uri logicalKey) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    await _cache.deleteBucketEntry(bucket, logicalKey);
  }

  Future<void> clearBucket(String bucket) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    await _cache.clearBucket(bucket);
  }

  Future<int> bucketSize(String bucket) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    return _cache.bucketSize(bucket);
  }

  Future<int?> bucketEntrySize(String bucket, Uri logicalKey) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    return _cache.bucketEntrySize(bucket, logicalKey);
  }

  Future<Uri?> bucketPlayableUri(String bucket, Uri logicalKey) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    return _cache.bucketPlayableUri(bucket, logicalKey);
  }

  void releaseMemory() {
    _memory.clear();
    _writeErrors.clear();
  }

  Uint8List? peek(Uri uri) => _memory[uri];
  Future<Uint8List> fetchRemote(Uri uri) async {
    final response = await _get(uri);
    if (response.statusCode != 200) {
      throw http.ClientException('HTTP ${response.statusCode}：$uri', uri);
    }
    if (response.bodyBytes.isEmpty) throw FormatException('资源为空：$uri');
    return response.bodyBytes;
  }

  Future<Uint8List> load(Uri uri) => _load(uri, shared: false);

  /// 全局资源（剧情索引、解析表格、设置）专用：始终写入共享层。
  Future<Uint8List> loadShared(Uri uri) => _load(uri, shared: true);

  Future<Uint8List> _load(Uri uri, {required bool shared}) async {
    await (Zone.current[_cacheControlZone] as CacheControl?)?.checkpoint();
    if (_movingCache) throw StateError('缓存目录迁移中');
    if (!['http', 'https'].contains(uri.scheme)) {
      throw FormatException('仅支持 HTTP(S) 资源：$uri');
    }
    final isolatedDownload =
        !shared &&
        _storyScope() != null &&
        Zone.current[_cacheDownloadZone] == true;
    if (!isolatedDownload && _memory.containsKey(uri)) return _memory[uri]!;
    // 不同剧情对同一素材的下载互不合并：各自写入自己的目录；
    // 写入目标不同的请求共享结果会造成归属丢失。
    final key = (
      uri,
      shared ? null : _storyScope(),
      Zone.current[_cacheControlZone] ?? Zone.current[_cacheDownloadZone],
    );
    if (_pending.containsKey(key)) return _pending[key]!;
    final future = _download(uri, shared: shared);
    _pending[key] = future;
    try {
      return await future;
    } finally {
      _pending.remove(key);
    }
  }

  Future<Uint8List> _download(Uri uri, {required bool shared}) async {
    final story = shared ? null : _storyScope();
    Uint8List? bytes;
    try {
      bytes = await _cache.read(
        uri,
        story: story,
        allowShared: story == null || Zone.current[_cacheDownloadZone] != true,
      );
      if (bytes != null && bytes.isEmpty) bytes = null;
    } catch (_) {
      // 缓存不可读时继续尝试网络，写入失败会在预加载结果中报告。
    }
    if (bytes == null) {
      for (var attempt = 0; ; attempt++) {
        try {
          final response = await _get(uri);
          if (response.statusCode != 200) {
            if (attempt == 0 &&
                (response.statusCode == 429 || response.statusCode >= 500)) {
              await Future<void>.delayed(const Duration(milliseconds: 300));
              continue;
            }
            throw http.ClientException('HTTP ${response.statusCode}：$uri', uri);
          }
          final contentType =
              response.headers['content-type']?.toLowerCase() ?? '';
          if (contentType.contains('text/html') &&
              RegExp(
                r'\.(png|mp3|json|txt)$',
                caseSensitive: false,
              ).hasMatch(uri.path)) {
            throw FormatException('资源地址返回了 HTML 页面：$uri');
          }
          bytes = response.bodyBytes;
          if (bytes.isEmpty) throw FormatException('资源为空：$uri');
          break;
        } on TimeoutException {
          if (attempt > 0) rethrow;
        } on http.ClientException catch (error) {
          if (attempt > 0 || error.message.startsWith('HTTP ')) rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      try {
        await _cache.write(uri, bytes, story: story);
        _writeErrors.remove((uri, story));
      } catch (error) {
        _writeErrors[(uri, story)] = error;
      }
    }
    if (shared) return _memory.putIfAbsent(uri, () => bytes!);
    return _memory[uri] = bytes;
  }

  Future<Uri> playableUri(Uri uri, {String? story}) async {
    try {
      return await _cache.playableUri(uri, story: story ?? _storyScope());
    } catch (_) {
      return uri;
    }
  }

  /// 已缓存资源在磁盘上的字节数；两层都未命中返回 null，不发起网络请求。
  Future<int?> cachedSize(Uri uri, {String? story}) async {
    if (_movingCache) throw StateError('缓存目录迁移中');
    try {
      if (story != null) {
        final size = await _cache.sizeOf(uri, story: story);
        if (size != null) return size;
      }
      return await _cache.sizeOf(uri);
    } catch (_) {
      return null;
    }
  }

  /// 瞬态加载：预览与导出共用。已缓存（剧情层或共享层）直接读取，
  /// 未命中走网络；主地址失败时按序尝试备用地址（脚本镜像）。
  /// 结果不写入任何缓存层，也不驻留内存，避免导出悄悄改变缓存统计。
  Future<Uint8List> loadTransient(
    Uri uri, {
    String? story,
    List<Uri> alternates = const [],
    CacheControl? control,
    Duration? timeout,
    bool skipCache = false,
  }) async {
    if (control == null && timeout == null) {
      return _loadTransient(
        uri,
        story: story,
        alternates: alternates,
        skipCache: skipCache,
      );
    }
    if (timeout == null) {
      await control!.checkpoint();
      return runZoned(
        () => _loadTransient(
          uri,
          story: story,
          alternates: alternates,
          skipCache: skipCache,
        ),
        zoneValues: {_cacheControlZone: control},
      );
    }
    final external = control;
    final scoped = CacheControl();
    var timedOut = false;
    StreamSubscription<void>? subscription;
    if (external != null) {
      final source = external;
      subscription = source.interruptions.listen((_) {
        if (source.cancelled) scoped.cancel();
      });
      if (source.cancelled) scoped.cancel();
    }
    Timer? timer;
    try {
      if (external != null && external.cancelled) scoped.cancel();
      if (external != null) await external.checkpoint();
      timer = Timer(timeout, () {
        timedOut = true;
        scoped.cancel();
      });
      return await runZoned(
        () => _loadTransient(
          uri,
          story: story,
          alternates: alternates,
          skipCache: skipCache,
        ),
        zoneValues: {_cacheControlZone: scoped},
      );
    } on CacheCancelled {
      if (external != null && external.cancelled) rethrow;
      if (timedOut) throw TimeoutException('加载超时：$uri');
      rethrow;
    } catch (_) {
      if (external != null && external.cancelled) {
        throw const CacheCancelled();
      }
      if (timedOut) throw TimeoutException('加载超时：$uri');
      rethrow;
    } finally {
      timer?.cancel();
      await subscription?.cancel();
    }
  }

  Future<Uint8List> _loadTransient(
    Uri uri, {
    String? story,
    List<Uri> alternates = const [],
    bool skipCache = false,
  }) async {
    final control = Zone.current[_cacheControlZone] as CacheControl?;
    await control?.checkpoint();
    if (_movingCache) throw StateError('缓存目录迁移中');
    if (!['http', 'https'].contains(uri.scheme)) {
      throw FormatException('仅支持 HTTP(S) 资源：$uri');
    }
    if (!skipCache) {
      try {
        if (story != null) {
          for (final candidate in [uri, ...alternates]) {
            await control?.checkpoint();
            final local = await _cache.read(
              candidate,
              story: story,
              allowShared: false,
            );
            if (local != null && local.isNotEmpty) {
              await control?.checkpoint();
              return local;
            }
          }
        }
        for (final candidate in [uri, ...alternates]) {
          await control?.checkpoint();
          final shared = await _cache.read(candidate);
          if (shared != null && shared.isNotEmpty) {
            await control?.checkpoint();
            return shared;
          }
        }
      } on CacheCancelled {
        rethrow;
      } catch (_) {
        // 缓存不可读时继续走网络；失败在结果中报告。
      }
    }
    Object? failure;
    for (final candidate in [uri, ...alternates]) {
      try {
        await control?.checkpoint();
        return await _fetchValidated(candidate);
      } on http.ClientException catch (error) {
        if (error is http.RequestAbortedException) rethrow;
        failure ??= error;
      }
    }
    throw failure ?? FormatException('资源为空：$uri');
  }

  Future<Uint8List> _fetchValidated(Uri uri) async {
    final response = await _get(uri);
    if (response.statusCode != 200) {
      throw http.ClientException('HTTP ${response.statusCode}：$uri', uri);
    }
    final contentType = response.headers['content-type']?.toLowerCase() ?? '';
    if (contentType.contains('text/html') &&
        RegExp(
          r'\.(png|mp3|json|txt)$',
          caseSensitive: false,
        ).hasMatch(uri.path)) {
      throw FormatException('资源地址返回了 HTML 页面：$uri');
    }
    if (response.bodyBytes.isEmpty) throw FormatException('资源为空：$uri');
    return response.bodyBytes;
  }

  Future<List<String>> preload(
    Set<Uri> assets, {
    void Function(int done, int total)? onProgress,
    bool shared = false,
  }) async {
    final pending = assets.toList();
    final errors = <String>[];
    var next = 0;
    var done = 0;
    Future<void> worker() async {
      while (next < pending.length) {
        final uri = pending[next++];
        try {
          final bytes = shared ? await loadShared(uri) : await load(uri);
          final key = (uri, shared ? null : _storyScope());
          if (_writeErrors.containsKey(key)) {
            await _cache.write(uri, bytes, story: key.$2);
            _writeErrors.remove(key);
          }
        } on CacheCancelled {
          rethrow;
        } catch (e) {
          errors.add('$uri：$e');
        }
        if (Zone.current[_cacheControlZone] != null) _memory.remove(uri);
        onProgress?.call(++done, pending.length);
      }
    }

    await Future.wait(
      List.generate(
        Zone.current[_cacheControlZone] == null ? concurrency : 1,
        (_) => worker(),
      ),
    );
    return errors;
  }

  void close() => _client.close();
}
