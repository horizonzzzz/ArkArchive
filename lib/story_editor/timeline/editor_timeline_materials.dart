import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_materials.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

class TimelineMaterial {
  const TimelineMaterial(this.type, this.key, [this.asset, this.semanticLabel]);
  final FieldType type;
  final String key;
  final EditorAsset? asset;
  final String? semanticLabel;
  String get label => semanticLabel ?? asset?.name ?? key;
}

class TimelineMaterialBox extends StatefulWidget {
  const TimelineMaterialBox({
    super.key,
    required this.project,
    required this.resources,
    required this.storage,
    this.onInsertMaterial,
    this.onReplaceSelected,
    this.canReplaceSelected,
  });
  final EditorProject project;
  final EditorPreviewResources resources;
  final EditorStorage storage;

  /// 通过右键菜单直接将素材插入播放头后的目标轨道。
  final void Function(TimelineMaterial material, {String? characterSlot})?
  onInsertMaterial;

  /// 通过右键菜单替换当前选中轨道片段的素材。
  final ValueChanged<TimelineMaterial>? onReplaceSelected;
  final bool Function(FieldType type)? canReplaceSelected;

  @override
  State<TimelineMaterialBox> createState() => _TimelineMaterialBoxState();
}

class _TimelineMaterialBoxState extends State<TimelineMaterialBox> {
  static const _types = {
    FieldType.background: '背景',
    FieldType.cg: 'CG',
    FieldType.character: '立绘',
    FieldType.music: 'BGM',
  };
  static const _imageTypes = {
    FieldType.background,
    FieldType.cg,
    FieldType.character,
  };
  static final _projectReferences = Expando<Set<(FieldType, String)>>();
  static final _beatReferences = Expando<Set<(FieldType, String)>>();
  final _picked = <(FieldType, String), TimelineMaterial>{};
  var _type = FieldType.background;
  bool _showRecent = false;
  Future<EditorMaterialIndex>? _listeningMaterialIndex;
  EditorMaterialIndex? _materialIndex;

  @override
  void initState() {
    super.initState();
    _syncMaterialIndex();
  }

  @override
  void didUpdateWidget(covariant TimelineMaterialBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncMaterialIndex();
  }

  void _syncMaterialIndex() {
    final future = widget.resources.materialIndex;
    if (identical(future, _listeningMaterialIndex)) return;
    _listeningMaterialIndex = future;
    future
        .then((index) {
          if (!mounted || !identical(future, _listeningMaterialIndex)) return;
          setState(() => _materialIndex = index);
        })
        .catchError((_) {});
  }

  static Set<(FieldType, String)> _scan(List<EditCommand> commands) {
    final references = <(FieldType, String)>{};
    for (final command in commands) {
      final parsed = command.parsedRaw;
      if (command.raw != null && parsed == null) continue;
      final fields = editorFields[parsed?.tag ?? command.tag]?.$2 ?? const [];
      final args = parsed?.args ?? command.args;
      for (final field in fields) {
        final key = args[field.key] ?? '';
        if (_types.containsKey(field.type) &&
            key.isNotEmpty &&
            key != 'char_empty') {
          references.add((field.type, key));
        }
      }
    }
    return references;
  }

  Set<(FieldType, String)> get _references =>
      _projectReferences[widget.project] ??= {
        for (final scene in widget.project.scenes)
          for (final beat in scene.beats)
            ...(_beatReferences[beat.commands] ??= _scan(beat.commands)),
      };

  /// 按作品常用素材键还原素材类型；找不到对应引用或本地文件时跳过。
  TimelineMaterial? _materialFor(String key) {
    for (final (type, reference) in _references) {
      if (reference == key) {
        return TimelineMaterial(type, key, widget.project.assets[key]);
      }
    }
    final asset = widget.project.assets[key];
    if (asset != null) {
      return TimelineMaterial(
        asset.isImage ? FieldType.background : FieldType.music,
        key,
        asset,
      );
    }
    return null;
  }

  Future<void> _pick() async {
    final type = _type;
    final result = await showAkDialog<(String, EditorAsset?)>(
      context: context,
      builder: (_) => EditorMaterialPicker(
        field: EditorField('material', _types[type]!, type),
        current: '',
        resources: widget.resources,
        assets: widget.project.assets,
        embeddedBytes: widget.project.embeddedPrtsBytes,
        storage: widget.storage,
      ),
    );
    if (!mounted || result == null || result.$1.isEmpty) return;
    setState(
      () => _picked[(type, result.$1)] = TimelineMaterial(
        type,
        result.$1,
        result.$2 ?? widget.project.assets[result.$1],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final assets =
        <(FieldType, String), TimelineMaterial>{
              for (final asset in widget.project.assets.values)
                if (asset.isImage == _imageTypes.contains(_type))
                  (_type, asset.key): TimelineMaterial(_type, asset.key, asset),
              for (final (type, key) in _references)
                if (type == _type)
                  (type, key): TimelineMaterial(
                    type,
                    key,
                    widget.project.assets[key],
                  ),
              ..._picked,
            }.values
            .where(
              (item) =>
                  item.type == _type &&
                  (!item.key.startsWith('local_') || item.asset != null),
            )
            .toList();
    final c = AkControlTheme.colorsOf(context);
    final recent = <TimelineMaterial>[];
    for (final key in widget.project.recentMaterials) {
      final material = _materialFor(key);
      if (material != null) recent.add(material);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 42,
          child: Row(
            children: [
              const SizedBox(width: 8),
              Text(
                '素材箱',
                style: TextStyle(
                  fontSize: AkTypography.sm,
                  fontWeight: FontWeight.w600,
                  color: c.fgSecondary,
                ),
              ),
              const SizedBox(width: 8),
              AkSelect<FieldType>(
                value: _type,
                size: AkControlSize.sm,
                mobileSheetTitle: '素材类型',
                onChanged: (value) {
                  if (value != null) setState(() => _type = value);
                },
                items: [
                  for (final entry in _types.entries)
                    AkMenuEntry(value: entry.key, label: entry.value),
                ],
              ),
              const SizedBox(width: 4),
              AkIconButton(
                size: AkControlSize.sm,
                tooltip: '从目录或本地添加素材',
                onPressed: _pick,
                icon: Icons.add,
              ),
              const SizedBox(width: 6),
              AkIconButton(
                size: AkControlSize.sm,
                tooltip: _showRecent ? '收起常用素材' : '展开常用素材',
                onPressed: () => setState(() => _showRecent = !_showRecent),
                icon: _showRecent ? Icons.expand_less : Icons.expand_more,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: assets.isEmpty
                    ? Text(
                        '添加素材后拖入轨道或参数字段',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AkTypography.sm,
                          color: c.fgMuted,
                        ),
                      )
                    : AkHorizontalScroll(
                        // 素材卡支持长按拖入轨道，禁用鼠标拖拽滚条避免与拖放冲突，保留滚轮与左右翻页按钮。
                        enableMouseDrag: false,
                        builder: (_, controller) => ListView.separated(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          itemCount: assets.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 5),
                          itemBuilder: (context, index) {
                          final baseMaterial = assets[index];
                          final details = _materialIndex?.describe(
                            type: baseMaterial.type,
                            key: baseMaterial.key,
                            localAsset: baseMaterial.asset,
                          );
                          final displayLabel =
                              details?.label ?? baseMaterial.label;
                          final rawKey = details?.rawKey ?? baseMaterial.key;
                          final subtitle = details?.subtitle ?? '';
                          final material = TimelineMaterial(
                            baseMaterial.type,
                            rawKey,
                            baseMaterial.asset,
                            displayLabel,
                          );
                          final tooltip = [
                            displayLabel,
                            if (subtitle.isNotEmpty) subtitle,
                            if (rawKey != displayLabel) '原始键：$rawKey',
                            '拖放或右键操作',
                          ].join('\n');
                          final menuHeader = rawKey != displayLabel
                              ? '$displayLabel ($rawKey)'
                              : displayLabel;
                          final chip = ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 170),
                            child: AkChip(
                              label: displayLabel,
                              tooltip: tooltip,
                            ),
                          );
                          final canReplace =
                              widget.onReplaceSelected != null &&
                              (widget.canReplaceSelected?.call(material.type) ??
                                  false);
                          final isPicked = _picked.containsKey((
                            material.type,
                            material.key,
                          ));
                          return AkContextMenuRegion<String>(
                            itemBuilder: (_, _) => [
                              AkMenuEntry.header(menuHeader),
                              if (widget.onInsertMaterial != null) ...[
                                if (material.type == FieldType.character) ...[
                                  const AkMenuEntry(
                                    value: 'insert_l',
                                    label: '插入到左立绘（播放头后）',
                                    icon: Icons.align_horizontal_left,
                                  ),
                                  const AkMenuEntry(
                                    value: 'insert_m',
                                    label: '插入到中立绘（播放头后）',
                                    icon: Icons.align_horizontal_center,
                                  ),
                                  const AkMenuEntry(
                                    value: 'insert_r',
                                    label: '插入到右立绘（播放头后）',
                                    icon: Icons.align_horizontal_right,
                                  ),
                                ] else
                                  AkMenuEntry(
                                    value: 'insert',
                                    label: '插入到${_types[material.type]}轨（播放头后）',
                                    icon: Icons.playlist_add,
                                  ),
                              ],
                              if (canReplace)
                                const AkMenuEntry(
                                  value: 'replace',
                                  label: '替换当前选中片段素材',
                                  icon: Icons.swap_horiz,
                                ),
                              const AkMenuEntry(
                                value: 'copy_key',
                                label: '复制素材键名',
                                icon: Icons.copy,
                              ),
                              if (isPicked) ...[
                                const AkMenuEntry.divider(),
                                const AkMenuEntry(
                                  value: 'remove_picked',
                                  label: '从常用箱移除',
                                  icon: Icons.close,
                                  danger: true,
                                ),
                              ],
                            ],
                            onSelected: (action) {
                              switch (action) {
                                case 'insert':
                                  widget.onInsertMaterial?.call(material);
                                case 'insert_l':
                                  widget.onInsertMaterial?.call(
                                    material,
                                    characterSlot: 'l',
                                  );
                                case 'insert_m':
                                  widget.onInsertMaterial?.call(
                                    material,
                                    characterSlot: 'm',
                                  );
                                case 'insert_r':
                                  widget.onInsertMaterial?.call(
                                    material,
                                    characterSlot: 'r',
                                  );
                                case 'replace':
                                  widget.onReplaceSelected?.call(material);
                                case 'copy_key':
                                  unawaited(
                                    Clipboard.setData(
                                      ClipboardData(text: material.key),
                                    ),
                                  );
                                  AkToast.show(
                                    context,
                                    '已复制素材键名：${material.key}',
                                  );
                                case 'remove_picked':
                                  setState(
                                    () => _picked.remove((
                                      material.type,
                                      material.key,
                                    )),
                                  );
                              }
                            },
                            child: LongPressDraggable<TimelineMaterial>(
                              key: ValueKey((
                                'timeline-material',
                                material.type,
                                material.key,
                              )),
                              delay: const Duration(milliseconds: 150),
                              data: material,
                              dragAnchorStrategy: pointerDragAnchorStrategy,
                              feedback: Material(
                                color: Colors.transparent,
                                child: chip,
                              ),
                              childWhenDragging: Opacity(
                                opacity: .4,
                                child: chip,
                              ),
                              child: MouseRegion(
                                cursor: SystemMouseCursors.grab,
                                child: chip,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
              ),
            ],
          ),
        ),
        if (_showRecent)
          SizedBox(
            height: 34,
            child: Row(
              children: [
                const SizedBox(width: 8),
                Text(
                  '常用',
                  style: TextStyle(
                    fontSize: AkTypography.sm,
                    fontWeight: FontWeight.w600,
                    color: c.fgSecondary,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: recent.isEmpty
                      ? Text(
                          '插入或替换素材后会记录在这里，点击即可再次使用',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AkTypography.sm,
                            color: c.fgMuted,
                          ),
                        )
                      : AkHorizontalScroll(
                          builder: (_, controller) => ListView.separated(
                            controller: controller,
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            itemCount: recent.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 5),
                            itemBuilder: (context, index) {
                              final material = recent[index];
                              return AkChip(
                                label: material.label,
                                tooltip: '插入 ${material.key}',
                                onTap: () => widget.onInsertMaterial?.call(
                                  material,
                                  characterSlot:
                                      material.type == FieldType.character
                                      ? 'm'
                                      : null,
                                ),
                              );
                            },
                          ),
                        ),
                ),
                const SizedBox(width: 8),
              ],
            ),
          ),
      ],
    );
  }
}
