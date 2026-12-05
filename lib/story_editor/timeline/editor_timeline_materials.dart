import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_materials.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

class TimelineMaterial {
  const TimelineMaterial(this.type, this.key, [this.asset]);
  final FieldType type;
  final String key;
  final EditorAsset? asset;
  String get label => asset?.name ?? key;
}

class TimelineMaterialBox extends StatefulWidget {
  const TimelineMaterialBox({
    super.key,
    required this.project,
    required this.resources,
    required this.storage,
  });
  final EditorProject project;
  final EditorPreviewResources resources;
  final EditorStorage storage;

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
  static final _projectReferences = Expando<Set<(FieldType, String)>>();
  static final _beatReferences = Expando<Set<(FieldType, String)>>();
  final _picked = <(FieldType, String), TimelineMaterial>{};
  var _type = FieldType.background;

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

  Future<void> _pick() async {
    final type = _type;
    final result = await showAkDialog<(String, EditorAsset?)>(
      context: context,
      builder: (_) => EditorMaterialPicker(
        field: EditorField('material', _types[type]!, type),
        current: '',
        resources: widget.resources,
        assets: widget.project.assets,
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
                if (asset.isImage == (_type != FieldType.music))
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
    return SizedBox(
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
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    itemCount: assets.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 5),
                    itemBuilder: (context, index) {
                      final material = assets[index];
                      final chip = ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 170),
                        child: AkChip(
                          label: material.label,
                          tooltip: '拖放 ${material.label}',
                        ),
                      );
                      return LongPressDraggable<TimelineMaterial>(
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
                        childWhenDragging: Opacity(opacity: .4, child: chip),
                        child: MouseRegion(
                          cursor: SystemMouseCursors.grab,
                          child: chip,
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
