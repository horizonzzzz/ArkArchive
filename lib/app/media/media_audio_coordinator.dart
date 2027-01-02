import 'dart:async';

/// 全应用音频互斥协调器。
///
/// 当剧情播放器、干员语音试听或导出素材试听开始播放时通知全局塞壬唱片
/// 播放器自动暂停，避免双声道混音；离开后用户可手动恢复播放。
class MediaAudioCoordinator {
  MediaAudioCoordinator._();

  static final MediaAudioCoordinator instance = MediaAudioCoordinator._();

  final Set<FutureOr<void> Function()> _pauseListeners =
      <FutureOr<void> Function()>{};

  void registerExternalPause(FutureOr<void> Function() listener) {
    _pauseListeners.add(listener);
  }

  void unregisterExternalPause(FutureOr<void> Function() listener) {
    _pauseListeners.remove(listener);
  }

  void notifyExternalAudioStarted() {
    for (final listener in List<FutureOr<void> Function()>.of(_pauseListeners)) {
      try {
        final result = listener();
        if (result is Future<void>) {
          unawaited(result.catchError((Object _) {}));
        }
      } catch (_) {}
    }
  }
}
