import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/collections/collections_model.dart';
import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/collections/quote_editor_dialog.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_widgets.dart';
import 'package:arknights_story_player/app/character/character_voice_player.dart';

/// 人物详情页标签页标识，供外部搜索或链接直达定位。
enum CharacterDetailTab { profile, modules, voices, gallery, appearances }

class CharacterDetailPage extends StatefulWidget {
  const CharacterDetailPage({
    super.key,
    required this.person,
    required this.index,
    required this.repository,
    required this.store,
    this.collections,
    this.onReplay,
    this.onSearchAllLines,
    this.initialTab = CharacterDetailTab.profile,
    this.initialFormId,
    this.highlightModuleId,
    this.highlightVoiceId,
    this.highlightSkinId,
    this.voiceBackend,
  });

  final CharacterSummary person;
  final CharacterIndex index;
  final CharacterRepository repository;
  final AssetStore store;
  final CollectionsStore? collections;
  final CharacterReplay? onReplay;
  final ValueChanged<CharacterSummary>? onSearchAllLines;
  final CharacterDetailTab initialTab;
  final String? initialFormId;
  final String? highlightModuleId;
  final String? highlightVoiceId;
  final String? highlightSkinId;
  final CharacterVoiceBackend? voiceBackend;

  @override
  State<CharacterDetailPage> createState() => _CharacterDetailPageState();
}

enum _GalleryFilter { all, regular, skin, avg }

class _CharacterDetailPageState extends State<CharacterDetailPage> {
  static const _voiceCategories = <(String, String)>[
    ('', '全部'),
    ('daily', '日常交谈'),
    ('trust', '信赖提升'),
    ('battle', '战斗部署'),
    ('base', '基建交互'),
  ];

  late Future<CharacterDetail> _future = widget.repository.loadDetail(
    widget.person,
  );
  late String _form;
  late CharacterDetailTab _activeTab;
  late final CharacterVoicePlayer _voicePlayer = CharacterVoicePlayer(
    store: widget.store,
    initialBackend: widget.voiceBackend,
  );

  final _expandedChapters = <String>{};
  bool _opening = false;
  String _chapterQuery = '';
  int _artIndex = 0;
  _GalleryFilter _galleryFilter = _GalleryFilter.all;
  bool _appliedSkinHighlight = false;

  String _selectedVoiceLang = '';
  String _voiceCategory = '';
  String _voiceQuery = '';
  String _probedVoiceSignature = '';

  List<CharacterDetailTab> get _availableTabs => widget.person.isOperator
      ? const [
          CharacterDetailTab.profile,
          CharacterDetailTab.modules,
          CharacterDetailTab.voices,
          CharacterDetailTab.gallery,
          CharacterDetailTab.appearances,
        ]
      : const [
          CharacterDetailTab.profile,
          CharacterDetailTab.gallery,
          CharacterDetailTab.appearances,
        ];

  @override
  void initState() {
    super.initState();
    final requestedForm = widget.initialFormId ?? '';
    if (requestedForm.isNotEmpty &&
        widget.person.forms.any((f) => f.id == requestedForm)) {
      _form = requestedForm;
    } else {
      _form = widget.person.forms.firstOrNull?.id ?? '';
    }
    _activeTab = _availableTabs.contains(widget.initialTab)
        ? widget.initialTab
        : CharacterDetailTab.profile;
  }

  @override
  void dispose() {
    _voicePlayer.dispose();
    super.dispose();
  }

  Future<void> _replay(CharacterStory story, CharacterSnippet snippet) async {
    if (_opening || widget.onReplay == null) return;
    setState(() => _opening = true);
    try {
      await widget.onReplay!(story, snippet);
    } on Object {
      if (mounted) {
        AkToast.show(context, '无法打开这段剧情，请检查网络后重试。', tone: AkToastTone.danger);
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  void _selectTab(CharacterDetailTab tab) {
    if (_activeTab == tab) return;
    if (_activeTab == CharacterDetailTab.voices) {
      unawaited(_voicePlayer.stop());
    }
    setState(() => _activeTab = tab);
  }

  void _selectForm(String id) {
    if (_form == id) return;
    unawaited(_voicePlayer.stop());
    setState(() {
      _form = id;
      _artIndex = 0;
      _galleryFilter = _GalleryFilter.all;
      _selectedVoiceLang = '';
      _probedVoiceSignature = '';
    });
  }

  Widget _identity() {
    final c = AkControlTheme.colorsOf(context);
    final form = widget.person.forms.where((f) => f.id == _form).firstOrNull;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.person.forms.length > 1) ...[
            Text(
              '人物形态',
              style: TextStyle(
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fgSecondary,
              ),
            ),
            const SizedBox(height: 4),
            AkSelect<String>(
              value: _form,
              expand: true,
              mobileSheetTitle: '人物形态',
              items: [
                for (final f in widget.person.forms)
                  AkMenuEntry(
                    value: f.id,
                    label: '${f.name} · ${f.profession}',
                  ),
              ],
              onChanged: (id) {
                if (id != null) _selectForm(id);
              },
            ),
            const SizedBox(height: 8),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              AkTag(
                form == null ? '剧情角色' : '${form.profession} · ${form.rarity} 星',
                tone: AkTagTone.accentSoft,
              ),
              if (widget.person.faction.isNotEmpty)
                AkTag(widget.person.faction, tone: AkTagTone.outline),
            ],
          ),
        ],
      ),
    );
  }

  List<CharacterArtwork> _arts(CharacterDetail detail) => detail.artwork
      .where(
        (art) =>
            art.kind != 'avatar' && (art.formId.isEmpty || art.formId == _form),
      )
      .toList();

  List<CharacterModule> _modulesForForm(CharacterDetail detail) =>
      detail.modules.where((m) => m.appliesTo(_form)).toList();

  List<CharacterVoiceLine> _voicesForForm(CharacterDetail detail) =>
      detail.voices.where((v) => v.appliesTo(_form)).toList();

  CharacterVoiceLang? _effectiveVoiceLang(CharacterDetail detail) {
    final langs = detail.langsForForm(_form);
    if (langs.isEmpty) return null;
    if (_selectedVoiceLang.isNotEmpty) {
      final matched = langs
          .where((l) => l.lang == _selectedVoiceLang)
          .firstOrNull;
      if (matched != null) return matched;
    }
    return langs.where((l) => l.lang == 'CN_MANDARIN').firstOrNull ??
        langs.first;
  }

  Widget _portrait(String url, {double height = 320}) => SizedBox(
    height: height,
    child: CharacterPortrait(
      store: widget.store,
      url: url,
      name: widget.person.name,
    ),
  );

  String _storySourceLabel(CharacterStory story) {
    final title = story.title.isEmpty ? story.path : story.title;
    return story.chapter.isEmpty ? title : '${story.chapter} · $title';
  }

  Future<void> _copyTextWithSource(
    String source,
    String body, {
    String toast = '已复制内容与出处',
  }) async {
    final payload = '【$source】\n$body';
    try {
      await Clipboard.setData(ClipboardData(text: payload));
      if (mounted) {
        AkToast.show(context, toast, tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '复制失败，请重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _copySnippet(
    CharacterStory story,
    CharacterSnippet snippet,
  ) async {
    final source = _storySourceLabel(story);
    final speaker = snippet.speaker.trim();
    final text = characterPlainText(snippet.text);
    await _copyTextWithSource(
      source,
      speaker.isEmpty ? text : '$speaker：$text',
      toast: '已复制台词与出处',
    );
  }

  Future<void> _bookmarkExtraText({
    required String storyPath,
    required String chapterName,
    required String storyTitle,
    required String speaker,
    required String text,
  }) async {
    final collections = widget.collections;
    if (collections == null) return;
    final source = chapterName.isEmpty
        ? storyTitle
        : '$chapterName · $storyTitle';
    final line = QuoteLine(
      type: speaker.isEmpty ? 'narration' : 'dialogue',
      speaker: speaker,
      text: text,
    );
    final result = await showQuoteEditorDialog(
      context: context,
      sourceLabel: source,
      selectedLines: [line],
      suggestedTags: collections.allTags,
      doctorName: widget.store.playbackSettings.effectiveDoctorName,
    );
    if (result == null || !mounted) return;
    try {
      await collections.saveQuote(
        storyPath: storyPath,
        chapterName: chapterName,
        storyTitle: storyTitle,
        lines: result.lines,
        note: result.note,
        tags: result.tags,
      );
      if (mounted) {
        AkToast.show(context, '已收藏到台词摘录本', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '摘录保存失败，请检查存储权限或稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _bookmarkSnippet(
    CharacterStory story,
    CharacterSnippet snippet,
  ) async {
    final collections = widget.collections;
    if (collections == null) return;
    final source = _storySourceLabel(story);
    final line = QuoteLine(
      commandIndex: snippet.commandIndex,
      line: snippet.line,
      type: snippet.speaker.trim().isEmpty ? 'narration' : 'dialogue',
      speaker: snippet.speaker,
      text: snippet.text,
    );
    final result = await showQuoteEditorDialog(
      context: context,
      sourceLabel: source,
      selectedLines: [line],
      suggestedTags: collections.allTags,
      doctorName: widget.store.playbackSettings.effectiveDoctorName,
    );
    if (result == null || !mounted) return;
    try {
      await collections.saveQuote(
        storyPath: story.path,
        chapterName: story.chapter,
        storyTitle: story.title.isEmpty ? story.path : story.title,
        scriptHash: story.scriptHash,
        lines: result.lines,
        note: result.note,
        tags: result.tags,
      );
      if (mounted) {
        AkToast.show(context, '已收藏到台词摘录本', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '摘录保存失败，请检查存储权限或稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  Widget _profile(CharacterDetail detail) {
    final c = AkControlTheme.colorsOf(context);
    final profile = detail.profile.where((p) => p.appliesTo(_form)).toList();
    final arts = _arts(detail);
    final heroUrl =
        arts.where((a) => !a.isSkin).firstOrNull?.url ??
        arts.firstOrNull?.url ??
        widget.person.portraitUrl;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        AkContextMenuRegion<String>(
          key: const Key('character-profile-portrait-context'),
          enabled: heroUrl.isNotEmpty,
          enableLongPress: true,
          mobileSheetTitle: widget.person.name,
          itemBuilder: (context, _) => [
            AkMenuEntry.header(widget.person.name),
            const AkMenuEntry(
              value: 'zoom',
              icon: Icons.zoom_in,
              label: '全屏放大查看',
            ),
          ],
          onSelected: (action) {
            if (action == 'zoom') unawaited(_zoom(heroUrl));
          },
          child: GestureDetector(
            onTap: heroUrl.isEmpty ? null : () => unawaited(_zoom(heroUrl)),
            child: _portrait(heroUrl),
          ),
        ),
        if (widget.person.appellation.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              widget.person.appellation,
              textAlign: TextAlign.center,
              style: TextStyle(color: c.fgMuted, fontSize: AkTypography.sm),
            ),
          ),
        if (widget.person.aliases.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: SelectableText(
              '其他称呼：${widget.person.aliases.join('、')}',
              style: TextStyle(color: c.fgSecondary, fontSize: AkTypography.md),
            ),
          ),
        if (profile.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text('此形态暂无可展示的档案资料。', style: TextStyle(color: c.fgMuted)),
          ),
        for (final section in profile)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: AkAccordion(
              key: ValueKey('${_form}_${detail.profile.indexOf(section)}'),
              initiallyExpanded: true,
              title: section.title.isEmpty ? '档案资料' : section.title,
              children: [
                SelectableText(
                  characterPlainText(section.text),
                  style: TextStyle(
                    height: AkTypography.lhBody,
                    color: c.fg,
                    fontSize: AkTypography.md,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        Text(
          '资料来源：PRTS Wiki / 游戏公开数据。文本随应用更新；出场记录只包含已识别台词。',
          style: TextStyle(
            color: c.fgMuted,
            fontSize: AkTypography.sm,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  Widget _modulesTab(CharacterDetail detail) {
    final c = AkControlTheme.colorsOf(context);
    final modules = _modulesForForm(detail);
    if (modules.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '此形态暂无已收录的模组故事。',
            textAlign: TextAlign.center,
            style: TextStyle(color: c.fgMuted),
          ),
        ),
      );
    }
    return ListView.separated(
      key: PageStorageKey('character-modules-${widget.person.id}-$_form'),
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
      itemCount: modules.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final module = modules[index];
        final highlighted =
            widget.highlightModuleId != null &&
            widget.highlightModuleId == module.id;
        final sourceLabel =
            '${widget.person.name} · 模组「${module.name.isEmpty ? module.code : module.name}」';
        return AkPanel(
          key: ValueKey('character-module-${module.id}'),
          borderColor: highlighted ? c.accent : null,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    module.name.isEmpty ? module.id : module.name,
                    style: TextStyle(
                      fontSize: AkTypography.lg,
                      fontWeight: FontWeight.w700,
                      color: c.fg,
                    ),
                  ),
                  if (module.code.isNotEmpty)
                    AkTag(
                      module.code,
                      tone: module.isInitial
                          ? AkTagTone.subtle
                          : AkTagTone.accentSoft,
                    ),
                  AkTag(
                    module.isInitial ? '默认证章' : '专属模组',
                    tone: AkTagTone.outline,
                  ),
                ],
              ),
              if (module.unlock.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  '解锁条件：${module.unlock}',
                  style: TextStyle(
                    fontSize: AkTypography.sm,
                    color: c.fgMuted,
                  ),
                ),
              ],
              if (module.missions.isNotEmpty) ...[
                const SizedBox(height: 8),
                AkAccordion(
                  key: ValueKey('module-missions-${module.id}'),
                  initiallyExpanded: false,
                  title: '模组任务（${module.missions.length}）',
                  children: [
                    for (var i = 0; i < module.missions.length; i++)
                      Padding(
                        padding: EdgeInsets.only(top: i == 0 ? 0 : 4),
                        child: Text(
                          '${i + 1}. ${module.missions[i]}',
                          style: TextStyle(
                            fontSize: AkTypography.sm,
                            color: c.fgSecondary,
                            height: 1.5,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              SelectableText(
                characterPlainText(module.desc),
                style: TextStyle(
                  fontSize: AkTypography.md,
                  height: AkTypography.lhBody,
                  color: c.fg,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                alignment: WrapAlignment.end,
                children: [
                  AkButton(
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.xs,
                    icon: Icons.copy_outlined,
                    label: '复制出处',
                    onPressed: () => unawaited(
                      _copyTextWithSource(
                        sourceLabel,
                        characterPlainText(module.desc),
                      ),
                    ),
                  ),
                  if (widget.collections != null)
                    AkButton(
                      variant: AkButtonVariant.ghost,
                      size: AkControlSize.xs,
                      icon: Icons.bookmark_add_outlined,
                      label: '收藏摘录',
                      onPressed: () => unawaited(
                        _bookmarkExtraText(
                          storyPath:
                              'character-module://${widget.person.id}/${module.id}',
                          chapterName: '${widget.person.name} · 干员模组',
                          storyTitle:
                              module.name.isEmpty ? module.code : module.name,
                          speaker: '',
                          text: characterPlainText(module.desc),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  void _maybeProbeVoices(
    CharacterVoiceLang? lang,
    List<CharacterVoiceLine> voices,
  ) {
    if (lang == null || voices.isEmpty) return;
    final signature = '$_form:${lang.lang}:${voices.length}';
    if (_probedVoiceSignature == signature) return;
    _probedVoiceSignature = signature;
    final map = <String, List<Uri>>{
      for (final v in voices.take(60))
        '${lang.lang}:${v.id}': lang.audioCandidates(v.id),
    };
    unawaited(_voicePlayer.probeCached(map));
  }

  Widget _voicesTab(CharacterDetail detail) {
    final c = AkControlTheme.colorsOf(context);
    final allVoices = _voicesForForm(detail);
    final langs = detail.langsForForm(_form);
    final activeLang = _effectiveVoiceLang(detail);
    if (allVoices.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '此形态暂无已收录的语音记录。',
            textAlign: TextAlign.center,
            style: TextStyle(color: c.fgMuted),
          ),
        ),
      );
    }
    _maybeProbeVoices(activeLang, allVoices);

    final query = _voiceQuery.trim().toLowerCase();
    final filtered = allVoices.where((v) {
      if (_voiceCategory.isNotEmpty && v.category != _voiceCategory) {
        return false;
      }
      if (query.isEmpty) return true;
      return v.title.toLowerCase().contains(query) ||
          v.text.toLowerCase().contains(query) ||
          v.id.toLowerCase().contains(query);
    }).toList();

    return AnimatedBuilder(
      animation: _voicePlayer,
      builder: (context, _) => CustomScrollView(
        key: PageStorageKey('character-voices-${widget.person.id}-$_form'),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (langs.isNotEmpty) ...[
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final lang in langs)
                          AkChip(
                            key: ValueKey('voice-lang-${lang.lang}'),
                            label: lang.displayLabel,
                            selected: activeLang?.lang == lang.lang,
                            onTap: () {
                              if (activeLang?.lang == lang.lang) return;
                              unawaited(_voicePlayer.stop());
                              setState(() {
                                _selectedVoiceLang = lang.lang;
                                _probedVoiceSignature = '';
                              });
                            },
                          ),
                      ],
                    ),
                    if (activeLang != null && activeLang.cv.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        'CV：${activeLang.cv.join(' / ')} · 语音音频按需联网并进入共享缓存',
                        style: TextStyle(
                          fontSize: AkTypography.sm,
                          color: c.fgMuted,
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                  ],
                  AkInput(
                    key: const Key('character-voice-search'),
                    prefixIcon: Icons.search,
                    hintText: '搜索语音标题或台词文本',
                    onChanged: (value) => setState(() => _voiceQuery = value),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (code, label) in _voiceCategories)
                        AkChip(
                          key: ValueKey('voice-cat-${code.isEmpty ? 'all' : code}'),
                          label: label,
                          selected: _voiceCategory == code,
                          onTap: () => setState(() => _voiceCategory = code),
                        ),
                    ],
                  ),
                  if (filtered.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Text(
                        '没有匹配的语音台词。',
                        style: TextStyle(color: c.fgMuted),
                      ),
                    ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
            sliver: SliverList.separated(
              itemCount: filtered.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final voice = filtered[index];
                final playKey = '${activeLang?.lang ?? 'default'}:${voice.id}';
                final isLoading = _voicePlayer.isLoadingKey(playKey);
                final isPlaying = _voicePlayer.isPlayingKey(playKey);
                final isCached = _voicePlayer.isCached(playKey);
                final error = _voicePlayer.errorOf(playKey);
                final progress = _voicePlayer.progressOf(playKey);
                final highlighted =
                    widget.highlightVoiceId != null &&
                    widget.highlightVoiceId == voice.id;
                final sourceLabel =
                    '${widget.person.name} · 语音「${voice.title}」';
                return AkPanel(
                  key: ValueKey('character-voice-${voice.id}'),
                  borderColor: highlighted || isPlaying ? c.accent : null,
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          AkTag(voice.id, tone: AkTagTone.subtle),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              voice.title,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: AkTypography.base,
                                color: c.fg,
                              ),
                            ),
                          ),
                          if (isCached)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: Icon(
                                Icons.offline_pin_outlined,
                                size: 15,
                                color: c.fgMuted,
                                semanticLabel: '已缓存',
                              ),
                            ),
                          if (activeLang != null)
                            AkButton(
                              key: ValueKey('voice-play-${voice.id}'),
                              variant: isPlaying
                                  ? AkButtonVariant.primary
                                  : AkButtonVariant.outline,
                              size: AkControlSize.xs,
                              icon: isLoading
                                  ? Icons.hourglass_top
                                  : (isPlaying
                                        ? Icons.stop_rounded
                                        : Icons.play_arrow_rounded),
                              label: isLoading
                                  ? '加载中'
                                  : (isPlaying ? '停止' : '试听'),
                              onPressed: () => unawaited(
                                _voicePlayer.toggle(
                                  playKey,
                                  activeLang.audioCandidates(voice.id),
                                ),
                              ),
                            ),
                        ],
                      ),
                      if (isPlaying || isLoading) ...[
                        const SizedBox(height: 6),
                        SizedBox(
                          height: 2,
                          child: LayoutBuilder(
                            builder: (context, constraints) => Stack(
                              children: [
                                Container(color: c.borderSubtle),
                                Container(
                                  width: isLoading
                                      ? constraints.maxWidth * 0.3
                                      : constraints.maxWidth * progress,
                                  color: c.accent,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                      if (voice.unlock.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          voice.unlock,
                          style: TextStyle(
                            fontSize: AkTypography.xs,
                            color: c.fgMuted,
                          ),
                        ),
                      ],
                      if (error != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          error,
                          style: TextStyle(
                            fontSize: AkTypography.xs,
                            color: c.danger,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      SelectableText(
                        characterPlainText(voice.text),
                        style: TextStyle(
                          fontSize: AkTypography.md,
                          height: 1.6,
                          color: c.fg,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        alignment: WrapAlignment.end,
                        children: [
                          AkButton(
                            variant: AkButtonVariant.ghost,
                            size: AkControlSize.xs,
                            icon: Icons.copy_outlined,
                            label: '复制出处',
                            onPressed: () => unawaited(
                              _copyTextWithSource(
                                sourceLabel,
                                '${widget.person.name}：${characterPlainText(voice.text)}',
                              ),
                            ),
                          ),
                          if (widget.collections != null)
                            AkButton(
                              variant: AkButtonVariant.ghost,
                              size: AkControlSize.xs,
                              icon: Icons.bookmark_add_outlined,
                              label: '收藏摘录',
                              onPressed: () => unawaited(
                                _bookmarkExtraText(
                                  storyPath:
                                      'character-voice://${widget.person.id}/${voice.id}',
                                  chapterName: '${widget.person.name} · 干员语音',
                                  storyTitle: voice.title,
                                  speaker: widget.person.name,
                                  text: characterPlainText(voice.text),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _zoom(String url, {String? title}) async => showAkDialog<void>(
    context: context,
    barrierColor: AkSemantic.hudOverlay.bgOverlay,
    builder: (context) => AkHudScope(
      child: Dialog.fullscreen(
        backgroundColor: AkEditorStageTokens.stageBackdrop,
        child: Scaffold(
          backgroundColor: AkEditorStageTokens.stageBackdrop,
          appBar: AkAppBar(title: title ?? widget.person.name),
          body: InteractiveViewer(
            minScale: 1,
            maxScale: 4,
            child: SizedBox.expand(
              child: CharacterPortrait(
                store: widget.store,
                url: url,
                name: widget.person.name,
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _skinStoryCard(CharacterArtwork skin) {
    final c = AkControlTheme.colorsOf(context);
    final sourceLabel =
        '${widget.person.name} · 时装「${skin.title.isEmpty ? skin.label : skin.title}」';
    final copyBody = [
      if (skin.brand.isNotEmpty) '系列：${skin.brand}',
      if (skin.dialog.isNotEmpty) skin.dialog,
      if (skin.description.isNotEmpty) skin.description,
      if (skin.usage.isNotEmpty) skin.usage,
    ].join('\n');
    return AkPanel(
      key: ValueKey('character-skin-info-${skin.skinId}'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                skin.title.isEmpty ? skin.label : skin.title,
                style: TextStyle(
                  fontSize: AkTypography.lg,
                  fontWeight: FontWeight.w700,
                  color: c.fg,
                ),
              ),
              if (skin.brand.isNotEmpty)
                AkTag(skin.brand, tone: AkTagTone.accentSoft),
              if (skin.obtain.isNotEmpty)
                AkTag(skin.obtain, tone: AkTagTone.outline),
            ],
          ),
          if (skin.drawer.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '画师：${skin.drawer}',
              style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
            ),
          ],
          if (skin.description.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.bgSurface2,
                border: Border(left: BorderSide(color: c.accent, width: 2)),
              ),
              child: SelectableText(
                characterPlainText(skin.description),
                style: TextStyle(
                  fontSize: AkTypography.md,
                  height: 1.55,
                  color: c.fg,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
          if (skin.dialog.isNotEmpty) ...[
            const SizedBox(height: 10),
            SelectableText(
              characterPlainText(skin.dialog),
              style: TextStyle(
                fontSize: AkTypography.md,
                height: AkTypography.lhBody,
                color: c.fgSecondary,
              ),
            ),
          ],
          if (skin.usage.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              characterPlainText(skin.usage),
              style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
            ),
          ],
          if (copyBody.isNotEmpty) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.xs,
                icon: Icons.copy_outlined,
                label: '复制时装文案',
                onPressed: () =>
                    unawaited(_copyTextWithSource(sourceLabel, copyBody)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _gallery(CharacterDetail detail) {
    final c = AkControlTheme.colorsOf(context);
    final allArts = _arts(detail);
    if (allArts.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '暂无通过校验的立绘。图片缺失不影响档案阅读。',
            textAlign: TextAlign.center,
            style: TextStyle(color: c.fgMuted),
          ),
        ),
      );
    }

    if (!_appliedSkinHighlight &&
        widget.highlightSkinId != null &&
        widget.highlightSkinId!.isNotEmpty) {
      _appliedSkinHighlight = true;
      final idx = allArts.indexWhere(
        (a) =>
            a.skinId == widget.highlightSkinId ||
            a.title == widget.highlightSkinId,
      );
      if (idx >= 0) {
        _artIndex = idx;
      }
    }

    final hasRegular = allArts.any((a) => a.isRegular);
    final hasSkin = allArts.any((a) => a.isSkin);
    final hasAvg = allArts.any((a) => a.isAvg);
    final categoryCount =
        (hasRegular ? 1 : 0) + (hasSkin ? 1 : 0) + (hasAvg ? 1 : 0);

    final arts = switch (_galleryFilter) {
      _GalleryFilter.all => allArts,
      _GalleryFilter.regular => allArts.where((a) => a.isRegular).toList(),
      _GalleryFilter.skin => allArts.where((a) => a.isSkin).toList(),
      _GalleryFilter.avg => allArts.where((a) => a.isAvg).toList(),
    };
    final visibleArts = arts.isEmpty ? allArts : arts;
    final currentIndex = _artIndex.clamp(0, visibleArts.length - 1);
    final selected = visibleArts[currentIndex];

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 760;
        final portraitViewer = AkContextMenuRegion<String>(
          key: const Key('character-gallery-portrait-context'),
          enableLongPress: true,
          mobileSheetTitle: selected.label,
          itemBuilder: (context, _) => [
            AkMenuEntry.header(selected.label),
            const AkMenuEntry(
              value: 'zoom',
              icon: Icons.zoom_in,
              label: '全屏放大查看',
            ),
            if (visibleArts.length > 1) ...[
              const AkMenuEntry.divider(),
              AkMenuEntry(
                value: 'prev',
                icon: Icons.chevron_left,
                enabled: currentIndex > 0,
                label: '上一张立绘',
              ),
              AkMenuEntry(
                value: 'next',
                icon: Icons.chevron_right,
                enabled: currentIndex < visibleArts.length - 1,
                label: '下一张立绘',
              ),
            ],
          ],
          onSelected: (action) => switch (action) {
            'zoom' => unawaited(
              _zoom(selected.url, title: '${widget.person.name} · ${selected.label}'),
            ),
            'prev' when currentIndex > 0 => setState(
              () => _artIndex = currentIndex - 1,
            ),
            'next' when currentIndex < visibleArts.length - 1 => setState(
              () => _artIndex = currentIndex + 1,
            ),
            _ => null,
          },
          child: GestureDetector(
            onTap: () => unawaited(
              _zoom(selected.url, title: '${widget.person.name} · ${selected.label}'),
            ),
            child: _portrait(selected.url, height: selected.isSkin && wide ? 460 : 440),
          ),
        );

        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
          children: [
            if (categoryCount >= 2) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  AkChip(
                    key: const Key('gallery-filter-all'),
                    label: '全部 (${allArts.length})',
                    selected: _galleryFilter == _GalleryFilter.all,
                    onTap: () => setState(() {
                      _galleryFilter = _GalleryFilter.all;
                      _artIndex = 0;
                    }),
                  ),
                  if (hasRegular)
                    AkChip(
                      key: const Key('gallery-filter-regular'),
                      label:
                          '常规立绘 (${allArts.where((a) => a.isRegular).length})',
                      selected: _galleryFilter == _GalleryFilter.regular,
                      onTap: () => setState(() {
                        _galleryFilter = _GalleryFilter.regular;
                        _artIndex = 0;
                      }),
                    ),
                  if (hasSkin)
                    AkChip(
                      key: const Key('gallery-filter-skin'),
                      label: '时装 (${allArts.where((a) => a.isSkin).length})',
                      selected: _galleryFilter == _GalleryFilter.skin,
                      onTap: () => setState(() {
                        _galleryFilter = _GalleryFilter.skin;
                        _artIndex = 0;
                      }),
                    ),
                  if (hasAvg)
                    AkChip(
                      key: const Key('gallery-filter-avg'),
                      label: '剧情立绘 (${allArts.where((a) => a.isAvg).length})',
                      selected: _galleryFilter == _GalleryFilter.avg,
                      onTap: () => setState(() {
                        _galleryFilter = _GalleryFilter.avg;
                        _artIndex = 0;
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < visibleArts.length; i++)
                  AkChip(
                    label:
                        '${visibleArts[i].label}${visibleArts[i].kind == 'avg' ? ' ${i + 1}' : ''}',
                    selected: visibleArts[i] == selected,
                    onTap: () => setState(() => _artIndex = i),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            if (selected.isSkin && wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 6, child: portraitViewer),
                  const SizedBox(width: 16),
                  Expanded(flex: 5, child: _skinStoryCard(selected)),
                ],
              )
            else ...[
              portraitViewer,
              if (selected.isSkin) ...[
                const SizedBox(height: 12),
                _skinStoryCard(selected),
              ],
            ],
            const SizedBox(height: 12),
            Center(
              child: AkButton(
                variant: AkButtonVariant.outline,
                size: AkControlSize.sm,
                onPressed: () => _zoom(
                  selected.url,
                  title: '${widget.person.name} · ${selected.label}',
                ),
                icon: Icons.zoom_in,
                label: '放大查看',
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '图片按需联网，已加载图片会进入共享缓存。',
              textAlign: TextAlign.center,
              style: TextStyle(color: c.fgMuted, fontSize: AkTypography.sm),
            ),
          ],
        );
      },
    );
  }

  List<AkMenuEntry<String>> _snippetMenuEntries(CharacterSnippet snippet) => [
    AkMenuEntry.header(
      snippet.speaker.isEmpty ? widget.person.name : snippet.speaker,
    ),
    if (widget.onReplay != null)
      AkMenuEntry(
        value: 'replay',
        icon: Icons.play_circle_outline,
        enabled: !_opening,
        label: '回放此处',
      ),
    if (widget.collections != null)
      const AkMenuEntry(
        value: 'bookmark',
        icon: Icons.bookmark_add_outlined,
        label: '收藏到摘录本…',
      ),
    const AkMenuEntry(
      value: 'copy',
      icon: Icons.copy_outlined,
      label: '复制台词与出处',
    ),
    if (widget.onSearchAllLines != null) ...[
      const AkMenuEntry.divider(),
      const AkMenuEntry(
        value: 'search_all',
        icon: Icons.manage_search,
        label: '搜索该人物全部台词',
      ),
    ],
  ];

  void _handleSnippetMenuAction(
    CharacterStory story,
    CharacterSnippet snippet,
    String action,
  ) {
    switch (action) {
      case 'replay':
        unawaited(_replay(story, snippet));
      case 'bookmark':
        unawaited(_bookmarkSnippet(story, snippet));
      case 'copy':
        unawaited(_copySnippet(story, snippet));
      case 'search_all':
        if (widget.onSearchAllLines != null) {
          Navigator.of(context).pop();
          widget.onSearchAllLines!(widget.person);
        }
    }
  }

  Widget _appearance(CharacterAppearance appearance, CharacterStory story) {
    final c = AkControlTheme.colorsOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AkPanel(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              story.title.isEmpty ? story.path : story.title,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: c.fg,
                fontSize: AkTypography.base,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '已识别 ${appearance.lineCount} 句',
              style: TextStyle(color: c.fgMuted, fontSize: AkTypography.sm),
            ),
            for (final snippet in appearance.snippets)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                // 正文使用 SelectableText 支持划词，片段整区仅响应桌面右键；说话人标题支持长按。
                child: AkContextMenuRegion<String>(
                  key: ValueKey(
                    'character-snippet-context-${story.path}-${snippet.commandIndex}',
                  ),
                  enableLongPress: false,
                  itemBuilder: (context, _) => _snippetMenuEntries(snippet),
                  onSelected: (action) =>
                      _handleSnippetMenuAction(story, snippet, action),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AkContextMenuRegion<String>(
                        enableLongPress: true,
                        itemBuilder: (context, _) =>
                            _snippetMenuEntries(snippet),
                        onSelected: (action) =>
                            _handleSnippetMenuAction(story, snippet, action),
                        child: Text(
                          snippet.speaker,
                          style: TextStyle(
                            color: c.fgMuted,
                            fontSize: AkTypography.sm,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        characterPlainText(snippet.text),
                        style: TextStyle(
                          height: 1.6,
                          color: c.fg,
                          fontSize: AkTypography.md,
                        ),
                      ),
                      if (widget.onReplay != null)
                        Align(
                          alignment: Alignment.centerRight,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: AkButton(
                              variant: AkButtonVariant.ghost,
                              size: AkControlSize.xs,
                              onPressed: _opening
                                  ? null
                                  : () => _replay(story, snippet),
                              icon: Icons.play_circle_outline,
                              label: '回放此处',
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _appearances(CharacterDetail detail) {
    final c = AkControlTheme.colorsOf(context);
    final query = _chapterQuery.trim().toLowerCase();
    final groups = <String, List<CharacterAppearance>>{};
    for (final appearance in detail.appearances) {
      final story = widget.index.stories[appearance.story];
      if (story == null ||
          !'${story.chapter} ${story.title}'.toLowerCase().contains(query)) {
        continue;
      }
      groups.putIfAbsent(story.chapter, () => []).add(appearance);
    }
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: AkInput(
                        prefixIcon: Icons.search,
                        hintText: '筛选篇章或剧情标题',
                        onChanged: (value) =>
                            setState(() => _chapterQuery = value),
                      ),
                    ),
                    if (widget.onSearchAllLines != null &&
                        detail.appearances.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      AkButton(
                        key: const Key('character-search-all-lines'),
                        variant: AkButtonVariant.outline,
                        size: AkControlSize.sm,
                        icon: Icons.manage_search,
                        label: '全部台词',
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onSearchAllLines!(widget.person);
                        },
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                if (detail.appearances.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Text(
                      '暂无已识别的出场记录；这不代表人物从未登场。',
                      style: TextStyle(color: c.fgMuted),
                    ),
                  ),
                if (detail.appearances.isNotEmpty && groups.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Text('没有匹配的篇章。', style: TextStyle(color: c.fgMuted)),
                  ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
          sliver: SliverList.builder(
            itemCount: groups.length,
            itemBuilder: (context, index) {
              final chapter = groups.keys.elementAt(index);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: AkAccordion(
                  key: ValueKey('${widget.person.id}:$chapter'),
                  initiallyExpanded: _expandedChapters.contains(chapter),
                  onExpansionChanged: (open) => setState(() {
                    if (open) {
                      _expandedChapters.add(chapter);
                    } else {
                      _expandedChapters.remove(chapter);
                    }
                  }),
                  title: chapter.isEmpty ? '其他篇章' : chapter,
                  subtitle: '${groups[chapter]!.length} 幕已识别出场',
                  children: [
                    for (final appearance in groups[chapter]!)
                      _appearance(
                        appearance,
                        widget.index.stories[appearance.story]!,
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  List<AkTabItem> _buildTabItems(CharacterDetail detail) {
    final formModules = _modulesForForm(detail);
    final formVoices = _voicesForForm(detail);
    final arts = _arts(detail);
    final hasSkins = arts.any((a) => a.isSkin);
    return [
      for (final tab in _availableTabs)
        switch (tab) {
          CharacterDetailTab.profile => const AkTabItem(
            key: Key('character-tab-profile'),
            label: '档案',
          ),
          CharacterDetailTab.modules => AkTabItem(
            key: const Key('character-tab-modules'),
            label: '模组',
            badge: formModules.isEmpty ? null : '${formModules.length}',
          ),
          CharacterDetailTab.voices => AkTabItem(
            key: const Key('character-tab-voices'),
            label: '语音',
            badge: formVoices.isEmpty ? null : '${formVoices.length}',
          ),
          CharacterDetailTab.gallery => AkTabItem(
            key: const Key('character-tab-gallery'),
            label: hasSkins ? '立绘与时装' : '立绘',
            badge: arts.isEmpty ? null : '${arts.length}',
          ),
          CharacterDetailTab.appearances => AkTabItem(
            key: const Key('character-tab-appearances'),
            label: '出场',
            badge: detail.appearances.isEmpty
                ? null
                : '${detail.appearances.length}',
          ),
        },
    ];
  }

  @override
  Widget build(BuildContext context) {
    final collections = widget.collections;
    final tabs = _availableTabs;
    final selectedTabIndex = tabs.indexOf(_activeTab).clamp(0, tabs.length - 1);
    return Scaffold(
      appBar: AkAppBar(
        title: widget.person.name,
        actions: [
          if (collections != null)
            AnimatedBuilder(
              animation: collections,
              builder: (context, _) {
                final favorited = collections.isCharacterFavorited(
                  widget.person.id,
                );
                return AkIconButton(
                  key: const Key('character-favorite-btn'),
                  size: AkControlSize.sm,
                  tooltip: favorited ? '取消收藏人物' : '收藏人物',
                  selected: favorited,
                  icon: favorited ? Icons.bookmark : Icons.bookmark_border,
                  onPressed: () async {
                    try {
                      final added = await collections.toggleCharacter(
                        widget.person,
                      );
                      if (context.mounted) {
                        AkToast.show(
                          context,
                          added
                              ? '已收藏「${widget.person.name}」'
                              : '已取消收藏「${widget.person.name}」',
                          tone: AkToastTone.info,
                        );
                      }
                    } catch (_) {
                      if (context.mounted) {
                        AkToast.show(
                          context,
                          '收藏保存失败，请检查存储权限或稍后重试',
                          tone: AkToastTone.danger,
                        );
                      }
                    }
                  },
                );
              },
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: FutureBuilder<CharacterDetail>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return CharacterLoadError(
                    onRetry: () => setState(() {
                      _future = widget.repository.loadDetail(
                        widget.person,
                        reload: true,
                      );
                    }),
                  );
                }
                final detail = snapshot.data;
                if (detail == null) {
                  return const Center(child: AkSpinner(size: 28));
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _identity(),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: AkTabs(
                        selectedIndex: selectedTabIndex,
                        onSelected: (i) => _selectTab(tabs[i]),
                        items: _buildTabItems(detail),
                      ),
                    ),
                    Expanded(
                      child: switch (_activeTab) {
                        CharacterDetailTab.profile => _profile(detail),
                        CharacterDetailTab.modules => _modulesTab(detail),
                        CharacterDetailTab.voices => _voicesTab(detail),
                        CharacterDetailTab.gallery => _gallery(detail),
                        CharacterDetailTab.appearances => _appearances(detail),
                      },
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
