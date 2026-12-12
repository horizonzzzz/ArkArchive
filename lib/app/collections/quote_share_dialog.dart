import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';

import 'collections_model.dart';
import 'quote_share_renderer.dart';
import 'share_image_saver.dart';

/// 打开台词/剧情分享图预览与导出弹窗。
Future<void> showQuoteShareDialog({
  required BuildContext context,
  required List<QuoteLine> lines,
  required String sourceLabel,
  String initialNote = '',
  List<String> tags = const [],
  String doctorName = '博士',
  StageCaptureContext? stageCapture,
  bool hudScope = false,
}) {
  return showAkDialog<void>(
    context: context,
    builder: (dialogContext) {
      final dialog = _QuoteShareDialog(
        lines: lines,
        sourceLabel: sourceLabel,
        initialNote: initialNote,
        tags: tags,
        doctorName: doctorName,
        stageCapture: stageCapture,
      );
      return hudScope ? AkHudScope(child: dialog) : dialog;
    },
  );
}

class _QuoteShareDialog extends StatefulWidget {
  const _QuoteShareDialog({
    required this.lines,
    required this.sourceLabel,
    required this.initialNote,
    required this.tags,
    required this.doctorName,
    this.stageCapture,
  });

  final List<QuoteLine> lines;
  final String sourceLabel;
  final String initialNote;
  final List<String> tags;
  final String doctorName;
  final StageCaptureContext? stageCapture;

  @override
  State<_QuoteShareDialog> createState() => _QuoteShareDialogState();
}

class _QuoteShareDialogState extends State<_QuoteShareDialog> {
  late QuoteShareOptions _options = QuoteShareOptions(
    style: widget.stageCapture != null
        ? QuoteShareStyle.stageCinema
        : QuoteShareStyle.archiveDark,
    includeDialogue: widget.lines.isNotEmpty,
    showSource: widget.sourceLabel.trim().isNotEmpty,
    showNote: widget.initialNote.trim().isNotEmpty || widget.tags.isNotEmpty,
    showWatermark: true,
    pixelRatio: 1.0,
  );
  late final TextEditingController _noteCtrl = TextEditingController(
    text: widget.initialNote,
  );
  Uint8List? _previewBytes;
  bool _rendering = true;
  bool _saving = false;
  String? _renderError;
  ShareImageSaveResult? _lastSave;
  Timer? _debounce;
  int _renderEpoch = 0;

  bool get _hasStage => widget.stageCapture != null;
  bool get _isStageMode =>
      _hasStage && _options.style == QuoteShareStyle.stageCinema;

  @override
  void initState() {
    super.initState();
    unawaited(_renderPreview());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _noteCtrl.dispose();
    super.dispose();
  }

  void _updateOptions(QuoteShareOptions next) {
    setState(() => _options = next);
    _scheduleRender();
  }

  void _scheduleRender() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 140), () {
      if (mounted) unawaited(_renderPreview());
    });
  }

  Future<void> _renderPreview() async {
    final epoch = ++_renderEpoch;
    setState(() {
      _rendering = true;
      _renderError = null;
    });
    try {
      final bytes = await _generateBytes(pixelRatio: 1.0);
      if (!mounted || epoch != _renderEpoch) return;
      setState(() {
        _previewBytes = bytes;
        _rendering = false;
      });
    } catch (error) {
      if (!mounted || epoch != _renderEpoch) return;
      setState(() {
        _renderError = '预览渲染失败：$error';
        _rendering = false;
      });
    }
  }

  Future<Uint8List> _generateBytes({double? pixelRatio}) {
    final effectiveOptions = pixelRatio != null
        ? _options.copyWith(pixelRatio: pixelRatio)
        : _options;
    final note = _noteCtrl.text.trim();
    if (_isStageMode && widget.stageCapture != null) {
      return renderStageShareCard(
        capture: widget.stageCapture!,
        lines: widget.lines,
        sourceLabel: widget.sourceLabel,
        note: note,
        tags: widget.tags,
        doctorName: widget.doctorName,
        options: effectiveOptions,
      );
    }
    final fallbackLines = widget.lines.isNotEmpty
        ? widget.lines
        : const [QuoteLine(text: '（当前画面无对白）')];
    return renderArchiveQuoteCard(
      lines: fallbackLines,
      sourceLabel: widget.sourceLabel,
      note: note,
      tags: widget.tags,
      doctorName: widget.doctorName,
      options: effectiveOptions,
    );
  }

  Future<void> _saveImage() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final bytes =
          _options.pixelRatio == 1.0 && _previewBytes != null && !_rendering
          ? _previewBytes!
          : await _generateBytes();
      final stem = widget.sourceLabel.trim().isEmpty
          ? '方舟档案室分享图'
          : widget.sourceLabel.replaceAll(' · ', '_');
      final result = await saveOrSharePngImage(
        pngBytes: bytes,
        suggestedName: stem,
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        if (result.saved) _lastSave = result;
      });
      if (result.saved) {
        AkToast.show(context, result.message, tone: AkToastTone.success);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      AkToast.show(context, '导出图片失败：$error', tone: AkToastTone.danger);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final wide = MediaQuery.sizeOf(context).width >= 780;
    final previewPane = Container(
      constraints: BoxConstraints(
        minHeight: wide ? 320 : 200,
        maxHeight: wide ? 460 : 260,
      ),
      decoration: BoxDecoration(
        color: c.bgInset,
        border: Border.all(color: c.borderSubtle),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (_renderError != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                _renderError!,
                style: TextStyle(color: c.danger, fontSize: AkTypography.sm),
              ),
            )
          else if (_previewBytes != null)
            InteractiveViewer(
              minScale: 0.6,
              maxScale: 3.0,
              child: Image.memory(
                _previewBytes!,
                fit: BoxFit.contain,
                gaplessPlayback: true,
              ),
            )
          else
            const AkSpinner(size: 28),
          if (_rendering && _previewBytes != null)
            Positioned(
              right: 8,
              top: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                color: c.bgOverlay,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AkSpinner(size: 14),
                    SizedBox(width: 6),
                    Text('更新预览…', style: TextStyle(fontSize: 11)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );

    final controlsPane = SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '排版风格',
            style: TextStyle(
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w600,
              color: c.fgSecondary,
            ),
          ),
          const SizedBox(height: 6),
          AkSegmentedControl<QuoteShareStyle>(
            key: const Key('share-style-segment'),
            expand: true,
            selected: _options.style,
            onChanged: (style) =>
                _updateOptions(_options.copyWith(style: style)),
            segments: [
              if (_hasStage)
                AkSegment(
                  value: QuoteShareStyle.stageCinema,
                  label: widget.lines.length > 1 ? '电影长图' : '舞台截图',
                ),
              const AkSegment(
                value: QuoteShareStyle.archiveDark,
                label: '暗色档案',
              ),
              const AkSegment(
                value: QuoteShareStyle.archiveLight,
                label: '明亮纸感',
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_isStageMode && widget.lines.isNotEmpty)
            AkListItem.switchTile(
              key: const Key('share-include-dialogue'),
              padding: EdgeInsets.zero,
              title: widget.lines.length > 1 ? '拼接对白字幕' : '包含对白框',
              subtitle: widget.lines.length > 1
                  ? '关闭后仅导出当前 16:9 舞台画面'
                  : '关闭可导出纯净 16:9 舞台画面',
              value: _options.includeDialogue,
              onChanged: (v) =>
                  _updateOptions(_options.copyWith(includeDialogue: v)),
            ),
          if (widget.sourceLabel.trim().isNotEmpty)
            AkListItem.switchTile(
              key: const Key('share-show-source'),
              padding: EdgeInsets.zero,
              title: '显示剧情出处',
              value: _options.showSource,
              onChanged: (v) =>
                  _updateOptions(_options.copyWith(showSource: v)),
            ),
          AkListItem.switchTile(
            key: const Key('share-show-watermark'),
            padding: EdgeInsets.zero,
            title: '显示档案室角标',
            value: _options.showWatermark,
            onChanged: (v) =>
                _updateOptions(_options.copyWith(showWatermark: v)),
          ),
          AkListItem.switchTile(
            key: const Key('share-show-note'),
            padding: EdgeInsets.zero,
            title: '附带个人批注',
            value: _options.showNote,
            onChanged: (v) => _updateOptions(_options.copyWith(showNote: v)),
          ),
          if (_options.showNote) ...[
            const SizedBox(height: 6),
            AkInput(
              key: const Key('share-note-input'),
              controller: _noteCtrl,
              hintText: '可选：补充一句读后感或批注…',
              maxLines: 3,
              minLines: 2,
              onChanged: (_) => _scheduleRender(),
            ),
          ],
          const SizedBox(height: 10),
          Text(
            '输出清晰度',
            style: TextStyle(
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w600,
              color: c.fgSecondary,
            ),
          ),
          const SizedBox(height: 6),
          AkSegmentedControl<double>(
            expand: true,
            selected: _options.pixelRatio,
            onChanged: (ratio) =>
                setState(() => _options = _options.copyWith(pixelRatio: ratio)),
            segments: [
              AkSegment(
                value: 1.0,
                label: _isStageMode ? '标准 1280px' : '标准 1080px',
              ),
              AkSegment(
                value: 1.5,
                label: _isStageMode ? '高清 1920px' : '高清 1620px',
              ),
            ],
          ),
          if (_lastSave != null &&
              _lastSave!.canOpenFolder &&
              _lastSave!.path != null) ...[
            const SizedBox(height: 10),
            AkButton(
              variant: AkButtonVariant.outline,
              size: AkControlSize.sm,
              icon: Icons.folder_open_outlined,
              label: '打开所在文件夹',
              onPressed: () =>
                  unawaited(openSavedImageFolder(_lastSave!.path!)),
            ),
          ],
        ],
      ),
    );

    return AkDialog(
      title: widget.lines.length > 1
          ? '生成多句长图（共 ${widget.lines.length} 句）'
          : '生成剧情分享图',
      size: AkDialogSize.lg,
      content: wide
          ? SizedBox(
              height: 440,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 6, child: previewPane),
                  const SizedBox(width: 16),
                  Expanded(flex: 4, child: controlsPane),
                ],
              ),
            )
          : SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  previewPane,
                  const SizedBox(height: 12),
                  controlsPane,
                ],
              ),
            ),
      actions: [
        AkButton(
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
          label: '关闭',
          onPressed: () => Navigator.of(context).pop(),
        ),
        AkButton(
          key: const Key('share-save-btn'),
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
          icon: Icons.download_outlined,
          loading: _saving,
          label: shareImageActionLabel,
          onPressed: _rendering && _previewBytes == null ? null : _saveImage,
        ),
      ],
    );
  }
}
