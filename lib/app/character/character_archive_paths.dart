import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 人物 ID 保持可追溯；NPC 文件名使用定长哈希，避免 Flutter 转义后超出文件系统限制。
String characterDetailFilename(String id) {
  if (!RegExp(r'^(op:char_[a-zA-Z0-9_]+|npc:[a-zA-Z0-9_%.-]+)$').hasMatch(id)) {
    throw FormatException('不安全的人物 ID：$id');
  }
  final stem = id.startsWith('npc:')
      ? 'npc_${sha256.convert(utf8.encode(id))}'
      : id.replaceFirst(':', '_');
  return '$stem.json';
}

final _safeVoiceAudioDirPattern = RegExp(r'^[a-z0-9_]+$');

/// 解析语种实际使用的音频目录名（优先采用安全的上游 `audioDir`）。
String resolveVoiceAudioDir({
  required String lang,
  String audioDir = '',
}) {
  final normalized = audioDir.trim().toLowerCase();
  if (normalized.isNotEmpty && _safeVoiceAudioDirPattern.hasMatch(normalized)) {
    return normalized;
  }
  return switch (lang) {
    'CN_MANDARIN' => 'voice_cn',
    'JP' => 'voice',
    'EN' => 'voice_en',
    'KR' => 'voice_kr',
    _ => 'voice_custom',
  };
}

/// 根据上游 `audioDir`（优先）或语种枚举与 voiceId 生成候选音频 URL（优先 `.mp3`，回退 `.wav`）。
List<Uri> characterVoiceAudioCandidates({
  required String lang,
  required String wordKey,
  required String voiceId,
  String audioDir = '',
}) {
  final dir = resolveVoiceAudioDir(lang: lang, audioDir: audioDir);
  final key = wordKey.toLowerCase();
  final id = voiceId.toLowerCase();
  return [
    Uri(
      scheme: 'https',
      host: 'torappu.prts.wiki',
      pathSegments: ['assets', 'audio', dir, key, '$id.mp3'],
    ),
    Uri(
      scheme: 'https',
      host: 'torappu.prts.wiki',
      pathSegments: ['assets', 'audio', dir, key, '$id.wav'],
    ),
  ];
}
