import 'dart:async';
import 'dart:typed_data';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';

import 'dart:ui' as ui;

import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_player/fx/fx_loader.dart';
import 'package:arknights_story_player/story_player/fx/fx_painter.dart';
import 'package:arknights_story_player/story_player/fx/fx_simulation.dart';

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

class _FxThumbnail extends StatefulWidget {
  const _FxThumbnail({super.key, required this.name, required this.resources});
  final String name;
  final EditorPreviewResources resources;

  @override
  State<_FxThumbnail> createState() => _FxThumbnailState();
}

class _FxThumbnailState extends State<_FxThumbnail> {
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
          : Icon(
              _failed ? Icons.broken_image_outlined : Icons.hourglass_empty,
              color: c.fgMuted,
            ),
    );
  }
}

class _EditorMaterialPickerState extends State<EditorMaterialPicker> {
  final _searchController = TextEditingController();
  String query = '';
  String category = '全部';
  int page = 0;
  static const _pageSize = 24;
  MediaCatalog? catalog;
  List<String> effects = const [];
  CharacterIndex? characters;
  List<String> cgImages = const [];
  bool loading = true;
  Object? error;
  final _player = AudioPlayer();
  final _audioFiles = EditorAudioFiles();
  String? playing;

  bool get image => {
    FieldType.background,
    FieldType.cg,
    FieldType.character,
  }.contains(widget.field.type);

  bool get _usesThumbnailGrid => image || widget.field.type == FieldType.fx;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      if (widget.field.type == FieldType.fx) {
        effects = await widget.resources.effects();
      } else {
        catalog = await widget.resources.prts();
        if (widget.field.type == FieldType.character) {
          try {
            characters = await CharacterRepository().loadIndex();
          } catch (_) {
            // 人物中文索引缺失时仍可按规范资源键选择。
          }
        }
        if (widget.field.type == FieldType.cg) {
          cgImages = await widget.resources.cgImages();
        }
      }
    } catch (_) {
      error = '素材目录读取失败，请检查资源目录或稍后重试';
    }
    if (mounted) setState(() => loading = false);
  }

  List<(String, String)> get matches {
    final items = <(String, String)>[];
    final type = widget.field.type;
    EditorMaterialDetails describe(String key) => EditorMaterialIndex.describe(
      type: type,
      key: key,
      characters: characters,
    );
    if (type == FieldType.fx) {
      items.addAll(effects.map((value) => (value, value)));
    } else if (type == FieldType.cg) {
      items.addAll(cgImages.map((key) => (key, describe(key).label)));
    } else if (catalog != null) {
      final c = catalog!;
      if (type == FieldType.character) {
        for (final entry in c.characters.entries) {
          final key = entry.key;
          items.add((key, describe(key).label));
          final variants = (entry.value as Map)['array'] as List? ?? const [];
          for (final (i, raw) in variants.indexed) {
            if (raw is! Map) continue;
            final alias = raw['alias'];
            final index = (raw['index'] as int? ?? i) + 1;
            final body = (raw['body'] as int? ?? 0) + 1;
            final variant = alias is String && alias.isNotEmpty
                ? '$key@$alias'
                : '$key#$index${body > 1 ? '\$$body' : ''}';
            items.add((variant, describe(variant).label));
          }
        }
      } else if (type == FieldType.background) {
        items.addAll(
          c.backgroundPpu.keys.map((key) => (key, describe(key).label)),
        );
      } else if (!image) {
        for (final value in c.variables.entries) {
          final key = '\$${value.key}';
          final uri = c.audio(key);
          if (uri == null) continue;
          final music = uri.path.toLowerCase().contains('/music/');
          if (music == (type == FieldType.music)) {
            items.add((key, '${value.key} · ${value.value}'));
          }
        }
      }
    }
    final local = type == FieldType.fx
        ? const <(String, String)>[]
        : widget.assets.values
              .where((asset) => asset.isImage == image)
              .map((asset) => (asset.key, '本地 · ${asset.name}'));
    final combined = [...local, ...items].where((entry) {
      final details = describe(entry.$1);
      final inCategory = EditorMaterialIndex.inCategory(
        type: type,
        key: entry.$1,
        category: category,
        characters: characters,
      );
      return inCategory &&
          (EditorMaterialIndex.matches(
                query: query,
                key: entry.$1,
                details: details,
              ) ||
              entry.$2.toLowerCase().contains(query.trim().toLowerCase()));
    });
    return combined.toSet().toList()..sort((a, b) => a.$2.compareTo(b.$2));
  }

  Future<void> _upload() async {
    try {
      final file = await widget.storage.pickMedia(image: image);
      if (file == null || !mounted) return;
      final (name, bytes) = file;
      var width = 0, height = 0;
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
      if (!mounted) return;
      final asset = EditorAsset.create(
        name,
        bytes,
        width: width,
        height: height,
      );
      if (mounted) Navigator.pop(context, (asset.key, asset));
    } catch (e) {
      if (mounted) {
        AkToast.show(context, '素材无法使用，请确认文件格式和大小', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _play(String key) async {
    if (playing == key) {
      await _player.stop();
      if (mounted) setState(() => playing = null);
      return;
    }
    final local = widget.assets[key];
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
          : catalog?.audio(key);
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '音频暂时无法试听', tone: AkToastTone.danger);
      }
      return;
    }
    if (uri == null || !mounted) return;
    try {
      await _player.setAudioSource(AudioSource.uri(uri));
      if (mounted) setState(() => playing = key);
      await _player.play();
      if (mounted && playing == key) setState(() => playing = null);
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '音频暂时无法试听', tone: AkToastTone.danger);
      }
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _player.dispose();
    unawaited(_audioFiles.dispose());
    super.dispose();
  }

  Widget _materialTile(String key, String label) {
    final c = AkControlTheme.colorsOf(context);
    final local = widget.assets[key];
    if (_usesThumbnailGrid) {
      final selected = key == widget.current;
      return SizedBox(
        width: 156,
        height: 194,
        child: AkCard(
          selected: selected,
          backgroundColor: selected ? c.accentSubtle : c.bgSurface,
          padding: const EdgeInsets.all(8),
          onTap: () => Navigator.pop(context, (key, local)),
          child: Column(
            children: [
              Expanded(child: _thumbnail(key, local)),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.sm,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: c.fg,
                ),
              ),
              Text(
                key,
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
      );
    }
    return AkListItem(
      dense: true,
      selected: key == widget.current,
      leading: _thumbnail(key, local),
      title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: label == key
          ? null
          : Text(key, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: AkIconButton(
        tooltip: playing == key ? '停止试听' : '试听',
        size: AkControlSize.sm,
        onPressed: () => _play(key),
        icon: playing == key ? Icons.stop : Icons.play_arrow,
      ),
      onTap: () => Navigator.pop(context, (key, local)),
    );
  }

  Widget _thumbnail(String key, EditorAsset? local) {
    if (!image) {
      if (widget.field.type == FieldType.fx) {
        return _FxThumbnail(
          key: ValueKey(key),
          name: key,
          resources: widget.resources,
        );
      }
      return const Icon(Icons.music_note);
    }
    if (local != null) {
      return Image.memory(
        local.bytes,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.contain,
      );
    }
    final uri = widget.field.type == FieldType.character
        ? catalog?.character(key)?.body
        : catalog?.image(key, cg: widget.field.type == FieldType.cg);
    if (uri == null) return const Icon(Icons.image_outlined);
    return FutureBuilder<Uint8List>(
      key: ValueKey(uri),
      future: widget.resources.loadBytes(uri),
      builder: (_, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: AkSpinner(size: 20));
        }
        if (!snapshot.hasData) return const Icon(Icons.broken_image_outlined);
        return Image.memory(
          snapshot.data!,
          width: double.infinity,
          height: double.infinity,
          fit: BoxFit.contain,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final results = matches;
    final pageCount = (results.length / _pageSize).ceil();
    final visible = results.skip(page * _pageSize).take(_pageSize);
    return AkDialog(
      size: AkDialogSize.lg,
      showCloseButton: true,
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
        ],
      ),
      content: SizedBox(
        height: math.min(540, MediaQuery.sizeOf(context).height - 140),
        child: Column(
          children: [
            AkSearch(
              controller: _searchController,
              hintText: '搜索素材名称或命令键',
              compact: true,
              onChanged: (v) => setState(() {
                query = v;
                page = 0;
              }),
            ),
            const SizedBox(height: AkSpacing.s2),
            SizedBox(
              height: 32,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final value in EditorMaterialIndex.categories(
                    widget.field.type,
                  ))
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: AkChip(
                        label: value,
                        selected: category == value,
                        onTap: () => setState(() {
                          category = value;
                          page = 0;
                        }),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: AkSpacing.s2),
            if (loading)
              const Expanded(child: Center(child: AkSpinner(size: 24)))
            else
              Expanded(
                child: ListView(
                  children: [
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AkSpacing.s2),
                        child: AkNotice(
                          text: 'PRTS 素材目录暂不可用\n$error',
                          tone: AkNoticeTone.warning,
                        ),
                      ),
                    AkListItem(
                      dense: true,
                      selected:
                          widget.current == '' ||
                          (widget.field.type == FieldType.character &&
                              widget.current == 'char_empty'),
                      leading: const Icon(Icons.block),
                      title: const Text('无素材 / 清除'),
                      onTap: () => Navigator.pop(context, (
                        widget.field.type == FieldType.character
                            ? 'char_empty'
                            : '',
                        null,
                      )),
                    ),
                    const SizedBox(height: AkSpacing.s2),
                    if (_usesThumbnailGrid)
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final entry in visible)
                            _materialTile(entry.$1, entry.$2),
                        ],
                      )
                    else
                      for (final entry in visible)
                        _materialTile(entry.$1, entry.$2),
                    if (results.isEmpty && error == null)
                      const AkListItem(
                        dense: true,
                        title: Text('没有匹配素材'),
                      ),
                  ],
                ),
              ),
            if (!loading && pageCount > 1)
              Padding(
                padding: const EdgeInsets.only(top: AkSpacing.s2),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AkIconButton(
                      tooltip: '上一页',
                      size: AkControlSize.sm,
                      onPressed: page > 0 ? () => setState(() => page--) : null,
                      icon: Icons.chevron_left,
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: '选择页数',
                      child: AkSelect<int>(
                        value: page,
                        size: AkControlSize.sm,
                        items: List.generate(
                          pageCount,
                          (index) => AkMenuEntry<int>(
                            value: index,
                            label: '${index + 1}',
                          ),
                        ),
                        onChanged: (value) {
                          if (value != null) setState(() => page = value);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '/ $pageCount',
                      style: AkTypography.tabular.copyWith(
                        fontSize: AkTypography.sm,
                        color: c.fgSecondary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    AkIconButton(
                      tooltip: '下一页',
                      size: AkControlSize.sm,
                      onPressed: page + 1 < pageCount
                          ? () => setState(() => page++)
                          : null,
                      icon: Icons.chevron_right,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
