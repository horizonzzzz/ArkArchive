import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';

class CharacterPortrait extends StatefulWidget {
  const CharacterPortrait({
    super.key,
    required this.store,
    required this.url,
    required this.name,
    this.fit = BoxFit.contain,
  });
  final AssetStore store;
  final String url, name;
  final BoxFit fit;
  @override
  State<CharacterPortrait> createState() => _CharacterPortraitState();
}

class _CharacterPortraitState extends State<CharacterPortrait> {
  Future<Uint8List>? _bytes;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CharacterPortrait oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.store != widget.store) _load();
  }

  static const _allowedHosts = {'media.prts.wiki', 'torappu.prts.wiki'};

  void _load() {
    final uri = Uri.tryParse(widget.url);
    _bytes =
        uri != null &&
            uri.scheme == 'https' &&
            _allowedHosts.contains(uri.host)
        ? widget.store.loadShared(uri)
        : null;
  }

  Widget _placeholder() {
    final c = AkControlTheme.colorsOf(context);
    return ColoredBox(
      color: c.bgSurface2,
      child: Center(
        child: Text(
          widget.name.characters.firstOrNull ?? '?',
          style: TextStyle(fontSize: 42, color: c.fgMuted),
        ),
      ),
    );
  }
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: _bytes == null
        ? _placeholder()
        : FutureBuilder<Uint8List>(
            future: _bytes,
            builder: (context, snapshot) {
              if (snapshot.data == null) return _placeholder();
              return Image.memory(
                snapshot.data!,
                fit: widget.fit,
                alignment: Alignment.topCenter,
                width: double.infinity,
                height: double.infinity,
                cacheWidth: 1000,
                gaplessPlayback: false,
                errorBuilder: (_, error, stack) => _placeholder(),
              );
            },
          ),
  );
}

class CharacterLoadError extends StatelessWidget {
  const CharacterLoadError({super.key, required this.onRetry, this.onBrowse});
  final VoidCallback onRetry;
  final VoidCallback? onBrowse;
  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.folder_off_outlined, size: 40, color: c.fgMuted),
            const SizedBox(height: 16),
            Text(
              '人物档案暂时无法读取',
              style: TextStyle(
                fontSize: AkTypography.xl,
                fontWeight: FontWeight.w700,
                color: c.fg,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '请重试；若仍失败，请检查应用资源是否完整。',
              textAlign: TextAlign.center,
              style: TextStyle(color: c.fgSecondary),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              children: [
                AkButton(
                  variant: AkButtonVariant.primary,
                  onPressed: onRetry,
                  label: '重试',
                ),
                if (onBrowse != null)
                  AkButton(
                    variant: AkButtonVariant.ghost,
                    onPressed: onBrowse,
                    label: '先看剧情',
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String characterPlainText(String text) =>
    text.replaceAll(RegExp(r'<(?:@[^>]*|/)>'), '');
