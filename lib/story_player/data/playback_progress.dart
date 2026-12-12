import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../runtime/playback_checkpoint.dart';
import '../script.dart';

class PlaybackProgress {
  const PlaybackProgress({
    required this.path,
    required this.scriptHash,
    required this.checkpoint,
    this.updatedAt,
  });

  final String path;
  final String scriptHash;
  final PlaybackCheckpoint checkpoint;

  /// 记录最近一次更新的 UTC 时间；旧版持久化数据缺失时为 null。
  final DateTime? updatedAt;

  PlaybackProgress withUpdatedAt(DateTime value) => PlaybackProgress(
    path: path,
    scriptHash: scriptHash,
    checkpoint: checkpoint,
    updatedAt: value.toUtc(),
  );

  static String fingerprint(StoryScript script) => sha256
      .convert(utf8.encode(jsonEncode(script.commands.map((c) => c.raw).toList())))
      .toString();

  bool matches(StoryScript script) =>
      scriptHash == fingerprint(script) && checkpoint.isValidFor(script);

  Map<String, dynamic> toJson() => {
    'path': path,
    'scriptHash': scriptHash,
    'checkpoint': checkpoint.toJson(),
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
  };

  factory PlaybackProgress.fromJson(Map<String, dynamic> json) {
    final path = json['path'];
    final hash = json['scriptHash'];
    if (path is! String || path.isEmpty || hash is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
      throw const FormatException('观看记录格式无效');
    }
    final rawUpdatedAt = json['updatedAt'];
    final updatedAt = rawUpdatedAt is String
        ? DateTime.tryParse(rawUpdatedAt)?.toUtc()
        : null;
    return PlaybackProgress(
      path: path,
      scriptHash: hash,
      checkpoint: PlaybackCheckpoint.fromJson(json['checkpoint'] as Map<String, dynamic>),
      updatedAt: updatedAt,
    );
  }
}
