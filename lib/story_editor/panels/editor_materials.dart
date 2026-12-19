import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_material_cards.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';

/// 会话级「最近使用」记录，按素材类型隔离，跨弹窗实例保留。
const _recentLimit = 12;
final _recentByType = <FieldType, List<_PickedMaterial>>{};

/// 清空会话级最近使用记录，避免测试之间互相影响。
@visibleForTesting
void debugResetRecentMaterials() => _recentByType.clear();

class _PickedMaterial {
  const _PickedMaterial(this.key, this.label, this.asset);

  final String key;
  final String label;
  final EditorAsset? asset;
}

class EditorMaterialPicker extends StatefulWidget {
  const EditorMaterialPicker({
    super.key,
    required this.field,
    required this.current,
    required this.resources,
    required this.assets,
    required this.storage,
  });

  final EditorField field;
  final String current;
  final EditorPreviewResources resources;
  final Map<String, EditorAsset> assets;
  final EditorStorage storage;

  @override
  State<EditorMaterialPicker> createState() => _EditorMaterialPickerState();
}

class _EditorMaterialPickerState extends State<EditorMaterialPicker> {
  static const _pageSize = 24;
  static final _emptyCatalog = MediaCatalog(
    variables: const {},
    characters: const {},
    backgroundPpu: const {},
  );

  final _searchController = TextEditingController();
  final _player = AudioPlayer();
  final _audioFiles = EditorAudioFiles();

  String _query = '';
  String _category = '全部';

  /// 音频按出处活动筛选；其他素材类型始终为「全部」。
  String _activity = '全部';
  int _page = 0;

  EditorMaterialIndex? _index;
  MediaCatalog? _catalog;
  List<String> _effects = const [];
  List<String> _cgKeys = const [];

  List<EditorMaterialItem> _allItems = const [];
  List<String> _categories = const ['全部'];
  List<String> _activities = const ['全部'];
  Map<String, List<String>> _itemStories = const {};
  List<EditorMaterialItem> _filteredItems = const [];
  EditorMaterialItem? _currentCharacter;

  EditorMaterialItem? _activeCharacter;
  String? _activeAppearanceKey;

  bool _loading = true;
  bool _cgOffline = false;
  Object? _error;
  String? _playing;
  bool _continuous = false;
  bool _cachedOnly = false;
  bool _catalogOffline = false;
  final _failedAudio = <String>{};

  /// 连续选择模式下本次弹窗内已选但尚未提交的素材。
  String? _pickedKey;
  EditorAsset? _pickedAsset;

  bool get _isOffline => _cgOffline || _catalogOffline;

  List<_PickedMaterial> get _recent =>
      _recentByType[widget.field.type] ?? const [];

  bool get _isImage => const {
    FieldType.background,
    FieldType.cg,
    FieldType.character,
  }.contains(widget.field.type);

  bool get _usesThumbnailGrid => _isImage || widget.field.type == FieldType.fx;

  String get _normalizedCurrent => (_pickedKey ?? widget.current).trim();

  bool get _isCurrentEmpty =>
      _pickedKey == null &&
      (_normalizedCurrent.isEmpty ||
          (widget.field.type == FieldType.character &&
              _normalizedCurrent.toLowerCase() == 'char_empty'));

  bool get _hasCurrent => !_isCurrentEmpty;

  String get _emptyReturnKey =>
      widget.field.type == FieldType.character ? 'char_empty' : '';

  String get _searchHint => switch (widget.field.type) {
    FieldType.character => '搜索人物名、别名、阵营、活动或资源键',
    FieldType.background || FieldType.cg => '搜索场景名、活动篇章或资源键',
    FieldType.music || FieldType.sound => '搜索曲名、活动篇章或资源键',
    FieldType.fx => '搜索特效名称',
    _ => '搜索素材名称或命令键',
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final type = widget.field.type;
    try {
      final index = await widget.resources.materialIndex;
      if (!mounted) return;
      _index = index;

      if (type == FieldType.fx) {
        _catalog = _emptyCatalog;
        _effects = await widget.resources.effects();
        if (!mounted) return;
        _rebuildData(resetPage: false);
        setState(() => _loading = false);
        return;
      }

      if (type == FieldType.cg) {
        _catalog = _emptyCatalog;
        final staticCgs = index.data.cgs.keys.toList();
        _cgKeys = staticCgs;
        if (staticCgs.isNotEmpty) {
          _rebuildData(resetPage: false);
          setState(() => _loading = false);
          unawaited(_refreshCgImages(hadStaticCgs: true));
        } else {
          await _refreshCgImages(hadStaticCgs: false);
          if (mounted) setState(() => _loading = false);
        }
        return;
      }

      _catalog = await widget.resources.pickerCatalog();
      if (!mounted) return;
      _rebuildData(resetPage: false);
      setState(() => _loading = false);
      unawaited(_refreshCatalogInBackground());
    } catch (_) {
      if (!mounted) return;
      if (_index != null) {
        _catalog ??= _emptyCatalog;
        _rebuildData(resetPage: false);
      }
      setState(() {
        _error = '素材目录读取失败，请检查资源目录或稍后重试';
        _loading = false;
      });
    }
  }

  Future<void> _refreshCgImages({required bool hadStaticCgs}) async {
    try {
      final merged = await widget.resources.cgImages();
      if (!mounted) return;
      setState(() {
        _cgKeys = merged;
        _cgOffline = widget.resources.cgOffline;
        _error = null;
        _rebuildData(resetPage: false);
      });
    } catch (_) {
      if (!mounted) return;
      final hasLocalImages = widget.assets.values.any((asset) => asset.isImage);
      setState(() {
        if (hadStaticCgs || hasLocalImages || widget.resources.cgOffline) {
          _cgOffline = true;
          _rebuildData(resetPage: false);
        } else {
          _error = '素材目录读取失败，请检查资源目录或稍后重试';
        }
      });
    }
  }

  Future<void> _refreshCatalogInBackground() async {
    try {
      final refreshed = await widget.resources.refreshPickerCatalog();
      if (!mounted || identical(refreshed, _catalog)) {
        return;
      }
      setState(() {
        _catalog = refreshed;
        _rebuildData(resetPage: false);
      });
    } catch (_) {
      // 后台刷新失败时保留包内目录，只把选择器标记为离线。
      if (mounted) setState(() => _catalogOffline = true);
    }
  }

  void _rebuildData({required bool resetPage}) {
    final index = _index;
    if (index == null) return;
    final catalog = _catalog ?? _emptyCatalog;
    final type = widget.field.type;

    _allItems = type == FieldType.character
        ? index.buildCharacterGroups(catalog, widget.assets)
        : index.buildFlatItems(
            type,
            catalog,
            widget.assets,
            cgs: _cgKeys,
            effects: _effects,
          );

    final categories = index.categories(type, _allItems);
    _categories = categories.isEmpty ? const ['全部'] : categories;
    if (!_categories.contains(_category)) {
      _category = _categories.first;
    }

    _itemStories = const {};
    _activities = const ['全部'];
    if (type == FieldType.music || type == FieldType.sound) {
      final stories = <String, List<String>>{};
      final counts = <String, int>{};
      for (final item in _allItems) {
        final meta = index.data.audio[item.key.trim().toLowerCase()];
        if (meta == null || meta.stories.isEmpty) continue;
        stories[item.key] = meta.stories;
        for (final story in meta.stories) {
          counts[story] = (counts[story] ?? 0) + 1;
        }
      }
      _itemStories = stories;
      // 只保留至少覆盖 2 条音频的活动，避免下拉列表被单曲篇章淹没。
      final ordered = counts.entries.where((entry) => entry.value > 1).toList()
        ..sort((a, b) {
          final byCount = b.value.compareTo(a.value);
          return byCount != 0 ? byCount : a.key.compareTo(b.key);
        });
      _activities = ['全部', for (final entry in ordered) entry.key];
      if (!_activities.contains(_activity)) _activity = '全部';
    } else if (_activity != '全部') {
      _activity = '全部';
    }

    _currentCharacter = null;
    if (type == FieldType.character && _hasCurrent) {
      for (final item in _allItems) {
        if (item.containsKey(_normalizedCurrent)) {
          _currentCharacter = item;
          break;
        }
      }
    }

    final active = _activeCharacter;
    if (active != null) {
      EditorMaterialItem? updated;
      for (final item in _allItems) {
        if (item.key == active.key) {
          updated = item;
          break;
        }
      }
      updated ??= _allItems
          .where((item) => item.containsKey(active.key))
          .firstOrNull;
      if (updated != null && updated.appearances.isNotEmpty) {
        _activeCharacter = updated;
        final hasAppearance = updated.appearances.any(
          (appearance) => appearance.key == _activeAppearanceKey,
        );
        if (!hasAppearance) {
          _activeAppearanceKey = updated.appearances.first.key;
        }
      }
    }

    _rebuildFiltered(resetPage: resetPage);
  }

  bool _matchesCategory(EditorMaterialItem item, String category) {
    if (category == '全部') return true;
    if (category == '常用') return item.common;
    if (category == '本地上传') {
      return item.localAsset != null || item.category == '本地上传';
    }
    return item.category == category;
  }

  bool _matchesActivity(EditorMaterialItem item) {
    if (_activity == '全部') return true;
    return _itemStories[item.key]?.contains(_activity) ?? false;
  }

  void _rebuildFiltered({required bool resetPage}) {
    _filteredItems = [
      for (final item in _allItems)
        if (_matchesCategory(item, _category) &&
            _matchesActivity(item) &&
            (!_cachedOnly || _isCachedItem(item)) &&
            item.matches(_query))
          item,
    ];
    if (resetPage) {
      _page = 0;
      return;
    }
    final pageCount = (_filteredItems.length / _pageSize).ceil();
    if (pageCount <= 0) {
      _page = 0;
    } else if (_page >= pageCount) {
      _page = pageCount - 1;
    }
  }

  void _onSelectLevel1Item(EditorMaterialItem item) {
    if (widget.field.type == FieldType.character &&
        item.localAsset == null &&
        item.appearances.isNotEmpty) {
      _enterCharacterDetail(item);
      return;
    }
    _choose(item.key, item.label, item.localAsset);
  }

  void _enterCharacterDetail(EditorMaterialItem character) {
    if (character.localAsset != null || character.appearances.isEmpty) {
      _choose(character.key, character.label, character.localAsset);
      return;
    }
    final query = _query.trim().toLowerCase();
    var initial =
        character.appearances.where((a) => a.containsKey(query)).firstOrNull ??
        character.appearances.first;
    if (_hasCurrent) {
      for (final appearance in character.appearances) {
        if (appearance.containsKey(_normalizedCurrent)) {
          initial = appearance;
          break;
        }
      }
    }
    setState(() {
      _activeCharacter = character;
      _activeAppearanceKey = initial.key;
    });
  }

  void _exitCharacterDetail() {
    widget.resources.releaseThumbnailBodies();
    setState(() {
      _activeCharacter = null;
      _activeAppearanceKey = null;
    });
  }

  void _clearSelection() {
    Navigator.pop(context, (_emptyReturnKey, null));
  }

  void _choose(String key, String label, EditorAsset? asset) {
    _rememberRecent(_PickedMaterial(key, label, asset));
    if (!_continuous) {
      Navigator.pop(context, (key, asset));
      return;
    }
    setState(() {
      _pickedKey = key;
      _pickedAsset = asset;
    });
  }

  void _finish() {
    final key = _pickedKey;
    Navigator.pop(context, key == null ? null : (key, _pickedAsset));
  }

  void _rememberRecent(_PickedMaterial picked) {
    final recent = _recentByType.putIfAbsent(widget.field.type, () => []);
    recent.removeWhere((item) => item.key == picked.key);
    recent.insert(0, picked);
    if (recent.length > _recentLimit) {
      recent.removeRange(_recentLimit, recent.length);
    }
  }

  /// 已缓存判定：本地素材始终可用，其余以预览资源的缺失记录为准。
  bool _isCachedItem(EditorMaterialItem item) =>
      item.localAsset != null ||
      !widget.resources.mediaUnavailable(widget.field.type, item.key);

  EditorAppearance _resolveActiveAppearance(EditorMaterialItem character) {
    final key = _activeAppearanceKey;
    if (key != null) {
      for (final appearance in character.appearances) {
        if (appearance.key == key) return appearance;
      }
    }
    return character.appearances.first;
  }

  Future<void> _upload() async {
    try {
      final file = await widget.storage.pickMedia(image: _isImage);
      if (file == null || !mounted) return;
      final (name, bytes) = file;
      var width = 0, height = 0;
      if (_isImage) {
        final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        try {
          final descriptor = await ui.ImageDescriptor.encoded(buffer);
          width = descriptor.width;
          height = descriptor.height;
          descriptor.dispose();
        } finally {
          buffer.dispose();
        }
      }
      if (!mounted) return;
      final asset = EditorAsset.create(
        name,
        bytes,
        width: width,
        height: height,
      );
      if (widget.assets.containsKey(asset.key)) {
        _choose(asset.key, asset.key, asset);
        return;
      }
      final used = widget.assets.values.fold<int>(
        0,
        (sum, item) => sum + item.bytes.length,
      );
      if (used + asset.bytes.length > maxProjectBytes) {
        if (mounted) {
          AkToast.show(
            context,
            '作品素材已达 96 MiB 上限，请先在作品素材管理中清理未引用素材',
            tone: AkToastTone.danger,
          );
        }
        return;
      }
      if (mounted) _choose(asset.key, asset.key, asset);
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '素材无法使用，请确认文件格式和大小', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _play(EditorMaterialItem item) async {
    final key = item.key;
    _failedAudio.remove(key);
    if (_playing == key) {
      await _player.stop();
      if (mounted) setState(() => _playing = null);
      return;
    }
    final local = item.localAsset ?? widget.assets[key];
    if (local != null &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.macOS &&
        local.extension == 'ogg') {
      if (mounted) {
        AkToast.show(
          context,
          'macOS 原生播放器不支持 OGG 音频，请改用 MP3 / M4A / WAV',
          tone: AkToastTone.warning,
        );
      }
      return;
    }
    final Uri? uri;
    try {
      uri = local != null
          ? await _audioFiles.resolve(local.uri, () async => local.bytes)
          : _catalog?.audio(key);
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '音频暂时无法试听', tone: AkToastTone.danger);
        setState(() => _failedAudio.add(key));
      }
      return;
    }
    if (!mounted) return;
    if (uri == null) {
      setState(() => _failedAudio.add(key));
      return;
    }
    try {
      await _player.setAudioSource(AudioSource.uri(uri));
      if (mounted) {
        setState(() {
          _playing = key;
          _failedAudio.remove(key);
        });
      }
      await _player.play();
      if (mounted && _playing == key) setState(() => _playing = null);
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '音频暂时无法试听', tone: AkToastTone.danger);
        setState(() => _failedAudio.add(key));
      }
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _player.dispose();
    unawaited(_audioFiles.dispose());
    widget.resources.releaseThumbnailBodies();
    super.dispose();
  }

  Widget _buildCurrentCharacterShortcut(
    BuildContext context,
    EditorMaterialItem character,
    double maxWidth,
  ) {
    final c = AkControlTheme.colorsOf(context);
    final label = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.person_pin_outlined, size: 16, color: c.accent),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            '当前角色：${character.label}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w600,
              color: c.fg,
            ),
          ),
        ),
      ],
    );
    final action = AkButton(
      label: '直达当前角色差分',
      variant: AkButtonVariant.outline,
      size: AkControlSize.sm,
      onPressed: () => _enterCharacterDetail(character),
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: c.accentSubtle,
        border: Border(
          top: BorderSide(color: c.borderSubtle),
          right: BorderSide(color: c.borderSubtle),
          bottom: BorderSide(color: c.borderSubtle),
          left: BorderSide(color: c.accent, width: AkSpacing.barW),
        ),
        borderRadius: AkRadius.none,
      ),
      child: maxWidth < 340
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                label,
                const SizedBox(height: 6),
                Align(alignment: Alignment.centerRight, child: action),
              ],
            )
          : Row(
              children: [
                Expanded(child: label),
                const SizedBox(width: 8),
                action,
              ],
            ),
    );
  }

  Widget _buildLevel1Content(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final results = _filteredItems;
    final pageCount = (results.length / _pageSize).ceil();
    final safePage = pageCount <= 0 ? 0 : _page.clamp(0, pageCount - 1);
    final visible = results
        .skip(safePage * _pageSize)
        .take(_pageSize)
        .toList(growable: false);
    final currentCharacter = _currentCharacter;

    return Column(
      children: [
        AkSearch(
          controller: _searchController,
          hintText: _searchHint,
          compact: true,
          onChanged: (value) => setState(() {
            _query = value;
            _rebuildFiltered(resetPage: true);
          }),
        ),
        const SizedBox(height: AkSpacing.s2),
        if (_recent.isNotEmpty)
          SizedBox(
            height: 32,
            child: AkHorizontalScroll(
              builder: (_, controller) => ListView(
                controller: controller,
                scrollDirection: Axis.horizontal,
                children: [
                  Center(
                    child: Text(
                      '最近使用',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.sm,
                        color: c.fgSecondary,
                      ),
                    ),
                  ),
                  for (final recent in _recent) ...[
                    const SizedBox(width: 6),
                    AkChip(
                      label: recent.label,
                      tooltip: recent.key,
                      selected:
                          _hasCurrent &&
                          recent.key.toLowerCase() ==
                              _normalizedCurrent.toLowerCase(),
                      onTap: () =>
                          _choose(recent.key, recent.label, recent.asset),
                    ),
                  ],
                ],
              ),
            ),
          ),
        if (_recent.isNotEmpty) const SizedBox(height: AkSpacing.s2),
        SizedBox(
          height: 32,
          child: Row(
            children: [
              Expanded(
                child: AkHorizontalScroll(
                  key: const ValueKey('material-category-scroll'),
                  builder: (_, controller) => ListView.separated(
                    controller: controller,
                    scrollDirection: Axis.horizontal,
                    itemCount: _categories.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (_, index) {
                      final value = _categories[index];
                      return AkChip(
                        label: value,
                        selected: _category == value,
                        onTap: () => setState(() {
                          _category = value;
                          _rebuildFiltered(resetPage: true);
                        }),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(width: 6),
              AkChip(
                label: '仅显示已缓存',
                selected: _cachedOnly,
                onTap: () => setState(() {
                  _cachedOnly = !_cachedOnly;
                  _rebuildFiltered(resetPage: true);
                }),
              ),
            ],
          ),
        ),
        if ((widget.field.type == FieldType.music ||
                widget.field.type == FieldType.sound) &&
            _activities.length > 1) ...[
          const SizedBox(height: AkSpacing.s2),
          Row(
            children: [
              Text(
                '出处活动',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.sm,
                  color: c.fgSecondary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: AkSelect<String>(
                  value: _activity,
                  size: AkControlSize.sm,
                  items: [
                    for (final activity in _activities)
                      AkMenuEntry<String>(value: activity, label: activity),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() {
                      _activity = value;
                      _rebuildFiltered(resetPage: true);
                    });
                  },
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: AkSpacing.s2),
        if (_loading)
          const Expanded(child: Center(child: AkSpinner(size: 24)))
        else
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final columns = editorMaterialGridColumns(constraints.maxWidth);
                const spacing = 8.0;
                final cardWidth =
                    ((constraints.maxWidth - spacing * (columns - 1)) / columns)
                        .floorToDouble()
                        .clamp(112.0, double.infinity);

                return ListView(
                  children: [
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AkSpacing.s2),
                        child: AkNotice(
                          text: 'PRTS 素材目录暂不可用\n$_error',
                          tone: AkNoticeTone.warning,
                        ),
                      ),
                    if (_isOffline)
                      const Padding(
                        padding: EdgeInsets.only(bottom: AkSpacing.s2),
                        child: AkNotice(
                          text: '当前处于离线模式：仅可预览和试听已缓存素材',
                          tone: AkNoticeTone.info,
                        ),
                      ),
                    if (currentCharacter != null &&
                        currentCharacter.appearances.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AkSpacing.s2),
                        child: _buildCurrentCharacterShortcut(
                          context,
                          currentCharacter,
                          constraints.maxWidth,
                        ),
                      ),
                    AkListItem(
                      dense: true,
                      selected: _isCurrentEmpty,
                      leading: const Icon(Icons.block),
                      title: const Text('无素材 / 清除'),
                      onTap: _clearSelection,
                    ),
                    const SizedBox(height: AkSpacing.s2),
                    if (_usesThumbnailGrid)
                      Wrap(
                        spacing: spacing,
                        runSpacing: spacing,
                        children: [
                          for (final item in visible)
                            SizedBox(
                              width: cardWidth,
                              height: 204,
                              child: EditorMaterialCard(
                                key: ValueKey(
                                  '${widget.field.type.name}:${item.key}',
                                ),
                                item: item,
                                type: widget.field.type,
                                selected:
                                    _hasCurrent &&
                                    item.containsKey(_normalizedCurrent),
                                resources: widget.resources,
                                onTap: () => _onSelectLevel1Item(item),
                              ),
                            ),
                        ],
                      )
                    else
                      for (final item in visible)
                        EditorMaterialAudioRow(
                          key: ValueKey('audio:${item.key}'),
                          item: item,
                          selected:
                              _hasCurrent &&
                              item.containsKey(_normalizedCurrent),
                          playing: _playing == item.key,
                          failed: _failedAudio.contains(item.key),
                          onTap: () =>
                              _choose(item.key, item.label, item.localAsset),
                          onTogglePlay: () => _play(item),
                        ),
                    if (results.isEmpty && _error == null)
                      const AkListItem(dense: true, title: Text('没有匹配素材')),
                  ],
                );
              },
            ),
          ),
        if (!_loading && pageCount > 1)
          Padding(
            padding: const EdgeInsets.only(top: AkSpacing.s2),
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 4,
              children: [
                AkIconButton(
                  tooltip: '上一页',
                  size: AkControlSize.sm,
                  onPressed: safePage > 0
                      ? () => setState(() => _page = safePage - 1)
                      : null,
                  icon: Icons.chevron_left,
                ),
                Tooltip(
                  message: '选择页数',
                  child: AkSelect<int>(
                    value: safePage,
                    size: AkControlSize.sm,
                    items: List.generate(
                      pageCount,
                      (index) =>
                          AkMenuEntry<int>(value: index, label: '${index + 1}'),
                    ),
                    onChanged: (value) {
                      if (value != null) setState(() => _page = value);
                    },
                  ),
                ),
                Text(
                  '/ $pageCount',
                  style: AkTypography.tabular.copyWith(
                    fontSize: AkTypography.sm,
                    color: c.fgSecondary,
                  ),
                ),
                AkIconButton(
                  tooltip: '下一页',
                  size: AkControlSize.sm,
                  onPressed: safePage + 1 < pageCount
                      ? () => setState(() => _page = safePage + 1)
                      : null,
                  icon: Icons.chevron_right,
                ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final viewportHeight = MediaQuery.sizeOf(context).height;
    final contentHeight = math
        .min(540.0, viewportHeight - 140)
        .clamp(240.0, 540.0);
    final activeCharacter = _activeCharacter;

    return AkDialog(
      size: AkDialogSize.lg,
      showCloseButton: !_continuous,
      actions: _continuous
          ? [AkButton(label: '完成', size: AkControlSize.sm, onPressed: _finish)]
          : const [],
      contentPadding: const EdgeInsets.all(AkSpacing.s3),
      titleWidget: Row(
        children: [
          Expanded(
            child: Text(
              widget.field.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.base,
                fontWeight: FontWeight.w700,
                color: c.fg,
              ),
            ),
          ),
          if (widget.field.type != FieldType.fx)
            AkIconButton(
              tooltip: '上传本地素材',
              size: AkControlSize.sm,
              onPressed: _upload,
              icon: Icons.upload_file,
            ),
          AkSwitch(
            value: _continuous,
            compact: true,
            label: '连续选择',
            semanticLabel: '连续选择：选中素材后不关闭弹窗',
            onChanged: (value) => setState(() {
              _continuous = value;
              if (!value) {
                _pickedKey = null;
                _pickedAsset = null;
              }
            }),
          ),
        ],
      ),
      content: SizedBox(
        height: contentHeight,
        child: activeCharacter != null && activeCharacter.appearances.isNotEmpty
            ? EditorCharacterDetailView(
                character: activeCharacter,
                activeAppearance: _resolveActiveAppearance(activeCharacter),
                current: _normalizedCurrent,
                hasCurrent: _hasCurrent,
                resources: widget.resources,
                onBack: _exitCharacterDetail,
                onSelectAppearance: (appearance) =>
                    setState(() => _activeAppearanceKey = appearance.key),
                onSelectVariant: (variant) =>
                    _choose(variant.key, variant.label, null),
                onClear: _clearSelection,
              )
            : _buildLevel1Content(context),
      ),
    );
  }
}

/// 从本地文件选择器读取图片或音频并封装为作品素材。
///
/// 取消选择、格式不可用或解码失败时返回 null，由调用方决定提示文案。
Future<EditorAsset?> pickEditorAssetFromStorage(
  EditorStorage storage, {
  required bool image,
}) async {
  try {
    final file = await storage.pickMedia(image: image);
    if (file == null) return null;
    final (name, bytes) = file;
    var width = 0;
    var height = 0;
    if (image) {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        width = descriptor.width;
        height = descriptor.height;
        descriptor.dispose();
      } finally {
        buffer.dispose();
      }
    }
    return EditorAsset.create(name, bytes, width: width, height: height);
  } catch (_) {
    return null;
  }
}

/// 素材箱与作品素材管理器共用的音频试听按钮。
class EditorMaterialAudioButton extends StatefulWidget {
  const EditorMaterialAudioButton({
    super.key,
    required this.materialKey,
    required this.resources,
    this.localAsset,
    this.size = AkControlSize.sm,
  });

  final String materialKey;
  final EditorPreviewResources resources;
  final EditorAsset? localAsset;
  final AkControlSize size;

  @override
  State<EditorMaterialAudioButton> createState() =>
      _EditorMaterialAudioButtonState();
}

class _EditorMaterialAudioButtonState extends State<EditorMaterialAudioButton> {
  final _player = AudioPlayer();
  final _audioFiles = EditorAudioFiles();
  bool _playing = false;

  @override
  void dispose() {
    _player.dispose();
    unawaited(_audioFiles.dispose());
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _player.stop();
      if (mounted) setState(() => _playing = false);
      return;
    }
    final local = widget.localAsset;
    if (local != null &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.macOS &&
        local.extension == 'ogg') {
      AkToast.show(
        context,
        'macOS 原生播放器不支持 OGG 音频，请改用 MP3 / M4A / WAV',
        tone: AkToastTone.warning,
      );
      return;
    }
    final Uri? uri;
    try {
      uri = local != null
          ? await _audioFiles.resolve(local.uri, () async => local.bytes)
          : (await widget.resources.pickerCatalog()).audio(widget.materialKey);
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '音频暂时无法试听', tone: AkToastTone.danger);
      }
      return;
    }
    if (!mounted) return;
    if (uri == null) {
      AkToast.show(context, '音频暂时无法试听', tone: AkToastTone.danger);
      return;
    }
    try {
      await _player.setAudioSource(AudioSource.uri(uri));
      if (!mounted) return;
      setState(() => _playing = true);
      await _player.play();
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '音频暂时无法试听', tone: AkToastTone.danger);
      }
    } finally {
      if (mounted) setState(() => _playing = false);
    }
  }

  @override
  Widget build(BuildContext context) => AkIconButton(
    size: widget.size,
    tooltip: _playing ? '停止试听' : '试听音频',
    onPressed: _toggle,
    icon: _playing ? Icons.stop_circle_outlined : Icons.play_circle_outline,
  );
}
