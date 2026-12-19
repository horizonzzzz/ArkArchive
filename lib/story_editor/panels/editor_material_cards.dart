import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/fx/fx_loader.dart';
import 'package:arknights_story_player/story_player/fx/fx_painter.dart';
import 'package:arknights_story_player/story_player/fx/fx_simulation.dart';

/// 根据容器可用宽度计算响应式缩略图网格列数。
int editorMaterialGridColumns(double maxWidth) {
  if (maxWidth >= 600) return 4;
  if (maxWidth >= 430) return 3;
  if (maxWidth >= 240) return 2;
  return 1;
}

/// 统一素材缩略图：本地上传直读字节，FX 离屏渲染，PRTS 图片走降采样/合成通道。
class EditorMaterialThumbnail extends StatefulWidget {
  const EditorMaterialThumbnail({
    super.key,
    required this.materialKey,
    required this.type,
    required this.resources,
    this.localAsset,
  });

  final String materialKey;
  final FieldType type;
  final EditorPreviewResources resources;
  final EditorAsset? localAsset;

  @override
  State<EditorMaterialThumbnail> createState() =>
      _EditorMaterialThumbnailState();
}

class _EditorMaterialThumbnailState extends State<EditorMaterialThumbnail> {
  ImageProvider? _provider;
  bool _loading = false;
  int _requestToken = 0;

  bool get _isCharacter => widget.type == FieldType.character;
  bool get _isCg => widget.type == FieldType.cg;
  bool get _isImageType =>
      widget.type == FieldType.background ||
      widget.type == FieldType.cg ||
      widget.type == FieldType.character;

  @override
  void initState() {
    super.initState();
    _syncThumbnail();
  }

  @override
  void didUpdateWidget(covariant EditorMaterialThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.materialKey != widget.materialKey ||
        oldWidget.type != widget.type ||
        oldWidget.resources != widget.resources ||
        oldWidget.localAsset != widget.localAsset) {
      _syncThumbnail();
    }
  }

  void _syncThumbnail({bool refresh = false}) {
    _requestToken++;
    if (widget.localAsset != null || !_isImageType) {
      _provider = null;
      _loading = false;
      return;
    }
    if (!refresh) {
      final cached = widget.resources.peekThumbnail(
        widget.materialKey,
        cg: _isCg,
        isCharacter: _isCharacter,
      );
      if (cached != null) {
        _provider = cached;
        _loading = false;
        return;
      }
    }
    _provider = null;
    _loading = true;
    final token = _requestToken;
    widget.resources
        .loadThumbnail(
          widget.materialKey,
          cg: _isCg,
          isCharacter: _isCharacter,
          refresh: refresh,
        )
        .then((provider) {
          if (!mounted || token != _requestToken) return;
          setState(() {
            _provider = provider;
            _loading = false;
          });
        })
        .catchError((Object _) {
          if (!mounted || token != _requestToken) return;
          setState(() {
            _provider = null;
            _loading = false;
          });
        });
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    if (widget.type == FieldType.fx) {
      return EditorFxThumbnail(
        key: ValueKey('fx:${widget.materialKey}'),
        name: widget.materialKey,
        resources: widget.resources,
      );
    }
    if (!_isImageType) {
      return Icon(
        widget.localAsset != null
            ? Icons.audio_file_outlined
            : Icons.music_note,
        color: c.fgSecondary,
      );
    }
    final local = widget.localAsset;
    if (local != null) {
      return Image.memory(
        local.bytes,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.contain,
      );
    }
    if (_loading) {
      return const Center(child: AkSpinner(size: 20));
    }
    final provider = _provider;
    if (provider == null) {
      return _ThumbnailRetry(onRetry: () => _syncThumbnail(refresh: true));
    }
    return Image(
      image: provider,
      width: double.infinity,
      height: double.infinity,
      fit: BoxFit.contain,
      errorBuilder: (_, _, _) =>
          _ThumbnailRetry(onRetry: () => _syncThumbnail(refresh: true)),
    );
  }
}

/// 缩略图未缓存或加载失败时的点击重试占位块。
class _ThumbnailRetry extends StatelessWidget {
  const _ThumbnailRetry({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onRetry,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.broken_image_outlined, color: c.fgMuted),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              '未缓存或加载失败\n点击重试',
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.overline,
                color: c.fgMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 剧情特效离线预览缩略图。
class EditorFxThumbnail extends StatefulWidget {
  const EditorFxThumbnail({
    super.key,
    required this.name,
    required this.resources,
  });

  final String name;
  final EditorPreviewResources resources;

  @override
  State<EditorFxThumbnail> createState() => _EditorFxThumbnailState();
}

class _EditorFxThumbnailState extends State<EditorFxThumbnail> {
  ui.Image? _preview;
  bool _failed = false;
  static const _size = 256;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    ui.Image? image;
    try {
      final loader = FxLoader(
        storyFxRoot,
        widget.resources.store,
        transient: true,
      );
      final asset = await loader.load(widget.name);
      final textures = <Uri, ui.Image>{};
      try {
        for (final file in asset.textures) {
          final uri = asset.textureUri(file);
          final codec = await ui.instantiateImageCodec(await loader.bytes(uri));
          try {
            textures[uri] = (await codec.getNextFrame()).image;
          } finally {
            codec.dispose();
          }
        }
        final simulation = FxSimulation(asset, loop: true);
        for (var step = 0; step < 30; step++) {
          simulation.advance(1 / 60);
        }
        const stage = Rect.fromLTWH(0, 0, 1280, 720);
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        final scale = math.min(_size / stage.width, _size / stage.height);
        canvas.translate(_size / 2, _size / 2);
        canvas.scale(scale);
        canvas.translate(-stage.center.dx, -stage.center.dy);
        canvas.clipRect(stage);
        final effect = StageEffect(simulation, group: 'effect', layer: 0);
        paintEffects(
          canvas,
          [effect],
          textures,
          'effect',
          afterBlocker: asset.drawAfterBlocker,
        );

        final background = StageEffect(simulation, group: 'bgeffect', layer: 0);
        paintEffects(canvas, [background], textures, 'bgeffect');
        paintScreenOverlays(canvas, stage, [effect]);
        final picture = recorder.endRecording();
        try {
          image = await picture.toImage(_size, _size);
        } finally {
          picture.dispose();
        }
      } finally {
        for (final texture in textures.values) {
          texture.dispose();
        }
      }
    } catch (_) {
      _failed = true;
    }

    if (!mounted) {
      image?.dispose();
      return;
    }
    setState(() => _preview = image);
  }

  @override
  void dispose() {
    _preview?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface2,
        borderRadius: AkRadius.none,
      ),
      child: _preview != null
          ? RawImage(image: _preview, fit: BoxFit.contain)
          : Center(
              child: Icon(
                _failed ? Icons.broken_image_outlined : Icons.hourglass_empty,
                color: c.fgMuted,
              ),
            ),
    );
  }
}

/// 一级素材网格卡片（用于立绘一级人物组、背景、CG、FX）。
class EditorMaterialCard extends StatelessWidget {
  const EditorMaterialCard({
    super.key,
    required this.item,
    required this.type,
    required this.selected,
    required this.resources,
    required this.onTap,
  });

  final EditorMaterialItem item;
  final FieldType type;
  final bool selected;
  final EditorPreviewResources resources;
  final VoidCallback onTap;

  String get _thumbnailKey {
    if (type == FieldType.character &&
        item.appearances.isNotEmpty &&
        item.appearances.first.variants.isNotEmpty) {
      return item.appearances.first.variants.first.key;
    }
    return item.key;
  }

  bool get _showCategoryTag =>
      item.category.isNotEmpty &&
      item.category != '其他' &&
      item.category != '全部';

  String _tooltipMessage() {
    final lines = <String>[item.label];
    if (item.category.isNotEmpty) lines.add('分类：${item.category}');
    if (item.subtitle.isNotEmpty) lines.add(item.subtitle);
    if (item.key != item.label) lines.add('键：${item.key}');
    return lines.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final isCharacter = type == FieldType.character;
    final showKeyLine = !isCharacter && item.key != item.label;
    final showUnmappedCharKey =
        isCharacter &&
        item.localAsset == null &&
        item.category == '其他' &&
        item.key != item.label;

    return Tooltip(
      message: _tooltipMessage(),
      child: AkCard(
        selected: selected,
        backgroundColor: selected ? c.accentSubtle : c.bgSurface,
        padding: const EdgeInsets.all(8),
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(color: c.bgSurface2),
                child: EditorMaterialThumbnail(
                  key: ValueKey('${type.name}:$_thumbnailKey'),
                  materialKey: _thumbnailKey,
                  type: type,
                  resources: resources,
                  localAsset: item.localAsset,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              item.label,
              maxLines: 1,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: c.fg,
              ),
            ),
            if (item.subtitle.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                item.subtitle,
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.overline,
                  color: c.fgSecondary,
                ),
              ),
            ],
            if (_showCategoryTag) ...[
              const SizedBox(height: 3),
              Center(
                child: AkTag(
                  item.category,
                  tone: item.localAsset != null
                      ? AkTagTone.accentSoft
                      : AkTagTone.subtle,
                ),
              ),
            ],
            if (showKeyLine || showUnmappedCharKey) ...[
              const SizedBox(height: 2),
              Text(
                item.key,
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.overline,
                  color: c.fgMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 音频（BGM / 音效）列表行，保留试听并展示语义分类与出场出处。
class EditorMaterialAudioRow extends StatelessWidget {
  const EditorMaterialAudioRow({
    super.key,
    required this.item,
    required this.selected,
    required this.playing,
    required this.onTap,
    required this.onTogglePlay,
    this.failed = false,
  });

  final EditorMaterialItem item;
  final bool selected;
  final bool playing;
  final VoidCallback onTap;
  final VoidCallback onTogglePlay;

  /// 最近一次试听失败；失败后把试听按钮换成重试入口。
  final bool failed;

  bool get _showCategoryTag =>
      item.category.isNotEmpty &&
      item.category != '其他' &&
      item.category != '全部';

  String? _subtitleText() {
    final sub = item.subtitle.trim();
    if (sub.isNotEmpty) {
      if (item.label != item.key && !sub.contains(item.key)) {
        return '$sub · ${item.key}';
      }
      return sub;
    }
    return item.label == item.key ? null : item.key;
  }

  @override
  Widget build(BuildContext context) {
    final subtitleText = _subtitleText();
    return AkListItem(
      dense: true,
      selected: selected,
      showBottomBorder: true,
      leading: Icon(
        item.localAsset != null ? Icons.audio_file_outlined : Icons.music_note,
      ),
      title: Row(
        children: [
          Expanded(
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (_showCategoryTag) ...[
            const SizedBox(width: 6),
            AkTag(
              item.category,
              tone: item.localAsset != null
                  ? AkTagTone.accentSoft
                  : AkTagTone.subtle,
            ),
          ],
        ],
      ),
      subtitle: subtitleText == null
          ? null
          : Text(subtitleText, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: failed
          ? AkButton(
              label: '重试',
              size: AkControlSize.sm,
              variant: AkButtonVariant.outline,
              onPressed: onTogglePlay,
            )
          : AkIconButton(
              tooltip: playing ? '停止试听' : '试听',
              size: AkControlSize.sm,
              onPressed: onTogglePlay,
              icon: playing ? Icons.stop : Icons.play_arrow,
            ),
      onTap: onTap,
    );
  }
}

/// 立绘二级视图：顶部返回与信息、多形象切换胶囊、按需懒加载差分网格。
class EditorCharacterDetailView extends StatelessWidget {
  const EditorCharacterDetailView({
    super.key,
    required this.character,
    required this.activeAppearance,
    required this.current,
    required this.hasCurrent,
    required this.resources,
    required this.onBack,
    required this.onSelectAppearance,
    required this.onSelectVariant,
    required this.onClear,
  });

  final EditorMaterialItem character;
  final EditorAppearance activeAppearance;
  final String current;
  final bool hasCurrent;
  final EditorPreviewResources resources;
  final VoidCallback onBack;
  final ValueChanged<EditorAppearance> onSelectAppearance;
  final ValueChanged<EditorVariant> onSelectVariant;
  final VoidCallback onClear;

  EditorVariant? _matchedVariant() {
    if (!hasCurrent) return null;
    for (final variant in activeAppearance.variants) {
      if (variant.containsKey(current)) return variant;
    }
    return null;
  }

  String _appearanceHeaderMeta() {
    if (activeAppearance.stories.isEmpty) return activeAppearance.key;
    return '${activeAppearance.key} · 出自：${activeAppearance.stories.join('、')}';
  }

  String _appearanceTooltip(EditorAppearance appearance) {
    if (appearance.stories.isEmpty) return appearance.key;
    return '${appearance.key}\n出自：${appearance.stories.join('、')}';
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final matchedVariant = _matchedVariant();
    final isLegacyMatch =
        matchedVariant != null &&
        matchedVariant.key.toLowerCase() != current.trim().toLowerCase();
    final showCategoryTag =
        character.category.isNotEmpty && character.category != '其他';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.only(bottom: AkSpacing.s2),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.borderSubtle)),
          ),
          child: Row(
            children: [
              AkIconButton(
                icon: Icons.arrow_back,
                tooltip: '返回人物列表',
                size: AkControlSize.sm,
                onPressed: onBack,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            character.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: AkTypography.sans,
                              fontSize: AkTypography.md,
                              fontWeight: FontWeight.w700,
                              color: c.fg,
                            ),
                          ),
                        ),
                        if (showCategoryTag) ...[
                          const SizedBox(width: 6),
                          AkTag(character.category),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _appearanceHeaderMeta(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.overline,
                        color: c.fgMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              AkButton(
                label: '清除',
                icon: Icons.block,
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                tooltip: '无素材 / 清除',
                onPressed: onClear,
              ),
            ],
          ),
        ),
        if (isLegacyMatch) ...[
          const SizedBox(height: AkSpacing.s2),
          AkNotice(
            tone: AkNoticeTone.info,
            text: '当前已选 $current（与「${matchedVariant.label}」同图，已对应高亮）；点击任意差分可替换',
          ),
        ],
        if (character.appearances.length >= 2) ...[
          const SizedBox(height: AkSpacing.s2),
          SizedBox(
            height: 32,
            child: AkHorizontalScroll(
              builder: (_, controller) => ListView.separated(
                controller: controller,
                scrollDirection: Axis.horizontal,
                itemCount: character.appearances.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, index) {
                  final appearance = character.appearances[index];
                  final isSelected = appearance.key == activeAppearance.key;
                  final containsCurrent =
                      hasCurrent && appearance.containsKey(current);
                  return AkChip(
                    label: '${appearance.label} (${appearance.variants.length})',
                    icon: !isSelected && containsCurrent
                        ? Icons.check_circle_outline
                        : null,
                    selected: isSelected,
                    tooltip: _appearanceTooltip(appearance),
                    onTap: () => onSelectAppearance(appearance),
                  );
                },
              ),
            ),
          ),
        ],
        const SizedBox(height: AkSpacing.s2),
        Expanded(
          child: activeAppearance.variants.isEmpty
              ? const Center(
                  child: AkListItem(dense: true, title: Text('当前形象暂无可用差分')),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = editorMaterialGridColumns(
                      constraints.maxWidth,
                    );
                    return _VariantGrid(
                      key: ValueKey((activeAppearance.key, columns)),
                      columns: columns,
                      appearance: activeAppearance,
                      selected: matchedVariant,
                      resources: resources,
                      onSelect: onSelectVariant,
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _VariantGrid extends StatefulWidget {
  const _VariantGrid({
    super.key,
    required this.columns,
    required this.appearance,
    required this.selected,
    required this.resources,
    required this.onSelect,
  });
  final int columns;
  final EditorAppearance appearance;
  final EditorVariant? selected;
  final EditorPreviewResources resources;
  final ValueChanged<EditorVariant> onSelect;

  @override
  State<_VariantGrid> createState() => _VariantGridState();
}

class _VariantGridState extends State<_VariantGrid> {
  static const _extent = 196.0;
  static const _gap = 8.0;
  late final ScrollController _scroll;

  @override
  void initState() {
    super.initState();
    final selected = widget.selected;
    final row = selected == null
        ? 0
        : widget.appearance.variants.indexOf(selected) ~/ widget.columns;
    // 直接定位所在行，避免先构建并下载当前表情前面所有行的缩略图。
    _scroll = ScrollController(
      initialScrollOffset: row * (_extent + _gap),
      keepScrollOffset: false,
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GridView.builder(
    controller: _scroll,
    itemCount: widget.appearance.variants.length,
    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: widget.columns,
      crossAxisSpacing: _gap,
      mainAxisSpacing: _gap,
      mainAxisExtent: _extent,
    ),
    itemBuilder: (_, index) {
      final variant = widget.appearance.variants[index];
      return _EditorVariantCard(
        key: ValueKey('variant:${variant.key}'),
        variant: variant,
        selected: variant == widget.selected,
        resources: widget.resources,
        onTap: () => widget.onSelect(variant),
      );
    },
  );
}

class _EditorVariantCard extends StatelessWidget {
  const _EditorVariantCard({
    super.key,
    required this.variant,
    required this.selected,
    required this.resources,
    required this.onTap,
  });

  final EditorVariant variant;
  final bool selected;
  final EditorPreviewResources resources;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final subtitleText = variant.subtitle.isNotEmpty
        ? variant.subtitle
        : (variant.key != variant.label ? variant.key : '');
    return Tooltip(
      message: '${variant.label}\n${variant.key}',
      child: AkCard(
        selected: selected,
        backgroundColor: selected ? c.accentSubtle : c.bgSurface,
        padding: const EdgeInsets.all(8),
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(color: c.bgSurface2),
                child: EditorMaterialThumbnail(
                  key: ValueKey('char:${variant.key}'),
                  materialKey: variant.key,
                  type: FieldType.character,
                  resources: resources,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              variant.label,
              maxLines: 1,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: c.fg,
              ),
            ),
            if (subtitleText.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                subtitleText,
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.overline,
                  color: c.fgMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
