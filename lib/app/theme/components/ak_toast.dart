import 'dart:collection';

import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';
import 'ak_button.dart';

/// Toast 语义色阶。
enum AkToastTone { info, success, warning, danger }

/// 方舟风格轻提示（替代 M3 `SnackBar`）：
/// - 直角 + 左侧 4px 状态色条 + 底部进度条
/// - 桌面端右下角、移动端顶部安全区下方依次显示，悬停时暂停倒计时
abstract final class AkToast {
  static OverlayEntry? _currentEntry;
  static OverlayState? _currentOverlay;
  static final Queue<_AkToastRequest> _pending = Queue<_AkToastRequest>();

  static void _removeCurrentEntry() {
    final entry = _currentEntry;
    final overlay = _currentOverlay;
    _currentEntry = null;
    _currentOverlay = null;
    // 宿主 Overlay 已卸载时跳过 remove()，避免释放态触发异常。
    if (entry != null && overlay?.mounted == true) {
      entry.remove();
    }
  }

  static void hide() {
    _pending.clear();
    _removeCurrentEntry();
  }

  static void _advance() {
    _removeCurrentEntry();
    while (_pending.isNotEmpty) {
      final next = _pending.removeFirst();
      if (next.overlay.mounted) {
        _present(next);
        return;
      }
    }
  }

  static void _present(_AkToastRequest request) {
    if (!request.overlay.mounted) {
      _advance();
      return;
    }
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayContext) => _AkToastOverlay(
        colors: request.colors,
        message: request.message,
        tone: request.tone,
        actionLabel: request.actionLabel,
        onAction: () {
          if (_currentEntry == entry) _advance();
          request.onAction?.call();
        },
        duration: request.duration,
        onDismiss: () {
          if (_currentEntry == entry) _advance();
        },
      ),
    );
    _currentEntry = entry;
    _currentOverlay = request.overlay;
    request.overlay.insert(entry);
  }

  static void show(
    BuildContext context,
    String message, {
    AkToastTone tone = AkToastTone.info,
    String? actionLabel,
    VoidCallback? onAction,
    Duration duration = const Duration(seconds: 3),
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null || !overlay.mounted) return;
    if (_currentEntry != null && _currentOverlay?.mounted != true) {
      _advance();
    }
    final request = _AkToastRequest(
      overlay: overlay,
      colors: AkControlTheme.colorsOf(context),
      message: message,
      tone: tone,
      actionLabel: actionLabel,
      onAction: onAction,
      duration: duration,
    );
    if (_currentEntry == null) {
      _present(request);
    } else {
      _pending.addLast(request);
    }
  }
}

class _AkToastRequest {
  const _AkToastRequest({
    required this.overlay,
    required this.colors,
    required this.message,
    required this.tone,
    required this.actionLabel,
    required this.onAction,
    required this.duration,
  });

  final OverlayState overlay;
  final AkSemantic colors;
  final String message;
  final AkToastTone tone;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Duration duration;
}

class _AkToastOverlay extends StatefulWidget {
  const _AkToastOverlay({
    required this.colors,
    required this.message,
    required this.tone,
    required this.actionLabel,
    required this.onAction,
    required this.duration,
    required this.onDismiss,
  });

  final AkSemantic colors;
  final String message;
  final AkToastTone tone;
  final String? actionLabel;
  final VoidCallback onAction;
  final Duration duration;
  final VoidCallback onDismiss;

  @override
  State<_AkToastOverlay> createState() => _AkToastOverlayState();
}

class _AkToastOverlayState extends State<_AkToastOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _progress =
      AnimationController(vsync: this, duration: widget.duration)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            widget.onDismiss();
          }
        });

  @override
  void initState() {
    super.initState();
    _progress.forward();
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  Color _toneColor(AkSemantic c) => switch (widget.tone) {
    AkToastTone.info => c.accent,
    AkToastTone.success => c.success,
    AkToastTone.warning => c.warning,
    AkToastTone.danger => c.danger,
  };

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final accent = _toneColor(c);
    final mq = MediaQuery.of(context);
    final desktop = mq.size.width >= AkSizing.compactBreakpoint;

    final card = MouseRegion(
      onEnter: (_) => _progress.stop(),
      onExit: (_) {
        if (mounted && _progress.status != AnimationStatus.completed) {
          _progress.forward();
        }
      },
      child: Material(
        color: Colors.transparent,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: desktop ? 360 : mq.size.width - 24,
            minWidth: desktop ? 240 : 0,
          ),
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border.all(color: c.borderStrong),
            borderRadius: AkRadius.none,
            boxShadow: c.shadowLg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(color: accent, width: AkSpacing.barW),
                  ),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: AkSpacing.s3,
                  vertical: 9,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Expanded(
                      child: Text(
                        widget.message,
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.md,
                          color: c.fg,
                          height: 1.4,
                        ),
                      ),
                    ),
                    if (widget.actionLabel != null) ...[
                      const SizedBox(width: 8),
                      AkButton(
                        label: widget.actionLabel,
                        variant: AkButtonVariant.outline,
                        size: AkControlSize.xs,
                        onPressed: widget.onAction,
                      ),
                    ],
                    const SizedBox(width: 4),
                    AkIconButton(
                      icon: Icons.close,
                      size: AkControlSize.xs,
                      onPressed: widget.onDismiss,
                    ),
                  ],
                ),
              ),
              AnimatedBuilder(
                animation: _progress,
                builder: (context, _) => Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: (1 - _progress.value).clamp(0.0, 1.0),
                    child: Container(height: 2, color: accent),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (desktop) {
      return Positioned(right: 20, bottom: 20 + mq.padding.bottom, child: card);
    }
    return Positioned(
      top: 10 + mq.padding.top,
      left: 12,
      right: 12,
      child: Center(child: card),
    );
  }
}
