import 'package:arknights_story_player/app/character/character_replay.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/story_player/script.dart';

/// 全文检索台词回放目标。
class StoryLineReplayTarget {
  const StoryLineReplayTarget({
    required this.storyPath,
    required this.storyTitle,
    required this.scriptHash,
    required this.commandIndex,
    required this.line,
    required this.type,
    required this.rawSpeaker,
    required this.text,
  });

  final String storyPath;
  final String storyTitle;
  final String scriptHash;
  final int commandIndex;
  final int line;
  final StoryLineType type;
  final String rawSpeaker;
  final String text;
}

String _normalizeSpeaker(String value) =>
    value.trim().replaceAll('（', '(').replaceAll('）', ')');

bool _matchesCommand(StoryCommand command, StoryLineReplayTarget target) {
  final expectedText = cleanStoryText(target.text);
  switch (target.type) {
    case StoryLineType.dialogue:
    case StoryLineType.narration:
      if (command.tag != 'dialogue') return false;
      if (cleanStoryText(command.text) != expectedText) return false;
      return _normalizeSpeaker(command.value('name')) ==
          _normalizeSpeaker(target.rawSpeaker);
    case StoryLineType.decision:
      if (command.tag != 'decision') return false;
      final options = command.value('options');
      if (options.isEmpty) return false;
      return options.split(';').any(
        (part) => cleanStoryText(part) == expectedText,
      );
    case StoryLineType.subtitle:
      return command.tag == 'subtitle' &&
          cleanStoryText(command.value('text')) == expectedText;
    case StoryLineType.sticker:
      return command.tag == 'sticker' &&
          cleanStoryText(command.value('text')) == expectedText;
  }
}

/// 校验全文检索命中的台词在当前脚本中的准确指令位置。
/// 只有内容（及说话人）吻合时才跳转，避免脚本版本变化后跳到无关对白。
CharacterReplayLocation locateStoryLineReplay(
  StoryDocument document,
  StoryLineReplayTarget target,
) {
  final commands = document.script.commands;
  bool matchesAt(int index) {
    if (index < 0 || index >= commands.length) return false;
    return _matchesCommand(commands[index], target);
  }

  if (document.sourceHash == target.scriptHash &&
      matchesAt(target.commandIndex)) {
    return CharacterReplayLocation(target.commandIndex, '已定位到所选台词。');
  }

  final candidates = [
    for (var i = 0; i < commands.length; i++)
      if (matchesAt(i)) i,
  ];
  final sameLine = candidates
      .where((i) => commands[i].line == target.line)
      .toList();
  final resolved = sameLine.length == 1
      ? sameLine.single
      : candidates.length == 1
      ? candidates.single
      : null;
  return resolved == null
      ? const CharacterReplayLocation(null, '脚本已变化或台词位置不明确，未自动定位。请从头观看。')
      : CharacterReplayLocation(resolved, '脚本版本有变化，已按台词内容重新定位。');
}
