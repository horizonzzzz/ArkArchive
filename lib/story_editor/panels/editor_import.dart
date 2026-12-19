import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_editor/platform/editor_file_picker.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

class EditorScriptImportDialog extends StatefulWidget {
  const EditorScriptImportDialog({
    super.key,
    required this.pickFile,
    this.materialIndex,
  });

  final Future<Uint8List?> Function() pickFile;

  /// 可选素材语义索引，用于在导入预览中把背景 key 解析为中文场景名。
  final EditorMaterialIndex? materialIndex;

  @override
  State<EditorScriptImportDialog> createState() =>
      _EditorScriptImportDialogState();
}

class _EditorScriptImportDialogState extends State<EditorScriptImportDialog> {
  final _title = TextEditingController();
  final _source = TextEditingController();
  Timer? _debounce;
  EditorProject? _preview;
  ScriptSplitMode _splitMode = ScriptSplitMode.paragraph;
  int _commandCount = 0;
  int _beatCount = 0;
  int _advancedCount = 0;
  String _status = '选择 .txt 文件，或粘贴 PRTS / 原版剧本。';
  String? _fileError;
  bool _picking = false;
  bool _invalid = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _title.dispose();
    _source.dispose();
    super.dispose();
  }

  void _schedulePreview(String _) {
    _debounce?.cancel();
    setState(() {
      _preview = null;
      _commandCount = 0;
      _beatCount = 0;
      _advancedCount = 0;
      _invalid = false;
      _fileError = null;
      _status = '正在解析…';
    });
    _debounce = Timer(const Duration(milliseconds: 180), _updatePreview);
  }

  void _changeSplitMode(ScriptSplitMode mode) {
    if (_splitMode == mode) return;
    setState(() => _splitMode = mode);
    if (_source.text.trim().isNotEmpty) {
      _updatePreview();
    }
  }

  void _updatePreview() {
    _debounce?.cancel();
    setState(() {
      _preview = null;
      _commandCount = 0;
      _beatCount = 0;
      _advancedCount = 0;
      _invalid = false;
      final source = _source.text;
      try {
        if (source.length > maxEditorScriptBytes ||
            utf8.encode(source).length > maxEditorScriptBytes) {
          throw const FormatException('剧本文本不能超过 1 MiB');
        }
        final script = StoryScript.parse(source);
        if (script.commands.isEmpty) {
          _status = '尚未识别到剧本指令。';
          return;
        }
        final project = EditorProject.fromScript(
          '',
          script,
          splitMode: _splitMode,
          materialIndex: widget.materialIndex,
        );
        final beats = project.scenes.expand((scene) => scene.beats).toList();
        final advanced = beats
            .expand((beat) => beat.commands)
            .where((command) => command.raw != null)
            .length;
        _preview = project;
        _commandCount = script.commands.length;
        _beatCount = beats.length;
        _advancedCount = advanced;
        _status =
            '识别到 $_commandCount 条指令，将切分为 '
            '${project.scenes.length} 幕 / $_beatCount 个分镜；'
            '$_advancedCount 条高级指令保留原文。';
      } on FormatException catch (error) {
        _invalid = true;
        _status = error.message;
      }
    });
  }

  Future<void> _pickFile() async {
    setState(() {
      _picking = true;
      _fileError = null;
    });
    try {
      final bytes = await widget.pickFile();
      if (bytes == null || !mounted) return;
      if (bytes.length > maxEditorScriptBytes) {
        setState(() => _fileError = '剧本文本不能超过 1 MiB');
        return;
      }
      try {
        _source.text = utf8.decode(bytes);
      } on FormatException {
        setState(() => _fileError = '文件不是有效的 UTF-8 文本');
        return;
      }
      _updatePreview();
    } on FormatException catch (error) {
      if (mounted) setState(() => _fileError = error.message);
    } catch (_) {
      if (mounted) setState(() => _fileError = '无法读取剧本文件');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Widget _buildStructurePreview(AkSemantic c, EditorProject preview) {
    final visibleScenes = preview.scenes.take(3).toList();
    final remainingScenes = preview.scenes.length - visibleScenes.length;
    return AkPanel(
      key: const Key('import-structure-preview'),
      padding: const EdgeInsets.all(AkSpacing.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '结构预览（前 ${visibleScenes.length} 幕）',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.sm,
                  fontWeight: FontWeight.w700,
                  color: c.fg,
                ),
              ),
              AkTag('${preview.scenes.length} 幕', tone: AkTagTone.subtle),
              AkTag('$_beatCount 镜', tone: AkTagTone.subtle),
              AkTag(
                'Raw 高级指令 $_advancedCount 条',
                tone: _advancedCount > 0
                    ? AkTagTone.warningSoft
                    : AkTagTone.subtle,
              ),
            ],
          ),
          const SizedBox(height: AkSpacing.s2),
          for (var i = 0; i < visibleScenes.length; i++) ...[
            if (i > 0) ...[
              const SizedBox(height: AkSpacing.s2),
              Container(height: 1, color: c.borderSubtle),
              const SizedBox(height: AkSpacing.s2),
            ],
            Text(
              '${visibleScenes[i].title} → ${visibleScenes[i].beats.length} 个分镜',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fg,
              ),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final beat in visibleScenes[i].beats.take(6))
                  AkTag(beat.title, tone: AkTagTone.outline),
                if (visibleScenes[i].beats.length > 6)
                  Text(
                    '…另有 ${visibleScenes[i].beats.length - 6} 镜',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.xs,
                      color: c.fgMuted,
                    ),
                  ),
              ],
            ),
          ],
          if (remainingScenes > 0) ...[
            const SizedBox(height: AkSpacing.s2),
            Text(
              '……另有 $remainingScenes 幕未展开',
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.xs,
                color: c.fgMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final preview = _preview;
    final title = _title.text.trim();
    return AkDialog(
      title: '导入剧本文本',
      size: AkDialogSize.md,
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AkInput(
              controller: _title,
              onChanged: (_) => setState(() {}),
              labelText: '作品标题',
            ),
            const SizedBox(height: AkSpacing.s3),
            Row(
              children: [
                AkButton(
                  onPressed: _picking ? null : _pickFile,
                  icon: Icons.upload_file,
                  label: '选择 .txt 文件',
                  variant: AkButtonVariant.standard,
                  size: AkControlSize.sm,
                ),
                const SizedBox(width: AkSpacing.s3),
                Expanded(
                  child: AkSegmentedControl<ScriptSplitMode>(
                    key: const Key('import-split-mode'),
                    expand: true,
                    selected: _splitMode,
                    onChanged: _changeSplitMode,
                    segments: const [
                      AkSegment(
                        key: Key('import-split-paragraph'),
                        value: ScriptSplitMode.paragraph,
                        label: '按段合并',
                        tooltip: '按场景切换、黑幕转场、分支节点或每 6 句对白合并分镜，单幕上限 60 镜',
                      ),
                      AkSegment(
                        key: Key('import-split-sentence'),
                        value: ScriptSplitMode.sentence,
                        label: '按句精细',
                        tooltip: '每句对白单独成镜，单幕上限 30 镜，适合逐句对轨',
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AkSpacing.s3),
            AkInput(
              controller: _source,
              enabled: !_picking,
              minLines: 5,
              maxLines: 10,
              onChanged: _schedulePreview,
              labelText: '剧本文本',
              hintText: '粘贴脚本内容',
            ),
            const SizedBox(height: AkSpacing.s3),
            Semantics(
              liveRegion: true,
              child: Text(
                _fileError ?? _status,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.sm,
                  color: _invalid || _fileError != null
                      ? c.danger
                      : c.fgSecondary,
                ),
              ),
            ),
            if (preview != null && _fileError == null) ...[
              const SizedBox(height: AkSpacing.s3),
              _buildStructurePreview(c, preview),
            ],
          ],
        ),
      ),
      actions: [
        AkButton(
          onPressed: () => Navigator.pop(context),
          label: '取消',
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
        ),
        AkButton(
          onPressed: preview == null || title.isEmpty || _picking
              ? null
              : () => Navigator.pop(context, preview.copyWith(title: title)),
          label: '创建作品',
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
        ),
      ],
    );
  }
}
