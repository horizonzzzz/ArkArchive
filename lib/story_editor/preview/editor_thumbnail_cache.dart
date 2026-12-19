import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';

/// 编辑器缩略图加载、LRU 缓存与 `face_overlay` 离屏合成器。
///
/// - 缓存上限提升至 128 条；立绘按解析后的 `(body, face, faceRect)` 统一建键，
///   不同规范键指向同一图像时直接共享缓存。
/// - 维护短生命周期 `body` 解码池（最多 4 个 `ui.Image`），同一角色多个差分
///   共用一次 `body` 下载与解码，并在切换角色或关闭选择器时通过 [releaseBodies] 释放。
/// - 离屏合成输出 PNG 字节包装的 [MemoryImage]，避免缓存 `ui.Image` 在 LRU 淘汰
///   或页面重建时引发悬空纹理问题。
class EditorThumbnailCache {
  EditorThumbnailCache(
    this.store, {
    this.maxThumbnails = 128,
    this.maxCachedBodies = 4,
    this.maxConcurrentCompositions = 4,
  }) : _composeSemaphore = _AsyncSemaphore(maxConcurrentCompositions);

  static const int characterThumbnailWidth = 240;
  static const int sceneThumbnailWidth = 480;

  final AssetStore store;
  final int maxThumbnails;
  final int maxCachedBodies;
  final int maxConcurrentCompositions;

  final _values = <_ThumbnailCacheKey, ImageProvider?>{};
  final _pending = <_ThumbnailCacheKey, Future<ImageProvider?>>{};
  final _characterKeyAliases = <String, _CharacterThumbnailKey>{};
  final _bodyPool = <Uri, _PooledImage>{};
  final _pendingBodies = <Uri, _PendingBody>{};
  final _AsyncSemaphore _composeSemaphore;

  int _bodyPoolGeneration = 0;
  bool _closed = false;

  int get cachedBodyCount => _bodyPool.length;

  @visibleForTesting
  int get cachedThumbnailCount => _values.length;

  ImageProvider? peek(
    String key, {
    bool cg = false,
    bool isCharacter = false,
    CharacterArt? Function(String raw)? resolveCharacterSync,
  }) {
    final raw = key.trim();
    final normalized = raw.toLowerCase();
    if (normalized.isEmpty) return null;
    final _ThumbnailCacheKey? cacheKey;
    if (isCharacter) {
      final art = resolveCharacterSync?.call(raw);
      cacheKey = art != null
          ? _characterKey(art)
          : _characterKeyAliases[normalized];
    } else {
      cacheKey = _SceneThumbnailKey(cg ? 'cg' : 'bg', normalized);
    }
    if (cacheKey == null || !_values.containsKey(cacheKey)) return null;
    final value = _values.remove(cacheKey);
    _values[cacheKey] = value;
    return value;
  }

  Future<ImageProvider?> load(
    String key, {
    bool cg = false,
    bool isCharacter = false,
    String? story,
    bool refresh = false,
    required Uri Function(String raw, {required bool cg}) resolveScene,
    required Future<CharacterArt?> Function(String raw) resolveCharacter,
  }) async {
    final raw = key.trim();
    final normalized = raw.toLowerCase();
    if (_closed || normalized.isEmpty) return null;

    if (!isCharacter) {
      final cacheKey = _SceneThumbnailKey(cg ? 'cg' : 'bg', normalized);
      if (refresh) {
        _values.remove(cacheKey);
        _pending.remove(cacheKey);
      } else if (_values.containsKey(cacheKey)) {
        final value = _values.remove(cacheKey);
        _values[cacheKey] = value;
        return value;
      }
      return _pending.putIfAbsent(cacheKey, () async {
        try {
          final uri = resolveScene(raw, cg: cg);
          final data = await store.loadTransient(uri, story: story);
          if (_closed || data.isEmpty) return null;
          final provider = ResizeImage.resizeIfNeeded(
            sceneThumbnailWidth,
            null,
            MemoryImage(data),
          );
          _remember(cacheKey, provider);
          return provider;
        } catch (_) {
          if (!_closed) _remember(cacheKey, null);
          return null;
        } finally {
          _pending.remove(cacheKey);
        }
      });
    }

    final art = await resolveCharacter(raw);
    if (_closed || art == null) return null;
    final cacheKey = _characterKey(art);
    _recordAlias(normalized, cacheKey);
    if (refresh) {
      _values.remove(cacheKey);
      _pending.remove(cacheKey);
    } else if (_values.containsKey(cacheKey)) {
      final value = _values.remove(cacheKey);
      _values[cacheKey] = value;
      return value;
    }
    return _pending.putIfAbsent(cacheKey, () async {
      try {
        final provider = await _buildCharacterThumbnail(art, story: story);
        if (_closed) return null;
        _remember(cacheKey, provider);
        return provider;
      } catch (_) {
        if (!_closed) _remember(cacheKey, null);
        return null;
      } finally {
        _pending.remove(cacheKey);
      }
    });
  }

  /// 释放短生命周期 `body` 原始图像池；保留已合成的 PNG 缩略图缓存。
  void releaseBodies() {
    _bodyPoolGeneration++;
    final entries = _bodyPool.values.toList(growable: false);
    _bodyPool.clear();
    _pendingBodies.clear();
    for (final entry in entries) {
      entry.evict();
    }
  }

  void dispose() {
    _closed = true;
    releaseBodies();
    _values.clear();
    _pending.clear();
    _characterKeyAliases.clear();
  }

  _CharacterThumbnailKey _characterKey(CharacterArt art) {
    final hasFace =
        art.face != null &&
        art.faceRect != null &&
        art.faceRect!.width > 0 &&
        art.faceRect!.height > 0;
    return _CharacterThumbnailKey(
      body: art.body,
      face: hasFace ? art.face : null,
      faceRect: hasFace ? art.faceRect : null,
    );
  }

  void _recordAlias(String normalized, _CharacterThumbnailKey cacheKey) {
    _characterKeyAliases.remove(normalized);
    final limit = maxThumbnails * 4;
    while (_characterKeyAliases.length >= limit) {
      _characterKeyAliases.remove(_characterKeyAliases.keys.first);
    }
    _characterKeyAliases[normalized] = cacheKey;
  }

  void _remember(_ThumbnailCacheKey cacheKey, ImageProvider? provider) {
    _values.remove(cacheKey);
    while (_values.length >= maxThumbnails) {
      _values.remove(_values.keys.first);
    }
    _values[cacheKey] = provider;
  }

  Future<ImageProvider?> _buildCharacterThumbnail(
    CharacterArt art, {
    String? story,
  }) async {
    final faceUri = art.face;
    final faceRect = art.faceRect;
    final hasOverlay =
        faceUri != null &&
        faceRect != null &&
        faceRect.width > 0 &&
        faceRect.height > 0;
    if (!hasOverlay) {
      final data = await store.loadTransient(art.body, story: story);
      if (_closed || data.isEmpty) return null;
      return ResizeImage.resizeIfNeeded(
        characterThumbnailWidth,
        null,
        MemoryImage(data),
      );
    }

    final bodyFuture = _acquireBody(art.body, story: story);
    final faceBytesFuture = _loadOptionalBytes(faceUri, story: story);
    _PooledImage? bodyLease;
    try {
      bodyLease = await bodyFuture;
    } catch (_) {
      await faceBytesFuture;
      rethrow;
    }
    final faceBytes = await faceBytesFuture;
    if (_closed || bodyLease == null) {
      bodyLease?.release();
      return null;
    }
    try {
      final pngBytes = await _composeSemaphore.run(() async {
        if (_closed) return null;
        return _composeFaceOverlay(
          bodyLease!.image,
          faceBytes: faceBytes,
          faceRect: faceRect,
        );
      });
      if (_closed || pngBytes == null || pngBytes.isEmpty) return null;
      return MemoryImage(pngBytes);
    } finally {
      bodyLease.release();
    }
  }

  Future<Uint8List?> _loadOptionalBytes(Uri uri, {String? story}) async {
    try {
      final data = await store.loadTransient(uri, story: story);
      return data.isEmpty ? null : data;
    } catch (_) {
      return null;
    }
  }

  Future<_PooledImage?> _acquireBody(Uri uri, {String? story}) async {
    if (_closed) return null;
    final cached = _bodyPool.remove(uri);
    if (cached != null && !cached.isDisposed) {
      _bodyPool[uri] = cached;
      cached.retain();
      return cached;
    }
    final generation = _bodyPoolGeneration;
    final pending = _pendingBodies.putIfAbsent(uri, () {
      late final _PendingBody entry;
      entry = _PendingBody(
        _decodeBody(uri, story: story, generation: generation).then(
          (image) {
            entry.result = image;
            entry.settled = true;
            if (identical(_pendingBodies[uri], entry)) {
              _pendingBodies.remove(uri);
            }
            if (entry.waiters == 0) {
              image?.release();
            }
            return image;
          },
          onError: (Object error, StackTrace stack) {
            entry.settled = true;
            if (identical(_pendingBodies[uri], entry)) {
              _pendingBodies.remove(uri);
            }
            Error.throwWithStackTrace(error, stack);
          },
        ),
      );
      return entry;
    });
    pending.waiters++;
    try {
      final pooled = await pending.future;
      if (pooled == null || _closed) return null;
      pooled.retain();
      return pooled;
    } finally {
      pending.waiters--;
      if (pending.waiters == 0 && pending.settled) {
        pending.result?.release();
      }
    }
  }

  Future<_PooledImage?> _decodeBody(
    Uri uri, {
    String? story,
    required int generation,
  }) async {
    final data = await store.loadTransient(uri, story: story);
    if (_closed || data.isEmpty) return null;
    final image = await _decodeImage(data);
    final entry = _PooledImage(image);
    if (_closed) {
      entry.evict();
      return null;
    }
    // 保护性租约：确保所有正在等待该 _PendingBody 的并发调用方在完成 retain 前
    // 图像不会被淘汰释放。
    entry.retain();
    if (generation == _bodyPoolGeneration) {
      _rememberBody(uri, entry);
    } else {
      entry.evict();
    }
    return entry;
  }

  void _rememberBody(Uri uri, _PooledImage entry) {
    final existing = _bodyPool.remove(uri);
    if (existing != null && !identical(existing, entry)) {
      existing.evict();
    }
    while (_bodyPool.length >= maxCachedBodies) {
      final oldestKey = _bodyPool.keys.first;
      final oldest = _bodyPool.remove(oldestKey);
      oldest?.evict();
    }
    _bodyPool[uri] = entry;
  }

  Future<Uint8List?> _composeFaceOverlay(
    ui.Image body, {
    required Uint8List? faceBytes,
    required ui.Rect faceRect,
  }) async {
    if (body.width <= 0 || body.height <= 0) return null;
    final targetWidth = math.max(
      1,
      math.min(characterThumbnailWidth, body.width),
    );
    final scale = targetWidth / body.width;
    final targetHeight = math.max(1, (body.height * scale).round());
    final sx = targetWidth / body.width;
    final sy = targetHeight / body.height;

    ui.Image? face;
    if (faceBytes != null && faceBytes.isNotEmpty) {
      try {
        face = await _decodeImage(faceBytes);
      } catch (_) {
        face = null;
      }
    }

    final recorder = ui.PictureRecorder();
    ui.Picture? picture;
    ui.Image? composed;
    try {
      final canvas = Canvas(recorder);
      final paint = Paint()..filterQuality = FilterQuality.medium;
      canvas.drawImageRect(
        body,
        ui.Rect.fromLTWH(0, 0, body.width.toDouble(), body.height.toDouble()),
        ui.Rect.fromLTWH(0, 0, targetWidth.toDouble(), targetHeight.toDouble()),
        paint,
      );
      if (face != null && face.width > 0 && face.height > 0) {
        canvas.drawImageRect(
          face,
          ui.Rect.fromLTWH(0, 0, face.width.toDouble(), face.height.toDouble()),
          ui.Rect.fromLTWH(
            faceRect.left * sx,
            faceRect.top * sy,
            faceRect.width * sx,
            faceRect.height * sy,
          ),
          paint,
        );
      }
      picture = recorder.endRecording();
      composed = await picture.toImage(targetWidth, targetHeight);
      final byteData = await composed.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (byteData == null) return null;
      return Uint8List.sublistView(byteData);
    } finally {
      composed?.dispose();
      if (picture != null) {
        picture.dispose();
      } else if (recorder.isRecording) {
        recorder.endRecording().dispose();
      }
      face?.dispose();
    }
  }

  Future<ui.Image> _decodeImage(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }
}

sealed class _ThumbnailCacheKey {
  const _ThumbnailCacheKey();
}

final class _SceneThumbnailKey extends _ThumbnailCacheKey {
  const _SceneThumbnailKey(this.kind, this.key);

  final String kind;
  final String key;

  @override
  bool operator ==(Object other) =>
      other is _SceneThumbnailKey && kind == other.kind && key == other.key;

  @override
  int get hashCode => Object.hash(kind, key);
}

final class _CharacterThumbnailKey extends _ThumbnailCacheKey {
  const _CharacterThumbnailKey({
    required this.body,
    required this.face,
    required this.faceRect,
  });

  final Uri body;
  final Uri? face;
  final ui.Rect? faceRect;

  @override
  bool operator ==(Object other) =>
      other is _CharacterThumbnailKey &&
      body == other.body &&
      face == other.face &&
      faceRect == other.faceRect;

  @override
  int get hashCode => Object.hash(body, face, faceRect);
}

class _PooledImage {
  _PooledImage(this.image);

  final ui.Image image;
  int _leases = 0;
  bool _evicted = false;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  void retain() {
    assert(!_disposed);
    _leases++;
  }

  void release() {
    _leases--;
    if (_leases <= 0 && _evicted && !_disposed) {
      _disposed = true;
      image.dispose();
    }
  }

  void evict() {
    _evicted = true;
    if (_leases <= 0 && !_disposed) {
      _disposed = true;
      image.dispose();
    }
  }
}

class _PendingBody {
  _PendingBody(this.future);

  final Future<_PooledImage?> future;
  int waiters = 0;
  bool settled = false;
  _PooledImage? result;
}

class _AsyncSemaphore {
  _AsyncSemaphore(this.maxConcurrent);

  final int maxConcurrent;
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() action) async {
    if (_active >= maxConcurrent) {
      final turn = Completer<void>();
      _waiters.add(turn);
      await turn.future;
    } else {
      _active++;
    }
    try {
      return await action();
    } finally {
      if (_waiters.isNotEmpty) {
        _waiters.removeFirst().complete();
      } else {
        _active--;
      }
    }
  }
}
