import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_editor/platform/editor_file_picker.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

class EditorScriptImportDialog extends StatefulWidget {
  const EditorScriptImportDialog({super.key, required this.pickFile});

  final Future<Uint8List?> Function() pickFile;

  @override
  State<EditorScriptImportDialog> createState() =>
      _EditorScriptImportDialogState();
}

class _EditorScriptImportDialogState extends State<EditorScriptImportDialog> {
  final _title = TextEditingController();
  final _source = TextEditingController();
  Timer? _debounce;
  EditorProject? _preview;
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
      _invalid = false;
      _fileError = null;
      _status = '正在解析…';
    });
    _debounce = Timer(const Duration(milliseconds: 180), _updatePreview);
  }

  void _updatePreview() {
    _debounce?.cancel();
    setState(() {
      _preview = null;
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
        final project = EditorProject.fromScript('', script);
        final beats = project.scenes.expand((scene) => scene.beats).toList();
        final advanced = beats
            .expand((beat) => beat.commands)
            .where((command) => command.raw != null)
            .length;
        _preview = project;
        _status =
            '识别到 ${script.commands.length} 条指令，将切分为 '
            '${project.scenes.length} 幕 / ${beats.length} 个分镜；'
            '$advanced 条高级指令保留原文。';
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
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AkInput(
              controller: _title,
              onChanged: (_) => setState(() {}),
              labelText: '作品标题',
            ),
            const SizedBox(height: AkSpacing.s3),
            AkButton(
              onPressed: _picking ? null : _pickFile,
              icon: Icons.upload_file,
              label: '选择 .txt 文件',
              variant: AkButtonVariant.standard,
              size: AkControlSize.sm,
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
