import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import 'package:arknights_story_player/app/media/media_audio_coordinator.dart';

import 'lrc_parser.dart';
import 'msr_models.dart';
import 'msr_repository.dart';

/// 塞壬唱片音频后端抽象：生产使用 `just_audio`，测试注入假实现。
abstract class MsrAudioBackend {
  Future<Duration?> setSource(Uri uri);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Stream<Duration> get positions;
  Stream<Duration?> get durations;
  Stream<bool> get playingStream;
  Stream<bool> get completedStream;
  void dispose();
}

class JustAudioMsrBackend implements MsrAudioBackend {
  final _player = AudioPlayer();

  @override
  Future<Duration?> setSource(Uri uri) => _player.setUrl(uri.toString());

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setVolume(double volume) =>
      _player.setVolume(volume.clamp(0.0, 1.0));

  @override
  Stream<Duration> get positions => _player.positionStream;

  @override
  Stream<Duration?> get durations => _player.durationStream;

  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  Stream<bool> get completedStream => _player.playerStateStream
      .map((state) => state.processingState == ProcessingState.completed)
      .distinct();

  @override
  void dispose() => _player.dispose();
}

/// 塞壬唱片全局单例播放器控制器。
///
/// - 默认流式起播（实时向官方 API 换取最新签名 `sourceUrl` 交给 `just_audio`），
///   绝不静默把 50~70 MB 无损 WAV 写入磁盘；
/// - 若单曲已被用户主动离线缓存，则优先播本地文件，Windows 非 ASCII 路径打开失败时自动回退流式 URL；
/// - 遇签名临期失效导致起播失败时自动重换一次签名链重试；
/// - 同步加载 LRC 歌词与专辑简介，支持全应用音频互斥（进入剧情/语音/试听时自动暂停）。
class MsrAudioController extends ChangeNotifier {
  MsrAudioController({
    required this.repository,
    MsrAudioBackend? initialBackend,
    math.Random? random,
    this.registerGlobalFocus = true,
  }) : _backend = initialBackend,
       _random = random ?? math.Random() {
    if (registerGlobalFocus) {
      MediaAudioCoordinator.instance.registerExternalPause(
        pauseForExternalAudio,
      );
    }
  }

  final MsrRepository repository;
  final math.Random _random;
  final bool registerGlobalFocus;
  MsrAudioBackend? _backend;
  MsrAudioBackend get _activeBackend => _backend ??= JustAudioMsrBackend();

  final List<MsrQueueTrack> _queue = <MsrQueueTrack>[];
  int _currentIndex = -1;
  MsrPlayMode _playMode = MsrPlayMode.sequence;
  bool _loading = false;
  bool _playing = false;
  bool _playingOfflineFile = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _volume = 1.0;
  String? _error;

  MsrSongDetail? _currentSongDetail;
  MsrAlbumDetail? _currentAlbumDetail;
  LrcDocument _lyrics = LrcDocument.empty;
  bool _loadingLyrics = false;

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration?>? _durSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _doneSub;

  int _request = 0;
  bool _disposed = false;

  List<MsrQueueTrack> get queue => List.unmodifiable(_queue);
  int get currentIndex => _currentIndex;
  bool get hasTrack =>
      _currentIndex >= 0 && _currentIndex < _queue.length;
  MsrQueueTrack? get currentTrack => hasTrack ? _queue[_currentIndex] : null;
  MsrPlayMode get playMode => _playMode;
  bool get isLoading => _loading;
  bool get isPlaying => _playing;
  bool get isPlayingOfflineFile => _playingOfflineFile;
  Duration get position => _position;
  Duration get duration => _duration;
  double get volume => _volume;
  String? get error => _error;
  MsrSongDetail? get currentSongDetail => _currentSongDetail;
  MsrAlbumDetail? get currentAlbumDetail => _currentAlbumDetail;
  LrcDocument get lyrics => _lyrics;
  bool get isLoadingLyrics => _loadingLyrics;

  int get activeLyricIndex => _lyrics.activeIndexAt(_position);

  String? get activeLyricText {
    final idx = activeLyricIndex;
    if (idx < 0 || idx >= _lyrics.lines.length) return null;
    return _lyrics.lines[idx].text.replaceAll('\n', ' · ');
  }

  Future<void> playQueue(
    List<MsrQueueTrack> tracks, {
    int initialIndex = 0,
    MsrPlayMode? mode,
  }) async {
    if (tracks.isEmpty || _disposed) return;
    _queue
      ..clear()
      ..addAll(tracks);
    if (mode != null) _playMode = mode;
    final target = initialIndex.clamp(0, _queue.length - 1);
    await _loadAndPlayIndex(target);
  }

  Future<void> playTrack(MsrQueueTrack track) =>
      playQueue([track], initialIndex: 0);

  void addNext(MsrQueueTrack track) {
    if (_disposed) return;
    if (!hasTrack) {
      unawaited(playTrack(track));
      return;
    }
    final existingIdx = _queue.indexWhere((t) => t.cid == track.cid);
    if (existingIdx == _currentIndex) return;
    if (existingIdx >= 0) {
      _queue.removeAt(existingIdx);
      if (existingIdx < _currentIndex) _currentIndex--;
    }
    final insertAt = (_currentIndex + 1).clamp(0, _queue.length);
    _queue.insert(insertAt, track);
    notifyListeners();
  }

  Future<void> playIndex(int index) async {
    if (index < 0 || index >= _queue.length || _disposed) return;
    await _loadAndPlayIndex(index);
  }

  void cyclePlayMode() {
    _playMode = switch (_playMode) {
      MsrPlayMode.sequence => MsrPlayMode.repeatOne,
      MsrPlayMode.repeatOne => MsrPlayMode.shuffle,
      MsrPlayMode.shuffle => MsrPlayMode.sequence,
    };
    notifyListeners();
  }

  Future<void> togglePlayPause() async {
    if (!hasTrack || _disposed) return;
    if (_loading) return;
    if (_error != null) {
      await _loadAndPlayIndex(_currentIndex);
      return;
    }
    if (_playing) {
      _playing = false;
      notifyListeners();
      try {
        await _activeBackend.pause();
      } catch (_) {}
    } else {
      _playing = true;
      notifyListeners();
      try {
        unawaited(_activeBackend.play());
      } catch (_) {}
    }
  }

  /// 全应用音频互斥：进入剧情演出、干员语音试听或素材试听时调用。
  Future<void> pauseForExternalAudio() async {
    if (_disposed) return;
    if (_loading) {
      // 正在加载起播时取消本次自动起播，保留当前曲目与队列供手动恢复。
      _request++;
      _loading = false;
      _playing = false;
      notifyListeners();
      try {
        await _activeBackend.pause();
      } catch (_) {}
      return;
    }
    if (!_playing) return;
    _playing = false;
    notifyListeners();
    try {
      await _activeBackend.pause();
    } catch (_) {}
  }

  Future<void> next({bool automatic = false}) async {
    if (_queue.isEmpty || _disposed) return;
    if (automatic && _playMode == MsrPlayMode.repeatOne) {
      await seek(Duration.zero);
      if (!_playing) {
        _playing = true;
        notifyListeners();
        unawaited(_activeBackend.play());
      }
      return;
    }
    if (_playMode == MsrPlayMode.shuffle && _queue.length > 1) {
      var candidate = _random.nextInt(_queue.length);
      if (candidate == _currentIndex) {
        candidate = (candidate + 1) % _queue.length;
      }
      await _loadAndPlayIndex(candidate);
      return;
    }
    final nextIndex = (_currentIndex + 1) % _queue.length;
    await _loadAndPlayIndex(nextIndex);
  }

  Future<void> previous() async {
    if (_queue.isEmpty || _disposed) return;
    if (_position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    final prevIndex = (_currentIndex - 1 + _queue.length) % _queue.length;
    await _loadAndPlayIndex(prevIndex);
  }

  Future<void> seek(Duration position) async {
    if (!hasTrack || _disposed) return;
    final clamped = _duration > Duration.zero
        ? Duration(
            milliseconds: position.inMilliseconds.clamp(
              0,
              _duration.inMilliseconds,
            ),
          )
        : (position.isNegative ? Duration.zero : position);
    _position = clamped;
    notifyListeners();
    try {
      await _activeBackend.seek(clamped);
    } catch (_) {}
  }

  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 1.0);
    notifyListeners();
    try {
      await _activeBackend.setVolume(_volume);
    } catch (_) {}
  }

  Future<void> stopAndClear() async {
    _request++;
    _cancelSubscriptions();
    _queue.clear();
    _currentIndex = -1;
    _loading = false;
    _playing = false;
    _playingOfflineFile = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    _error = null;
    _currentSongDetail = null;
    _currentAlbumDetail = null;
    _lyrics = LrcDocument.empty;
    _loadingLyrics = false;
    final current = _backend;
    if (current != null) {
      try {
        await current.stop();
      } catch (_) {}
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _loadAndPlayIndex(int index) async {
    if (index < 0 || index >= _queue.length || _disposed) return;
    final req = ++_request;
    _cancelSubscriptions();
    _currentIndex = index;
    final track = _queue[index];
    _loading = true;
    _playing = false;
    _playingOfflineFile = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    _error = null;
    _currentSongDetail = null;
    _currentAlbumDetail = null;
    _lyrics = LrcDocument.empty;
    _loadingLyrics = false;
    notifyListeners();

    try {
      await _activeBackend.stop();
    } catch (_) {}
    if (_request != req || _disposed) return;

    // 异步补充专辑详情（用于纯音乐简介与封面），不阻塞起播。
    if (track.albumCid.isNotEmpty) {
      unawaited(_loadAlbumContext(track.albumCid, req));
    }

    try {
      final offlineUri = await repository.cachedAudioPlayableUri(track.cid);
      if (_request != req || _disposed) return;

      Duration? loadedDuration;
      MsrSongDetail? detail;

      if (offlineUri != null) {
        try {
          loadedDuration = await _activeBackend.setSource(offlineUri);
          _playingOfflineFile = true;
        } catch (_) {
          // Windows 非 ASCII 缓存目录可能导致本地 file URI 无法打开，回退在线流式起播。
          _playingOfflineFile = false;
        }
      }

      if (!_playingOfflineFile) {
        detail = await repository.fetchSongDetail(track.cid);
        if (_request != req || _disposed) return;
        _currentSongDetail = detail;
        if (detail.sourceUrl.isEmpty) {
          throw const FormatException('该曲目暂无可用音频地址');
        }
        try {
          loadedDuration = await _activeBackend.setSource(
            Uri.parse(detail.sourceUrl),
          );
        } catch (_) {
          // 签名 URL 过期（403/410）时强制重换一次链接再试。
          detail = await repository.fetchSongDetail(
            track.cid,
            forceRefresh: true,
          );
          if (_request != req || _disposed) return;
          _currentSongDetail = detail;
          loadedDuration = await _activeBackend.setSource(
            Uri.parse(detail.sourceUrl),
          );
        }
      } else {
        // 离线播放也异步获取歌词与 MV 链接（断网时静默忽略）。
        unawaited(_loadSongMetadataQuietly(track.cid, req));
      }

      if (_request != req || _disposed) return;

      if (detail != null && detail.hasLyrics) {
        unawaited(_loadLyrics(detail.lyricUrl!, req));
      }

      await _activeBackend.setVolume(_volume);
      if (_request != req || _disposed) return;

      _duration = loadedDuration ?? Duration.zero;
      _loading = false;
      _playing = true;
      _attachStreams(req);
      notifyListeners();

      unawaited(
        _activeBackend.play().catchError((Object error) {
          if (_request == req && !_disposed) {
            _playing = false;
            _error = '播放中断：$error';
            notifyListeners();
          }
        }),
      );
    } catch (error) {
      if (_request == req && !_disposed) {
        _loading = false;
        _playing = false;
        _error = '音频加载失败，请检查网络或重试';
        notifyListeners();
      }
    }
  }

  Future<void> _loadSongMetadataQuietly(String songCid, int req) async {
    try {
      final detail = await repository.fetchSongDetail(songCid);
      if (_request != req || _disposed) return;
      _currentSongDetail = detail;
      notifyListeners();
      if (detail.hasLyrics) {
        await _loadLyrics(detail.lyricUrl!, req);
      }
    } catch (_) {}
  }

  Future<void> _loadAlbumContext(String albumCid, int req) async {
    try {
      final detail = await repository.loadAlbumDetail(albumCid);
      if (_request != req || _disposed) return;
      _currentAlbumDetail = detail;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _loadLyrics(String lyricUrl, int req) async {
    _loadingLyrics = true;
    notifyListeners();
    try {
      final doc = await repository.loadLyrics(lyricUrl);
      if (_request != req || _disposed) return;
      _lyrics = doc;
    } catch (_) {
      if (_request != req || _disposed) return;
      _lyrics = LrcDocument.empty;
    } finally {
      if (_request == req && !_disposed) {
        _loadingLyrics = false;
        notifyListeners();
      }
    }
  }

  void _attachStreams(int req) {
    _posSub = _activeBackend.positions.listen((pos) {
      if (_request != req || _disposed) return;
      _position = pos;
      notifyListeners();
    });
    _durSub = _activeBackend.durations.listen((dur) {
      if (_request != req || _disposed || dur == null) return;
      if (_duration != dur) {
        _duration = dur;
        notifyListeners();
      }
    });
    _playingSub = _activeBackend.playingStream.listen((playing) {
      if (_request != req || _disposed || _loading) return;
      if (_playing != playing) {
        _playing = playing;
        notifyListeners();
      }
    });
    _doneSub = _activeBackend.completedStream.listen((completed) {
      if (completed && _request == req && !_disposed) {
        unawaited(next(automatic: true));
      }
    });
  }

  void _cancelSubscriptions() {
    _posSub?.cancel();
    _posSub = null;
    _durSub?.cancel();
    _durSub = null;
    _playingSub?.cancel();
    _playingSub = null;
    _doneSub?.cancel();
    _doneSub = null;
  }

  @override
  void dispose() {
    _disposed = true;
    if (registerGlobalFocus) {
      MediaAudioCoordinator.instance.unregisterExternalPause(
        pauseForExternalAudio,
      );
    }
    _request++;
    _cancelSubscriptions();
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
