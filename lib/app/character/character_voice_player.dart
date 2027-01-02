import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import 'package:arknights_story_player/app/media/media_audio_coordinator.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

/// 干员语音播放后端抽象：生产使用 just_audio，测试可注入假实现。
abstract class CharacterVoiceBackend {
  Future<Duration?> setSource(Uri uri);
  Future<void> play();
  Future<void> stop();
  Stream<Duration> get positions;
  Stream<bool> get completedStream;
  void dispose();
}

class JustAudioVoiceBackend implements CharacterVoiceBackend {
  final _player = AudioPlayer();

  @override
  Future<Duration?> setSource(Uri uri) => _player.setUrl(uri.toString());

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> stop() => _player.stop();

  @override
  Stream<Duration> get positions => _player.positionStream;

  @override
  Stream<bool> get completedStream => _player.playerStateStream
      .map((state) => state.processingState == ProcessingState.completed)
      .distinct();

  @override
  void dispose() => _player.dispose();
}

/// 人物语音单实例试听控制器：
/// - 同一时间仅播放一条语音，切歌/离开自动停止旧项；
/// - 音频通过 `AssetStore.loadShared` 按需下载进共享缓存，不写入单篇剧情目录；
/// - 主地址（.mp3）失败时自动回退备用地址（.wav）。
class CharacterVoicePlayer extends ChangeNotifier {
  CharacterVoicePlayer({
    required this.store,
    CharacterVoiceBackend? initialBackend,
  }) : _backend = initialBackend;

  final AssetStore store;
  CharacterVoiceBackend? _backend;
  CharacterVoiceBackend get _activeBackend =>
      _backend ??= JustAudioVoiceBackend();

  String? _activeKey;
  bool _loading = false;
  bool _playing = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String? _errorKey;
  String? _error;
  final Set<String> _cachedKeys = <String>{};

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<bool>? _doneSub;
  int _request = 0;
  bool _disposed = false;

  String? get activeKey => _activeKey;
  bool get isLoading => _loading;
  bool get isPlaying => _playing;
  Duration get position => _position;
  Duration get duration => _duration;

  bool isActive(String key) => _activeKey == key && (_loading || _playing);
  bool isLoadingKey(String key) => _activeKey == key && _loading;
  bool isPlayingKey(String key) => _activeKey == key && _playing;
  bool isCached(String key) => _cachedKeys.contains(key);
  String? errorOf(String key) => _errorKey == key ? _error : null;

  double progressOf(String key) {
    if (_activeKey != key || _duration.inMilliseconds <= 0) return 0;
    return (_position.inMilliseconds / _duration.inMilliseconds).clamp(0, 1);
  }

  /// 探测一组语音条目是否已命中本地共享缓存，不触发网络下载。
  Future<void> probeCached(Map<String, List<Uri>> keyCandidates) async {
    var changed = false;
    for (final entry in keyCandidates.entries) {
      if (_disposed) return;
      if (_cachedKeys.contains(entry.key)) continue;
      for (final uri in entry.value) {
        final size = await store.cachedSize(uri);
        if (size != null && size > 0) {
          _cachedKeys.add(entry.key);
          changed = true;
          break;
        }
      }
    }
    if (changed && !_disposed) notifyListeners();
  }

  Future<void> toggle(String key, List<Uri> candidates) async {
    if (isActive(key)) {
      await stop();
      return;
    }
    await play(key, candidates);
  }

  Future<void> play(String key, List<Uri> candidates) async {
    MediaAudioCoordinator.instance.notifyExternalAudioStarted();
    _teardown(notify: false);
    if (_disposed || candidates.isEmpty) return;
    _activeKey = key;
    _loading = true;
    _playing = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    _error = null;
    _errorKey = null;
    notifyListeners();

    final req = ++_request;
    try {
      Uri? matchedRemote;
      Object? lastError;
      for (final uri in candidates) {
        if (_request != req || _disposed) return;
        try {
          await store.loadShared(uri);
          matchedRemote = uri;
          break;
        } catch (error) {
          lastError = error;
        }
      }
      if (_request != req || _disposed) return;
      if (matchedRemote == null) {
        throw lastError ?? StateError('该语种暂缺此条语音');
      }
      _cachedKeys.add(key);

      var playable = await store.playableUri(matchedRemote);
      if (_request != req || _disposed) return;

      Duration? loadedDuration;
      try {
        loadedDuration = await _activeBackend.setSource(playable);
      } catch (_) {
        // 本地文件路径受非 ASCII 目录影响时回退远程地址。
        if (playable == matchedRemote) rethrow;
        playable = matchedRemote;
        loadedDuration = await _activeBackend.setSource(playable);
      }
      if (_request != req || _disposed) return;

      _loading = false;
      _playing = true;
      _duration = loadedDuration ?? Duration.zero;
      notifyListeners();

      _posSub = _activeBackend.positions.listen((pos) {
        if (_request == req && _activeKey == key && !_disposed) {
          _position = pos;
          notifyListeners();
        }
      });
      _doneSub = _activeBackend.completedStream.listen((completed) {
        if (completed && _request == req && _activeKey == key && !_disposed) {
          _teardown(notify: true);
        }
      });

      await _activeBackend.play();
      if (_request == req && _activeKey == key && !_disposed) {
        // 部分平台在播放结束后才 resolve play()。
        if (_playing) {
          _teardown(notify: true);
        }
      }
    } catch (error) {
      if (_request == req && _activeKey == key && !_disposed) {
        _teardown(notify: false);
        _errorKey = key;
        final msg = '$error';
        _error = msg.contains('404') ? '该语种暂缺此条语音' : '语音加载失败，请稍后重试';
        notifyListeners();
      }
    }
  }

  Future<void> stop() async {
    _teardown(notify: true);
  }

  void _teardown({required bool notify}) {
    _request++;
    _posSub?.cancel();
    _posSub = null;
    _doneSub?.cancel();
    _doneSub = null;
    final hadState = _activeKey != null || _loading || _playing;
    _activeKey = null;
    _loading = false;
    _playing = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    final current = _backend;
    if (current != null) {
      try {
        current.stop();
      } catch (_) {}
    }
    if (hadState && notify && !_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _request++;
    _posSub?.cancel();
    _doneSub?.cancel();
    final current = _backend;
    _backend = null;
    if (current != null) {
      try {
        current.dispose();
      } catch (_) {}
    }
    super.dispose();
  }
}
