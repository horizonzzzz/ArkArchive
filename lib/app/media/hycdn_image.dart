import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

/// 加载鹰角官方静态 CDN（`web.hycdn.cn`）图片并写入 `AssetStore` 共享层。
///
/// 仅用于无签名的长期封面与详情横幅；带短时效签名的 `res01.hycdn.cn`
/// 资源必须走逻辑键专用分区缓存，禁止经此组件按 URL 缓存。
class HycdnImage extends StatefulWidget {
  const HycdnImage({
    super.key,
    required this.store,
    required this.url,
    required this.fallbackLabel,
    this.fallbackIcon = Icons.image_outlined,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.cacheWidth = 800,
  });

  final AssetStore store;
  final String url;
  final String fallbackLabel;
  final IconData fallbackIcon;
  final BoxFit fit;
  final Alignment alignment;
  final int? cacheWidth;

  static const _allowedHosts = {'web.hycdn.cn'};

  @override
  State<HycdnImage> createState() => _HycdnImageState();
}

class _HycdnImageState extends State<HycdnImage> {
  Future<Uint8List>? _bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant HycdnImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.store != widget.store) {
      _load();
    }
  }

  void _load() {
    final uri = Uri.tryParse(widget.url.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        !HycdnImage._allowedHosts.contains(uri.host)) {
      _bytes = null;
      return;
    }
    final cached = widget.store.peek(uri);
    _bytes = cached != null
        ? Future<Uint8List>.value(cached)
        : widget.store.loadShared(uri);
  }

  Widget _placeholder(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return ColoredBox(
      color: c.bgSurface2,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final shortest = math.min(constraints.maxWidth, constraints.maxHeight);
          if (shortest.isFinite && shortest < 56) {
            final iconSize = (shortest * 0.55).clamp(12.0, 20.0);
            return Center(
              child: Icon(widget.fallbackIcon, size: iconSize, color: c.fgMuted),
            );
          }
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(widget.fallbackIcon, size: 24, color: c.fgMuted),
                  if (widget.fallbackLabel.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      widget.fallbackLabel,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: AkTypography.xs,
                        color: c.fgMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: _bytes == null
        ? _placeholder(context)
        : FutureBuilder<Uint8List>(
            future: _bytes,
            builder: (context, snapshot) {
              final data = snapshot.data;
              if (data == null || data.isEmpty) return _placeholder(context);
              return Image.memory(
                data,
                fit: widget.fit,
                alignment: widget.alignment,
                width: double.infinity,
                height: double.infinity,
                cacheWidth: widget.cacheWidth,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => _placeholder(context),
              );
            },
          ),
  );
}
