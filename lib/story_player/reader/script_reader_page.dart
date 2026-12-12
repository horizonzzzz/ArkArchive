import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/collections/collections_store.dart';

import '../data/playback_settings.dart';
import '../data/story_repository.dart';
import 'script_avatar_resolver.dart';
import 'script_reader_document.dart';
import 'script_reader_view.dart';

/// 从剧情馆或离线列表直达剧本阅读模式时使用的独立页面。
///
/// 当用户在页内点击「从此播放」或双击句子时，通过 Navigator 返回 [ScriptJumpTarget]，
/// 由调用方按需补全剧场资源后无缝进入剧场模式。
class ScriptReaderPage extends StatefulWidget {
  const ScriptReaderPage({
    super.key,
    required this.story,
    required this.settings,
    required this.onSettingsChanged,
    this.initialCommandIndex,
    this.avatarResolver,
    this.collections,
    this.chapterName = '',
    this.storyTitle = '',
    this.storyPath,
    this.scriptHash,
  });

  final PreparedStory story;
  final PlaybackSettings settings;
  final ValueChanged<PlaybackSettings> onSettingsChanged;
  final int? initialCommandIndex;
  final ScriptAvatarResolver? avatarResolver;
  final CollectionsStore? collections;
  final String chapterName;
  final String storyTitle;
  final String? storyPath;
  final String? scriptHash;

  @override
  State<ScriptReaderPage> createState() => _ScriptReaderPageState();
}

class _ScriptReaderPageState extends State<ScriptReaderPage> {
  late PlaybackSettings _settings = widget.settings;

  void _handleSettingsChanged(PlaybackSettings next) {
    setState(() => _settings = next);
    widget.onSettingsChanged(next);
  }

  @override
  Widget build(BuildContext context) => ScriptReaderView(
    story: widget.story,
    settings: _settings,
    onSettingsChanged: _handleSettingsChanged,
    initialCommandIndex: widget.initialCommandIndex,
    avatarResolver: widget.avatarResolver,
    collections: widget.collections,
    chapterName: widget.chapterName,
    storyTitle: widget.storyTitle,
    storyPath: widget.storyPath,
    scriptHash: widget.scriptHash,
    onClose: () => Navigator.of(context).pop<ScriptJumpTarget?>(null),
    onJumpToTheater: (target) async {
      if (!mounted) return;
      Navigator.of(context).pop<ScriptJumpTarget?>(target);
    },
  );
}
