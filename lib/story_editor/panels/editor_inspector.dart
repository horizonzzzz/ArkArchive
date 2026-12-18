import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline_materials.dart';

/// 检查器字段分组（P0-5：内容 / 布局 / 时间 / 高级，高级默认收起）。
enum _FieldGroup { content, layout, timing, advanced }

_FieldGroup _groupOf(String tag, EditorField field) {
  if (field.key == 'name' ||
      field.key == 'text' ||
      field.key == 'image' ||
      field.key == 'key' ||
      field.key == 'slot' ||
      field.key == 'alignment' ||
      field.key == 'r' ||
      field.key == 'g' ||
      field.key == 'b' ||
      field.key == 'a' ||
      field.key == 'effect' ||
      field.key == 'keep' ||
      field.key == 'amount' ||
      field.key == 'type' ||
      field.key == 'to' ||
      field.key == 'blur' ||
      field.key == 'direction' ||
      field.key == 'fillto' ||
      field.key == 'grad' ||
      field.key == 'xstrength' ||
      field.key == 'ystrength' ||
      field.key == 'stop' ||
      field.key == 'xto' ||
      field.key == 'yto' ||
      field.key == 'xscaleto' ||
      field.key == 'yscaleto' ||
      field.key == 'widgetid' ||
      field.key == 'fadestyle' ||
      field.key == 'options' ||
      field.key == 'values' ||
      field.key == 'references' ||
      (tag == 'charslot' &&
          (field.key == 'focus' || field.key == 'action')) ||
      (tag == 'blocker' && field.key == 'style') ||
      (field.key == 'channel' &&
          (tag == 'soundvolume' || tag == 'stopsound'))) {
    return _FieldGroup.content;
  }
  if (field.key == 'x' ||
      field.key == 'y' ||
      field.key == 'xscale' ||
      field.key == 'yscale' ||
      field.key == 'scale' ||
      field.key == 'poszoom' ||
      field.key == 'offsetx' ||
      field.key == 'offsety' ||
      field.key == 'povx' ||
      field.key == 'povy' ||
      field.key == 'zoom' ||
      field.key == 'width' ||
      field.key == 'size' ||
      field.key == 'posfrom' ||
      field.key == 'posto' ||
      field.key == 'screenadapt' ||
      field.key == 'xfrom' ||
      field.key == 'yfrom' ||
      field.key == 'xscalefrom' ||
      field.key == 'yscalefrom' ||
      field.key == 'fillfrom') {
    return _FieldGroup.layout;
  }
  if (field.key == 'fadetime' ||
      field.key == 'duration' ||
      field.key == 'time' ||
      field.key == 'delay' ||
      field.key == 'volume' ||
      field.key == 'crossfade' ||
      field.key == 'loop' ||
      field.key == 'ease' ||
      field.key == 'fadeout') {
    return _FieldGroup.timing;
  }
  if (tag == 'bgeffect' || tag == 'effect') {
    return _FieldGroup.advanced;
  }
  return _FieldGroup.advanced;
}

String _groupTitle(_FieldGroup group) => switch (group) {
  _FieldGroup.content => '内容',
  _FieldGroup.layout => '布局',
  _FieldGroup.timing => '时间与音频',
  _FieldGroup.advanced => '高级',
};

/// 单选与多选检查器组件（P0-5）。
///
/// 保持核心 `TextFormField` 渲染顺序与第一期一致：
/// - `dialogue`: 说话人 (0) -> 台词 (1)
/// - `subtitle`: 文字 (0) -> X (1) -> Y (2) -> 宽度 (3) -> 字号 (4)
class EditorInspector extends StatefulWidget {
  const EditorInspector({
    super.key,
    required this.project,
    required this.commands,
    required this.selectedIndices,
    required this.activeIndex,
    required this.formVersion,
    required this.onUpdateCommand,
    this.focusField,
    required this.onUpdateMany,
    required this.onReplaceSource,
    required this.onPickMedia,
    this.onDropMedia,
    required this.onResetCommand,
    required this.onFocusTypingEnd,
    this.allowDialogueContinuation = true,
    this.expandAdvancedByDefault = false,
    this.materialIndex,
    required this.onContinueDialogue,
  });

  final EditorProject project;
  final List<EditCommand> commands;
  final Set<int> selectedIndices;
  final int activeIndex;
  final int formVersion;
  final String? focusField;
  final void Function(Map<String, String> values, {String? typing})
  onUpdateCommand;
  final void Function(Set<int> indices, Map<String, String> values)
  onUpdateMany;
  final void Function(EditCommand next) onReplaceSource;
  final Future<void> Function(EditorField field) onPickMedia;
  final void Function(EditorField field, TimelineMaterial material)?
  onDropMedia;
  final VoidCallback onResetCommand;
  final void Function(String fieldKey) onFocusTypingEnd;
  final VoidCallback onContinueDialogue;
  final bool allowDialogueContinuation;

  /// 是否默认展开「高级」字段分组（来自系统创作设置）。
  final bool expandAdvancedByDefault;

  /// 当前创作页复用的语义素材索引 Future。
  final Future<EditorMaterialIndex>? materialIndex;

  @override
  State<EditorInspector> createState() => _EditorInspectorState();
}

class _EditorInspectorState extends State<EditorInspector> {
  late bool _advancedExpanded = widget.expandAdvancedByDefault;
  bool _layoutExpanded = true;
  bool _timingExpanded = true;
  Future<EditorMaterialIndex>? _listeningMaterialIndex;
  EditorMaterialIndex? _materialIndex;

  @override
  void initState() {
    super.initState();
    _syncMaterialIndex();
  }

  @override
  void didUpdateWidget(EditorInspector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expandAdvancedByDefault != widget.expandAdvancedByDefault) {
      _advancedExpanded = widget.expandAdvancedByDefault;
    }
    _syncMaterialIndex();
  }

  void _syncMaterialIndex() {
    final future = widget.materialIndex;
    if (identical(future, _listeningMaterialIndex)) return;
    _listeningMaterialIndex = future;
    if (future == null) {
      _materialIndex = null;
      return;
    }
    future
        .then((index) {
          if (!mounted || !identical(future, _listeningMaterialIndex)) return;
          setState(() => _materialIndex = index);
        })
        .catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final validMulti =
        widget.selectedIndices
            .where((i) => i >= 0 && i < widget.commands.length)
            .toList()
          ..sort();
    if (validMulti.length > 1) {
      return _buildMultiInspector(context, validMulti);
    }
    final active =
        widget.activeIndex >= 0 && widget.activeIndex < widget.commands.length
        ? widget.commands[widget.activeIndex]
        : null;
    if (active == null) {
      return const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AkListItem(
            dense: true,
            padding: EdgeInsets.zero,
            title: Text('指令属性'),
            subtitle: Text('未选中指令'),
          ),
        ],
      );
    }
    return _buildSingleInspector(context, active);
  }

  /// 多选混合值检查器（P0-3 / P0-5）：展示共同字段与「多个值」占位，修改后统一写入。
  Widget _buildMultiInspector(BuildContext context, List<int> indices) {
    final c = AkControlTheme.colorsOf(context);
    final selected = [for (final i in indices) widget.commands[i]];
    final tags = selected.map((c) => c.tag).toSet();
    final sameTag = tags.length == 1 ? tags.first : null;
    final definition = sameTag != null ? editorFields[sameTag] : null;
    final commonFields =
        definition != null && selected.every((c) => c.raw == null)
        ? definition.$2
        : _sharedCommonFields(selected);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                sameTag != null && definition != null
                    ? '批量属性 · ${definition.$1}（${indices.length} 条）'
                    : '批量属性（已选 ${indices.length} 条）',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.base,
                  fontWeight: FontWeight.w700,
                  color: c.fg,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '仅修改的字段会统一写入所选指令，未改字段保持原值。',
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: AkTypography.sm,
            color: c.fgMuted,
          ),
        ),
        if (commonFields.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              '所选指令类型不同，无共同可编辑字段；可使用顶部批量操作条复制或删除。',
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                color: c.fgSecondary,
              ),
            ),
          )
        else
          for (final field in commonFields)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _buildMultiField(context, field, indices, selected),
            ),
      ],
    );
  }

  List<EditorField> _sharedCommonFields(List<EditCommand> selected) {
    if (selected.isEmpty || selected.any((c) => c.raw != null)) return const [];
    final sets = [
      for (final c in selected)
        {
          for (final f in editorFields[c.tag]?.$2 ?? const <EditorField>[])
            f.key: f,
        },
    ];
    final first = sets.first;
    final common = <EditorField>[];
    for (final entry in first.entries) {
      if (sets.skip(1).every((m) => m.containsKey(entry.key))) {
        common.add(entry.value);
      }
    }
    return common;
  }

  /// 读取字段在检查器中的有效回显值。
  ///
  /// 枚举显式提供空选项（如 `curtain.direction`、`charslot.focus/action`、
  /// `background.screenadapt`）或特效 `layer`（留空代表清除全部图层）时，
  /// 指令省略该键即表示留空语义，不再回落到新建默认值 `field.initial`。
  String _effectiveFieldValue(EditCommand command, EditorField field) {
    final explicit = command.args[field.key];
    if (explicit != null) return explicit;
    if ((field.type == FieldType.choice && field.options.containsKey('')) ||
        ((command.tag == 'bgeffect' || command.tag == 'effect') &&
            field.key == 'layer')) {
      return '';
    }
    return field.initial;
  }

  Widget _buildMultiField(
    BuildContext context,
    EditorField field,
    List<int> indices,
    List<EditCommand> selected,
  ) {
    final values = {
      for (final c in selected) _effectiveFieldValue(c, field),
    };
    final mixed = values.length > 1;
    final singleVal = mixed ? '' : values.first;
    final idxSet = indices.toSet();
    final key = ValueKey((
      'multi',
      widget.formVersion,
      field.key,
      indices.join(','),
    ));

    if (field.type == FieldType.toggle) {
      return AkListItem.switchTile(
        key: key,
        padding: EdgeInsets.zero,
        title: field.label,
        subtitle: mixed ? '多个值' : null,
        compact: true,
        value: !mixed && (singleVal == 'true' || singleVal == '1'),
        onChanged: (v) => widget.onUpdateMany(idxSet, {field.key: '$v'}),
      );
    }
    if (field.type == FieldType.choice) {
      final c = AkControlTheme.colorsOf(context);
      return Column(
        key: key,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            field.label,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w600,
              color: c.fgSecondary,
            ),
          ),
          const SizedBox(height: 4),
          AkSelect<String>(
            expand: true,
            size: AkControlSize.sm,
            value: !mixed && field.options.containsKey(singleVal)
                ? singleVal
                : null,
            placeholder: mixed ? '多个值' : '请选择',
            items: [
              for (final item in field.options.entries)
                AkMenuEntry(value: item.key, label: item.value),
            ],
            onChanged: (v) {
              if (v != null) widget.onUpdateMany(idxSet, {field.key: v});
            },
          ),
        ],
      );
    }
    return TextFormField(
      key: key,
      initialValue: singleVal,
      decoration: InputDecoration(
        labelText: field.label,
        hintText: mixed ? '多个值（输入后统一写入）' : null,
        border: const OutlineInputBorder(borderRadius: AkRadius.input),
        isDense: true,
      ),
      onFieldSubmitted: (v) => widget.onUpdateMany(idxSet, {field.key: v}),
    );
  }

  Widget _buildSingleInspector(BuildContext context, EditCommand current) {
    final c = AkControlTheme.colorsOf(context);
    final definition = editorFields[current.tag];
    if (definition == null || current.raw != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            definition?.$1 ?? '高级指令',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.lg,
              fontWeight: FontWeight.w700,
              color: c.fg,
            ),
          ),
          const SizedBox(height: 8),
          TextFormField(
            key: ValueKey((widget.formVersion, 'source')),
            initialValue: current.source,
            minLines: 5,
            maxLines: 12,
            keyboardType: TextInputType.multiline,
            decoration: const InputDecoration(
              labelText: '脚本源码',
              helperText: '编辑后会保留为单条指令；格式错误时不会覆盖当前内容。',
              border: OutlineInputBorder(borderRadius: AkRadius.input),
            ),
            onChanged: (source) {
              try {
                final parsed = StoryScript.parse(source).commands;
                if (parsed.length != 1) return;
                widget.onReplaceSource(EditCommand.fromScript(parsed.single));
              } on FormatException {
                // 输入中的半成品等待用户继续编辑。
              }
            },
          ),
        ],
      );
    }

    final fields = definition.$2;
    final byGroup = <_FieldGroup, List<EditorField>>{};
    for (final f in fields) {
      byGroup.putIfAbsent(_groupOf(current.tag, f), () => []).add(f);
    }
    final hasMultipleGroups = byGroup.length > 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                definition.$1,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.lg,
                  fontWeight: FontWeight.w700,
                  color: c.fg,
                ),
              ),
            ),
            if (fields.isNotEmpty)
              AkIconButton(
                tooltip: '重置整条指令参数',
                size: AkControlSize.xs,
                iconSize: 16,
                onPressed: widget.onResetCommand,
                icon: Icons.restart_alt,
              ),
          ],
        ),
        if (current.tag == 'blocker') ...[
          _blockerColorPresets(context, current),
          _commandPresets(context, const [
            ('左滑黑幕', {
              'style': 'slider',
              'inverse': 'false',
              'r': '0',
              'g': '0',
              'b': '0',
              'afrom': '0',
              'a': '1',
              'fadetime': '0.5',
            }),
            ('右滑黑幕', {
              'style': 'slider',
              'inverse': 'true',
              'r': '0',
              'g': '0',
              'b': '0',
              'afrom': '0',
              'a': '1',
              'fadetime': '0.5',
            }),
            ('下划黑幕', {
              'style': 'verticalslider',
              'inverse': 'false',
              'r': '0',
              'g': '0',
              'b': '0',
              'afrom': '0',
              'a': '1',
              'fadetime': '0.5',
            }),
          ]),
        ],
        if (current.tag == 'charslot')
          _commandPresets(context, const [
            ('跳跃', {
              'action': 'jump',
              'power': '20',
              'times': '1',
              'duration': '0.4',
            }),
            ('震动', {
              'action': 'shake',
              'power': '15',
              'times': '10',
              'duration': '0.5',
            }),
            ('拉近 1.2×', {
              'action': 'zoom',
              'scale': '1.2',
              'poszoom': '0.5,0.5',
              'duration': '0.5',
            }),
            ('顶部黑化', {'bstart': '0.2', 'bend': '0.8'}),
            ('清除动作', {
              'action': '',
              'power': '',
              'times': '',
              'scale': '',
              'poszoom': '',
            }),
          ]),
        if (current.tag == 'charactercutin')
          _commandPresets(context, const [
            ('水平展开', {
              'fadestyle': 'horiz_expand_center',
              'width': '220',
              'fadetime': '0.4',
            }),
            ('左向右展开', {
              'fadestyle': 'horiz_expand_left2right',
              'width': '220',
              'fadetime': '0.4',
            }),
            ('关闭窗口', {'name': '', 'fadetime': '0.4'}),
          ]),
        if (current.tag == 'cameraeffect')
          _commandPresets(context, const [
            ('回忆灰度', {
              'effect': 'Grayscale',
              'amount': '1',
              'keep': 'true',
              'fadetime': '0.4',
            }),
            ('轻度褪色', {
              'effect': 'Grayscale',
              'amount': '0.5',
              'keep': 'true',
              'fadetime': '0.4',
            }),
            ('反色', {'effect': 'Colorinverse', 'keep': 'true'}),
            ('清除滤镜', {
              'effect': 'Grayscale',
              'amount': '0',
              'keep': 'false',
              'fadetime': '0.4',
            }),
          ]),
        if (current.tag == 'camerashake') ...[
          _commandPresets(context, const [
            ('轻震', {
              'duration': '0.4',
              'xstrength': '12',
              'ystrength': '12',
              'vibrato': '25',
              'fadeout': 'true',
              'stop': 'false',
            }),
            ('重击', {
              'duration': '0.6',
              'xstrength': '35',
              'ystrength': '35',
              'vibrato': '40',
              'fadeout': 'true',
              'stop': 'false',
            }),
            ('持续震动', {
              'duration': '-1',
              'xstrength': '15',
              'ystrength': '15',
              'vibrato': '30',
              'fadeout': 'false',
              'stop': 'false',
            }),
            ('停止震动', {'stop': 'true'}),
          ]),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '有限时长震动不在静止预览停留，点击播放或全屏试播可预览动态效果。',
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.overline,
                color: c.fgMuted,
              ),
            ),
          ),
        ],
        if (current.tag == 'focusout')
          _commandPresets(context, const [
            ('背景虚化', {'type': 'bg', 'to': '0.8', 'duration': '0.5'}),
            ('立绘虚化', {'type': 'char', 'to': '0.8', 'duration': '0.5'}),
            ('恢复清晰', {'to': '0', 'duration': '0.5'}),
          ]),
        if (current.tag == 'curtain')
          _commandPresets(context, const [
            ('顶部黑边', {
              'direction': '0',
              'fillfrom': '0',
              'fillto': '0.15',
              'a': '1',
              'grad': 'false',
              'fadetime': '0.4',
            }),
            ('底部黑边', {
              'direction': '4',
              'fillfrom': '0',
              'fillto': '0.15',
              'a': '1',
              'grad': 'false',
              'fadetime': '0.4',
            }),
            ('右侧渐变', {
              'direction': '2',
              'fillfrom': '0',
              'fillto': '0.5',
              'a': '1',
              'grad': 'true',
              'fadetime': '0.4',
            }),
            ('清除全部', {'direction': '', 'fadetime': '0.4'}),
          ]),
        if (current.tag == 'backgroundtween' || current.tag == 'imagetween')
          _commandPresets(context, const [
            ('缓慢推进', {
              'xscalefrom': '',
              'yscalefrom': '',
              'xscaleto': '1.15',
              'yscaleto': '1.15',
              'duration': '2',
              'ease': 'OutQuad',
              'loop': 'false',
            }),
            ('缓慢拉远', {
              'xscalefrom': '1.15',
              'yscalefrom': '1.15',
              'xscaleto': '1',
              'yscaleto': '1',
              'duration': '2',
              'ease': 'OutQuad',
              'loop': 'false',
            }),
            ('向右平移', {
              'xfrom': '0',
              'xto': '80',
              'duration': '1.5',
              'ease': 'InOutSine',
              'loop': 'false',
            }),
            ('复位归中', {
              'xto': '0',
              'yto': '0',
              'xscaleto': '1',
              'yscaleto': '1',
              'duration': '0.6',
              'ease': 'OutQuad',
              'loop': 'false',
            }),
          ]),
        if (current.tag == 'decision')
          _decisionRowsEditor(context, current)
        else if (!hasMultipleGroups)
          for (final field in fields)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _field(context, field, current),
            )
        else ...[
          for (final group in _FieldGroup.values)
            if (byGroup[group] != null && byGroup[group]!.isNotEmpty)
              _buildGroupSection(context, group, byGroup[group]!, current),
        ],
        if (current.tag == 'predicate')
          _predicateQuickChips(context, current),
        if (current.tag == 'warp') _warpLabelChips(context, current),
        if (current.tag == 'dialogue' && widget.allowDialogueContinuation) ...[
          const SizedBox(height: 12),
          AkButton(
            key: const ValueKey('continue-dialogue'),
            onPressed: widget.onContinueDialogue,
            icon: Icons.keyboard_return,
            label: '完成并写下一句（Ctrl+Enter）',
            variant: AkButtonVariant.primary,
            size: AkControlSize.sm,
            expand: true,
          ),
        ],
      ],
    );
  }

  Widget _buildGroupSection(
    BuildContext context,
    _FieldGroup group,
    List<EditorField> fields,
    EditCommand current,
  ) {
    final c = AkControlTheme.colorsOf(context);
    final isContent = group == _FieldGroup.content;
    final expanded = switch (group) {
      _FieldGroup.content => true,
      _FieldGroup.layout => _layoutExpanded,
      _FieldGroup.timing => _timingExpanded,
      _FieldGroup.advanced => _advancedExpanded,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!isContent)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: InkWell(
              borderRadius: AkRadius.none,
              onTap: () => setState(() {
                switch (group) {
                  case _FieldGroup.layout:
                    _layoutExpanded = !_layoutExpanded;
                  case _FieldGroup.timing:
                    _timingExpanded = !_timingExpanded;
                  case _FieldGroup.advanced:
                    _advancedExpanded = !_advancedExpanded;
                  case _FieldGroup.content:
                    break;
                }
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Icon(
                      expanded ? Icons.expand_more : Icons.chevron_right,
                      size: 16,
                      color: expanded ? c.accent : c.fgMuted,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _groupTitle(group),
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.sm,
                        fontWeight: FontWeight.w700,
                        color: c.fgSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (expanded) ...[
          if (group == _FieldGroup.layout &&
              (current.tag == 'background' ||
                  current.tag == 'image' ||
                  current.tag == 'subtitle' ||
                  current.tag == 'charslot' ||
                  current.tag == 'character' ||
                  current.tag == 'charactercutin'))
            _quickCoordinateActions(context, current),
          for (final field in fields)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _field(context, field, current),
            ),
        ],
      ],
    );
  }

  /// 坐标快捷操作条（居中 / 重置，P0-5）。
  Widget _quickCoordinateActions(BuildContext context, EditCommand current) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          AkChip(
            label: '居中',
            onTap: () {
              if (current.tag == 'charslot') {
                widget.onUpdateCommand({'posto': '0,0'});
              } else if (current.tag == 'character') {
                widget.onUpdateCommand({
                  'xpos1': '0',
                  'ypos1': '0',
                  'xpos2': '0',
                  'ypos2': '0',
                });
              } else if (current.tag == 'subtitle') {
                final w = double.tryParse(current.value('width')) ?? 800;
                final cx = ((1280 - w) / 2).clamp(0, 1279).toStringAsFixed(0);
                widget.onUpdateCommand({'x': cx, 'y': '300'});
              } else if (current.tag == 'charactercutin') {
                widget.onUpdateCommand({'offsetx': '0', 'offsety': '0'});
              } else {
                widget.onUpdateCommand({'x': '0', 'y': '0'});
              }
            },
          ),
          AkChip(
            label: '重置坐标',
            onTap: () {
              if (current.tag == 'charslot') {
                widget.onUpdateCommand({'posfrom': '', 'posto': '0,0'});
              } else if (current.tag == 'character') {
                widget.onUpdateCommand({
                  'xpos1': '0',
                  'ypos1': '0',
                  'xpos2': '0',
                  'ypos2': '0',
                });
              } else if (current.tag == 'charactercutin') {
                widget.onUpdateCommand({
                  'offsetx': '0',
                  'offsety': '0',
                  'width': '200',
                  'povx': '',
                  'povy': '',
                  'zoom': '',
                });
              } else if (current.tag == 'subtitle') {
                widget.onUpdateCommand({
                  'x': '240',
                  'y': '300',
                  'width': '800',
                  'size': '36',
                });
              } else {
                widget.onUpdateCommand({'x': '0', 'y': '0'});
              }
            },
          ),
        ],
      ),
    );
  }

  /// 通用指令预设芯片组（镜头滤镜 / 震动 / 景深 / 幕布 / 运镜 / 立绘动作 / 切入）。
  Widget _commandPresets(
    BuildContext context,
    List<(String, Map<String, String>)> presets,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final (label, values) in presets)
            AkChip(
              label: label,
              onTap: () => widget.onUpdateCommand(values),
            ),
        ],
      ),
    );
  }

  /// 分支选项（decision）成对行编辑器：值 + 文案 + 禁用开关 + 增删。
  Widget _decisionRowsEditor(BuildContext context, EditCommand current) {
    final c = AkControlTheme.colorsOf(context);
    final rawOpts = current.value('options');
    final rawVals = current.value('values');
    final opts = rawOpts.isEmpty ? [''] : rawOpts.split(';');
    final vals = rawVals.isEmpty ? <String>[] : rawVals.split(';');
    final count = math.max(1, math.max(opts.length, vals.length));
    final rows = [
      for (var i = 0; i < count; i++)
        (
          rawText: i < opts.length ? opts[i] : '',
          value: i < vals.length ? vals[i] : '${i + 1}',
        ),
    ];

    void commit(
      List<({String rawText, String value})> next, {
      String? typing,
    }) {
      widget.onUpdateCommand({
        'options': next.map((r) => r.rawText).join(';'),
        'values': next.map((r) => r.value).join(';'),
      }, typing: typing);
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '选项列表',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w600,
              color: c.fgSecondary,
            ),
          ),
          const SizedBox(height: 6),
          for (var i = 0; i < rows.length; i++) ...[
            Builder(
              builder: (context) {
                final row = rows[i];
                final disabled = row.rawText.startsWith('&');
                final plain = disabled
                    ? row.rawText.substring(1)
                    : row.rawText;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 56,
                        child: Focus(
                          onFocusChange: (focused) {
                            if (!focused) widget.onFocusTypingEnd('decision');
                          },
                          child: TextFormField(
                            key: ValueKey((
                              widget.formVersion,
                              'decision_val_$i',
                            )),
                            initialValue: row.value,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: '值',
                              border: OutlineInputBorder(
                                borderRadius: AkRadius.input,
                              ),
                              isDense: true,
                            ),
                            onChanged: (v) {
                              final updated = [...rows];
                              updated[i] = (
                                rawText: row.rawText,
                                value: v.replaceAll(';', ''),
                              );
                              commit(updated, typing: 'decision');
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Focus(
                          onFocusChange: (focused) {
                            if (!focused) widget.onFocusTypingEnd('decision');
                          },
                          child: TextFormField(
                            key: ValueKey((
                              widget.formVersion,
                              'decision_opt_$i',
                            )),
                            initialValue: plain,
                            decoration: InputDecoration(
                              labelText: '选项 ${i + 1}',
                              border: const OutlineInputBorder(
                                borderRadius: AkRadius.input,
                              ),
                              isDense: true,
                            ),
                            onChanged: (v) {
                              // 避免半角分号破坏分号分隔结构。
                              final safe = v.replaceAll(';', '；');
                              final updated = [...rows];
                              updated[i] = (
                                rawText: disabled ? '&$safe' : safe,
                                value: row.value,
                              );
                              commit(updated, typing: 'decision');
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      AkIconButton(
                        tooltip: disabled ? '取消禁用' : '设为禁用（&前缀）',
                        size: AkControlSize.xs,
                        iconSize: 16,
                        selected: disabled,
                        onPressed: () {
                          final updated = [...rows];
                          updated[i] = (
                            rawText: disabled ? plain : '&$plain',
                            value: row.value,
                          );
                          commit(updated);
                        },
                        icon: Icons.block,
                      ),
                      if (rows.length > 1)
                        AkIconButton(
                          tooltip: '删除选项 ${i + 1}',
                          size: AkControlSize.xs,
                          iconSize: 16,
                          onPressed: () {
                            final updated = [...rows]..removeAt(i);
                            commit(updated);
                          },
                          icon: Icons.delete_outline,
                        ),
                    ],
                  ),
                );
              },
            ),
          ],
          AkButton(
            key: const ValueKey('decision-add-option'),
            label: '添加选项',
            icon: Icons.add,
            variant: AkButtonVariant.standard,
            size: AkControlSize.sm,
            onPressed: () {
              var maxVal = 0;
              for (final r in rows) {
                final n = int.tryParse(r.value.trim());
                if (n != null && n > maxVal) maxVal = n;
              }
              final nextVal = '${maxVal + 1}';
              final updated = [
                ...rows,
                (rawText: '选项 ${rows.length + 1}', value: nextVal),
              ];
              commit(updated);
            },
          ),
          if (rows.length > 4)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '当前共 ${rows.length} 项，播放器建议不超过 4 个选项。',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.overline,
                  color: c.warning,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 查找与当前指令最近的前置 decision（用于 predicate 快捷勾选选项值）。
  EditCommand? _nearestDecision() {
    EditCommand? lastBefore;
    EditCommand? lastAny;
    var foundCurrent = false;
    for (final scene in widget.project.scenes) {
      for (final beat in scene.beats) {
        final isCurrentBeat = identical(beat.commands, widget.commands);
        for (var i = 0; i < beat.commands.length; i++) {
          if (isCurrentBeat && i == widget.activeIndex) {
            foundCurrent = true;
          }
          final cmd = beat.commands[i];
          if (cmd.tag == 'decision') {
            lastAny = cmd;
            if (!foundCurrent) lastBefore = cmd;
          }
        }
      }
    }
    if (foundCurrent && lastBefore != null) return lastBefore;
    for (var i = widget.activeIndex - 1; i >= 0; i--) {
      if (widget.commands[i].tag == 'decision') return widget.commands[i];
    }
    return lastAny;
  }

  Widget _predicateQuickChips(BuildContext context, EditCommand current) {
    final c = AkControlTheme.colorsOf(context);
    final selected = {
      for (final item in current.value('references').split(';'))
        if (item.trim().isNotEmpty) item.trim(),
    };
    final decision = _nearestDecision();
    final options = <(String, String)>[];
    if (decision != null) {
      final opts = decision.value('options').split(';');
      final vals = decision.value('values').split(';');
      for (var i = 0; i < opts.length && i < vals.length; i++) {
        final val = vals[i].trim();
        final label = opts[i].replaceFirst(RegExp(r'^&'), '').trim();
        if (val.isNotEmpty) options.add((val, label));
      }
    }
    void toggleRef(String val) {
      final next = {...selected};
      if (!next.add(val)) next.remove(val);
      final sorted = next.toList()
        ..sort((a, b) {
          final na = int.tryParse(a);
          final nb = int.tryParse(b);
          if (na != null && nb != null) return na.compareTo(nb);
          return a.compareTo(b);
        });
      widget.onUpdateCommand({'references': sorted.join(';')});
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            options.isEmpty ? '快捷操作' : '匹配前置选项',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.overline,
              color: c.fgMuted,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              AkChip(
                label: '全部汇合（放行）',
                selected: selected.isEmpty,
                onTap: () => widget.onUpdateCommand({'references': ''}),
              ),
              for (final (val, label) in options)
                AkChip(
                  label: label.isEmpty ? '选项 $val' : '$val · $label',
                  selected: selected.contains(val),
                  onTap: () => toggleRef(val),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _warpLabelChips(BuildContext context, EditCommand current) {
    final c = AkControlTheme.colorsOf(context);
    final labels = <String>[];
    final seen = <String>{};
    for (final scene in widget.project.scenes) {
      for (final beat in scene.beats) {
        for (final cmd in beat.commands) {
          if (cmd.tag == 'label') {
            final name = cmd.value('name').trim();
            if (name.isNotEmpty && seen.add(name)) labels.add(name);
          }
        }
      }
    }
    if (labels.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          '当前作品尚未创建跳转标签（label），添加标签后可在此一键选择。',
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: AkTypography.overline,
            color: c.fgMuted,
          ),
        ),
      );
    }
    final active = current.value('name').trim();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '已有跳转标签',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.overline,
              color: c.fgMuted,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final name in labels)
                AkChip(
                  label: name,
                  selected: active == name,
                  onTap: () => widget.onUpdateCommand({'name': name}),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 遮罩预设色板（黑场 / 白场 / 半透明黑 / 暖红警告，P0-5）。
  Widget _blockerColorPresets(BuildContext context, EditCommand current) {
    final c = AkControlTheme.colorsOf(context);
    const presets = [
      ('黑场', '0', '0', '0', '1', Color(0xFF000000)),
      ('白场', '1', '1', '1', '1', Color(0xFFFFFFFF)),
      ('半透明黑', '0', '0', '0', '0.5', Color(0x88000000)),
      ('透明清除', '0', '0', '0', '0', Color(0x00000000)),
      ('暗红', '0.5', '0.08', '0.08', '0.6', Color(0x99801414)),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final (label, r, g, b, a, swatch) in presets)
            Semantics(
              button: true,
              label: label,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () =>
                      widget.onUpdateCommand({'r': r, 'g': g, 'b': b, 'a': a}),
                  child: Container(
                    constraints: const BoxConstraints(
                      minHeight: AkSizing.chipHeight,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    decoration: BoxDecoration(
                      color: c.bgSurface2,
                      border: Border.all(color: c.borderStrong),
                      borderRadius: AkRadius.none,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            color: swatch,
                            shape: BoxShape.circle,
                            border: Border.all(color: c.borderStrong),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          label,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.sm,
                            fontWeight: FontWeight.w500,
                            color: c.fgSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _field(BuildContext context, EditorField field, EditCommand current) {
    final c = AkControlTheme.colorsOf(context);
    final value = _effectiveFieldValue(current, field);
    final key = ValueKey((widget.formVersion, field.key));

    if (field.type == FieldType.toggle) {
      return AkListItem.switchTile(
        key: key,
        padding: EdgeInsets.zero,
        title: field.label,
        compact: true,
        value: value == 'true' || value == '1',
        onChanged: (v) => widget.onUpdateCommand({field.key: '$v'}),
      );
    }

    // 枚举字段：<=4 项采用分段按钮（P0-5），更直观且一步切换。
    if (field.type == FieldType.choice) {
      if (field.options.length <= 4) {
        final effective = field.options.containsKey(value)
            ? value
            : field.options.keys.first;
        return Column(
          key: key,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              field.label,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fgSecondary,
              ),
            ),
            const SizedBox(height: 6),
            AkSegmentedControl<String>(
              expand: true,
              segments: [
                for (final item in field.options.entries)
                  AkSegment(value: item.key, label: item.value),
              ],
              selected: effective,
              onChanged: (next) => widget.onUpdateCommand({field.key: next}),
            ),
          ],
        );
      }
      return Column(
        key: key,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            field.label,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w600,
              color: c.fgSecondary,
            ),
          ),
          const SizedBox(height: 4),
          AkSelect<String>(
            expand: true,
            size: AkControlSize.sm,
            value: field.options.containsKey(value) ? value : null,
            items: [
              for (final item in field.options.entries)
                AkMenuEntry(value: item.key, label: item.value),
            ],
            onChanged: (v) {
              if (v != null) widget.onUpdateCommand({field.key: v});
            },
          ),
        ],
      );
    }

    // 媒体字段：缩略图/图标 + 语义名称/原键 + 来源徽标（本地/PRTS）+ 复制/更换/清除按钮（P0-5）。
    if (isMediaField(field.type)) {
      final asset = widget.project.assets[value];
      final isLocal = value.startsWith('local_');
      final details = value.isEmpty
          ? null
          : _materialIndex?.describe(
              type: field.type,
              key: value,
              localAsset: asset,
            );
      final displayName = value.isEmpty
          ? '未选择'
          : (details?.label ?? asset?.name ?? value);
      final rawKey = details?.rawKey ?? value;
      final subtitle = details?.subtitle ?? '';
      final secondaryText = value.isEmpty
          ? null
          : (subtitle.isNotEmpty && rawKey != displayName
                ? '$subtitle · $rawKey'
                : rawKey != displayName
                ? rawKey
                : subtitle.isNotEmpty
                ? subtitle
                : null);
      final tooltipMessage = value.isEmpty
          ? null
          : [
              displayName,
              if (subtitle.isNotEmpty) subtitle,
              if (rawKey.isNotEmpty) '原始键：$rawKey',
            ].join('\n');
      final infoColumn = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  field.label,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.overline,
                    color: c.fgMuted,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (value.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: isLocal ? c.successBg : c.accentSubtle,
                    borderRadius: AkRadius.none,
                  ),
                  child: Text(
                    isLocal ? '本地' : 'PRTS',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: isLocal ? c.success : c.accent,
                    ),
                  ),
                ),
            ],
          ),
          Text(
            displayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.sm,
              color: c.fg,
            ),
          ),
          if (secondaryText != null)
            Text(
              secondaryText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.overline,
                color: c.fgMuted,
              ),
            ),
        ],
      );
      final mediaField = Container(
        key: key,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: c.bgSurface,
          border: Border.all(color: c.border),
          borderRadius: AkRadius.none,
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              color: c.bgSurface2,
              alignment: Alignment.center,
              child: asset != null && asset.isImage
                  ? Image.memory(
                      asset.bytes,
                      width: 40,
                      height: 40,
                      fit: BoxFit.cover,
                    )
                  : Icon(
                      field.type == FieldType.fx
                          ? Icons.auto_awesome
                          : field.type == FieldType.music ||
                                field.type == FieldType.sound
                          ? Icons.audiotrack
                          : Icons.perm_media_outlined,
                      size: 20,
                      color: c.fgMuted,
                    ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: tooltipMessage == null
                  ? infoColumn
                  : Tooltip(message: tooltipMessage, child: infoColumn),
            ),
            if (value.isNotEmpty)
              AkIconButton(
                tooltip: '复制原始键',
                size: AkControlSize.xs,
                iconSize: 15,
                onPressed: () {
                  unawaited(Clipboard.setData(ClipboardData(text: rawKey)));
                  AkToast.show(context, '已复制素材键名：$rawKey');
                },
                icon: Icons.copy,
              ),
            AkIconButton(
              tooltip: '更换${field.label}',
              size: AkControlSize.xs,
              iconSize: 16,
              onPressed: () => widget.onPickMedia(field),
              icon: Icons.swap_horiz,
            ),
            if (value.isNotEmpty)
              AkIconButton(
                tooltip: '清除${field.label}',
                size: AkControlSize.xs,
                iconSize: 16,
                onPressed: () => widget.onUpdateCommand({field.key: ''}),
                icon: Icons.close,
              ),
          ],
        ),
      );
      if (widget.onDropMedia == null) return mediaField;
      return DragTarget<TimelineMaterial>(
        onWillAcceptWithDetails: (details) => details.data.type == field.type,
        onAcceptWithDetails: (details) =>
            widget.onDropMedia!(field, details.data),
        builder: (context, candidates, rejected) => AkDragHighlight(
          active: candidates.isNotEmpty,
          child: mediaField,
        ),
      );
    }

    // 音量滑杆（0–1 + dB 显示 + 静音 + 复位 1.0，P0-5）。
    if (field.key == 'volume') {
      final numVal = (double.tryParse(value) ?? 1.0).clamp(0.0, 1.0);
      final db = numVal <= 0.001
          ? '-∞ dB'
          : '${(20 * math.log(numVal) / math.ln10).toStringAsFixed(1)} dB';
      return Column(
        key: key,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${field.label}  $db',
                  style: AkTypography.tabular.copyWith(
                    fontSize: AkTypography.sm,
                    fontWeight: FontWeight.w600,
                    color: c.fgSecondary,
                  ),
                ),
              ),
              AkIconButton(
                tooltip: numVal == 0 ? '恢复音量' : '静音',
                size: AkControlSize.xs,
                iconSize: 16,
                onPressed: () => widget.onUpdateCommand({
                  field.key: numVal == 0 ? '1' : '0',
                }),
                icon: numVal == 0 ? Icons.volume_off : Icons.volume_up,
              ),
              const SizedBox(width: 2),
              AkButton(
                label: '1.0',
                variant: AkButtonVariant.ghost,
                size: AkControlSize.xs,
                onPressed: () => widget.onUpdateCommand({field.key: '1'}),
              ),
            ],
          ),
          AkSlider(
            value: numVal,
            min: 0,
            max: 1,
            divisions: 20,
            readout: numVal.toStringAsFixed(2),
            onChanged: (v) => widget.onUpdateCommand({
              field.key: v.toStringAsFixed(2),
            }, typing: field.key),
          ),
        ],
      );
    }

    // 时长/淡入淡出/延迟：数值框 + 0–5s 滑杆（P0-5）。
    // 镜头震动的负时长表示持续震动，负值时不显示 0–5s 滑杆，避免误触覆盖。
    final rawNum = double.tryParse(value);
    final isDurationField =
        const {'fadetime', 'duration', 'time', 'delay', 'crossfade'}.contains(
          field.key,
        ) &&
        !(current.tag == 'camerashake' &&
            field.key == 'duration' &&
            rawNum != null &&
            rawNum < 0);
    final isAlphaOrChannel =
        (current.tag == 'blocker' &&
            const {'r', 'g', 'b', 'a', 'afrom'}.contains(field.key)) ||
        (current.tag == 'charslot' &&
            (const {'afrom', 'ato'}.contains(field.key) ||
                (const {'bstart', 'bend'}.contains(field.key) &&
                    rawNum != null &&
                    rawNum >= 0))) ||
        (current.tag == 'cameraeffect' &&
            const {'amount', 'initamount'}.contains(field.key)) ||
        (current.tag == 'focusout' &&
            const {'to', 'from'}.contains(field.key)) ||
        (current.tag == 'curtain' &&
            const {'fillfrom', 'fillto', 'a', 'afrom'}.contains(field.key));
    final isCoordinate = const {
      'x',
      'y',
      'xfrom',
      'yfrom',
      'xto',
      'yto',
      'offsetx',
      'offsety',
      'povx',
      'povy',
      'charoffsetx',
      'charoffsety',
    }.contains(field.key);
    final isXAxis = field.key.startsWith('x') || field.key.endsWith('x');

    final input = Focus(
      key: key,
      onFocusChange: (focused) {
        if (!focused) widget.onFocusTypingEnd(field.key);
      },
      child: TextFormField(
        initialValue: value,
        autofocus: widget.focusField == field.key && field.key == 'text',
        minLines: field.type == FieldType.multiline ? 3 : 1,
        maxLines: field.type == FieldType.multiline ? 6 : 1,
        keyboardType: field.type == FieldType.number
            ? const TextInputType.numberWithOptions(decimal: true, signed: true)
            : TextInputType.text,
        decoration: InputDecoration(
          labelText: field.label,
          border: const OutlineInputBorder(borderRadius: AkRadius.input),
          isDense: true,
          suffixIcon: isCoordinate
              ? GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (d) {
                    final currentNum = double.tryParse(value) ?? 0;
                    final next = (currentNum + d.delta.dx).clamp(
                      isXAxis ? -1280.0 : -720.0,
                      isXAxis ? 1280.0 : 720.0,
                    );
                    widget.onUpdateCommand({
                      field.key: next.toStringAsFixed(1),
                    }, typing: field.key);
                  },
                  child: const Tooltip(
                    message: '左右拖拽微调数值',
                    child: Icon(Icons.unfold_more_double, size: 16),
                  ),
                )
              : (field.initial.isNotEmpty && value != field.initial
                    ? AkIconButton(
                        tooltip: '重置为 ${field.initial}',
                        size: AkControlSize.xs,
                        iconSize: 14,
                        onPressed: () =>
                            widget.onUpdateCommand({field.key: field.initial}),
                        icon: Icons.refresh,
                      )
                    : null),
        ),
        onChanged: (v) =>
            widget.onUpdateCommand({field.key: v}, typing: field.key),
      ),
    );

    if (isDurationField) {
      final parsed = (double.tryParse(value) ?? 0).clamp(0.0, 5.0);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          input,
          const SizedBox(height: 4),
          AkSlider(
            value: parsed,
            min: 0,
            max: 5,
            divisions: 50,
            readout: '${parsed.toStringAsFixed(1)}s',
            onChanged: (v) => widget.onUpdateCommand({
              field.key: v.toStringAsFixed(1),
            }, typing: field.key),
          ),
        ],
      );
    }

    if (isAlphaOrChannel) {
      final parsed = (double.tryParse(value) ?? 0).clamp(0.0, 1.0);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          input,
          const SizedBox(height: 4),
          AkSlider(
            value: parsed,
            min: 0,
            max: 1,
            divisions: 20,
            readout: parsed.toStringAsFixed(2),
            onChanged: (v) => widget.onUpdateCommand({
              field.key: v.toStringAsFixed(2),
            }, typing: field.key),
          ),
        ],
      );
    }

    return input;
  }
}
