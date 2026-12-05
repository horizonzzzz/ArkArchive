import 'package:flutter/widgets.dart';

/// ArkArchive 4 档动效时长与缓动曲线，全局尊重系统「减少动画」设置。
abstract final class AkMotion {
  /// 状态瞬切（80ms）。
  static const instant = Duration(milliseconds: 80);

  /// 悬停、按压、开关等即时反馈（150ms）。
  static const fast = Duration(milliseconds: 150);

  /// 弹层、对话框、页面入场过渡（250ms）。
  static const normal = Duration(milliseconds: 250);

  /// 进度条、复杂展开（400ms）。
  static const slow = Duration(milliseconds: 400);

  /// 主缓动：cubic-bezier(0.2, 0.8, 0.2, 1.0)。
  static const Curve ease = Cubic(0.2, 0.8, 0.2, 1.0);
  static const Curve easeIn = Cubic(0.4, 0.0, 1.0, 1.0);
  static const Curve easeOut = Cubic(0.0, 0.0, 0.2, 1.0);
  static const Curve sharp = Cubic(0.4, 0.0, 0.6, 1.0);

  static Duration duration(BuildContext context, Duration normal) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : normal;
}

/// 只为新内容提供入场过渡，不保留旧内容副本，避免重复操作与语义节点。
/// [child] 的挂载位置保持不变，可用于保留各页状态的 IndexedStack。
class AkPageTransition extends StatefulWidget {
  const AkPageTransition({
    super.key,
    required this.transitionKey,
    this.depth = 0,
    required this.child,
  });

  final Object? transitionKey;
  final int depth;
  final Widget child;

  @override
  State<AkPageTransition> createState() => _AkPageTransitionState();
}

class _AkPageTransitionState extends State<AkPageTransition>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AkMotion.normal,
    value: 1,
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: AkMotion.ease,
  );
  Animation<Offset> _position = const AlwaysStoppedAnimation(Offset.zero);
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) _controller.value = 1;
  }

  @override
  void didUpdateWidget(AkPageTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.transitionKey != oldWidget.transitionKey) {
      final direction = widget.depth.compareTo(oldWidget.depth);
      _position = Tween<Offset>(
        begin: Offset(0.025 * direction, 0),
        end: Offset.zero,
      ).animate(_curve);
      if (_reduceMotion) {
        _controller.value = 1;
      } else {
        _controller.forward(from: 0);
      }
    }
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _curve,
    alwaysIncludeSemantics: true,
    child: SlideTransition(position: _position, child: widget.child),
  );

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }
}
