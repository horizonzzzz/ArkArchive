import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/runtime/story_audio.dart';
import 'package:arknights_story_player/story_player/script.dart';

/// 离线混音事件类型，与 [StoryEngine] 支持的 6 条音频指令一一对应。
enum RecordedAudioAction { play, stop, volume }

/// 在虚拟演出时间轴上捕获的单条音频事件。
class RecordedAudioEvent {
  const RecordedAudioEvent({
    required this.timeSeconds,
    required this.action,
    required this.channel,
    required this.isMusic,
    this.keyUri,
    this.introUri,
    this.loop = false,
    this.delaySeconds = 0,
    this.fadeSeconds = 0,
    this.volume = 1,
    this.sourceKey = '',
    this.sourceLine,
  });

  /// 引擎执行该指令时的逻辑时间（秒）。
  final double timeSeconds;
  final RecordedAudioAction action;

  /// BGM 统一为 `music`，音效按 `channel` 隔离（缺省回退为 `key`）。
  final String channel;
  final bool isMusic;
  final Uri? keyUri;
  final Uri? introUri;
  final bool loop;
  final double delaySeconds;
  final double fadeSeconds;
  final double volume;
  final String sourceKey;
  final int? sourceLine;
}

/// 离线音频时间轴记录器：实现 [StoryAudio]，不实际出声，仅按引擎逻辑时钟
/// 精确记录每条 BGM 与音效指令，供后续离屏浮点混音消费。
class AudioTimelineRecorder implements StoryAudio {
  AudioTimelineRecorder({
    required this.catalog,
    required this.nowSeconds,
    this.onWarning,
  });

  final MediaCatalog catalog;
  final double Function() nowSeconds;
  final void Function(String message)? onWarning;

  final List<RecordedAudioEvent> _events = [];

  List<RecordedAudioEvent> get events => List.unmodifiable(_events);

  /// 收集时间轴中实际引用到的所有去重音频 URI，用于导出前批量解码。
  Set<Uri> get referencedUris => {
    for (final event in _events) ...[
      if (event.introUri != null) event.introUri!,
      if (event.keyUri != null) event.keyUri!,
    ],
  };

  @override
  Future<void> execute(StoryCommand command) async {
    final t = nowSeconds();
    final isMusic = command.tag.contains('music');
    final channel = isMusic
        ? 'music'
        : command.value('channel', command.value('key'));

    if (command.tag.startsWith('play')) {
      final rawKey = command.value('key');
      final keyUri = catalog.audio(rawKey);
      if (keyUri == null) {
        onWarning?.call('第 ${command.line} 行：未找到音频 $rawKey');
        return;
      }
      final introUri = catalog.audio(command.value('intro'));
      final delay = command.number('delay').clamp(0.0, 3600.0).toDouble();
      final fade = isMusic
          ? command.number('crossfade', 0.4).clamp(0.0, 60.0).toDouble()
          : 0.0;
      final volume = command.number('volume', 1).clamp(0.0, 1.0).toDouble();
      _events.add(
        RecordedAudioEvent(
          timeSeconds: t,
          action: RecordedAudioAction.play,
          channel: channel,
          isMusic: isMusic,
          keyUri: keyUri,
          introUri: introUri,
          loop: isMusic || command.flag('loop'),
          delaySeconds: delay,
          fadeSeconds: fade,
          volume: volume,
          sourceKey: rawKey,
          sourceLine: command.line,
        ),
      );
      return;
    }

    if (command.tag.startsWith('stop')) {
      final fade = command.number('fadetime').clamp(0.0, 60.0).toDouble();
      _events.add(
        RecordedAudioEvent(
          timeSeconds: t,
          action: RecordedAudioAction.stop,
          channel: channel,
          isMusic: isMusic,
          fadeSeconds: fade,
          sourceLine: command.line,
        ),
      );
      return;
    }

    // musicvolume / soundvolume
    final fade = command.number('fadetime').clamp(0.0, 60.0).toDouble();
    final volume = command.number('volume', 1).clamp(0.0, 1.0).toDouble();
    _events.add(
      RecordedAudioEvent(
        timeSeconds: t,
        action: RecordedAudioAction.volume,
        channel: channel,
        isMusic: isMusic,
        fadeSeconds: fade,
        volume: volume,
        sourceLine: command.line,
      ),
    );
  }

  /// 清空记录（例如重新模拟或切换起点前调用）。
  void clear() => _events.clear();

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> stop() async {
    // 引擎 rebuildBefore 前会调用 audio.stop()，离线记录应同步清空此前状态。
    _events.clear();
  }

  @override
  Future<void> setMuted(bool muted) async {}

  @override
  Future<void> dispose() async {}
}
