import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:arknights_story_player/story_player/runtime/story_video.dart';
import 'package:arknights_story_player/story_player/script.dart';

/// 受控的视频输出替身：execute 挂起直到测试或 stop 放行。
class FakeStoryVideo implements StoryVideo {
  final List<String> calls = <String>[];
  final List<Completer<void>> waiters = <Completer<void>>[];
  int pauses = 0, resumes = 0, stops = 0, disposals = 0;
  bool _active = false;

  @override
  bool get active => _active;

  @override
  Future<void> execute(StoryCommand command) {
    final url = command.value('url');
    final res = command.value('res');
    calls.add('execute:${url.isEmpty ? res : url}');
    _active = true;
    final completer = Completer<void>();
    waiters.add(completer);
    return completer.future.then((_) => _active = false);
  }

  @override
  Widget? buildSurface() => const SizedBox.shrink();

  @override
  Future<void> pause() async => pauses++;

  @override
  Future<void> resume() async => resumes++;

  @override
  Future<void> stop() async {
    stops++;
    _active = false;
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  @override
  Future<void> dispose() async {
    disposals++;
    await stop();
  }
}
