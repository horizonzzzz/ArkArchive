import 'package:arknights_story_player/story_player/data/cache_control.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';

enum CacheJobStatus {
  waiting,
  downloading,
  paused,
  completed,
  failed,
  cancelled,
}

class CacheJob {
  CacheJob(
    this.entry, {
    this.deriveOnComplete = false,
    this.autoOpenOnDerive = false,
  });

  final StoryEntry entry;
  final control = CacheControl();
  bool started = false;
  /// 任务完成后是否提示或自动进入剧情派生编辑流程。
  bool deriveOnComplete;
  /// 当 [deriveOnComplete] 为 true 时，完成后直接打开编辑器而非仅提示就绪。
  bool autoOpenOnDerive;
  CacheJobStatus status = CacheJobStatus.waiting;
  int done = 0;
  int total = 0;
  String? error;
}
