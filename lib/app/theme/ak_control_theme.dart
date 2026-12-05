import 'package:material_ui/material_ui.dart';

import 'tokens/tokens.dart';

/// 统一下发 [AkSemantic] 与默认 [AkControlSize] 的主题上下文。
///
/// 所有 `Ak*` 组件优先通过 `AkControlTheme.of(context)` 消费语义令牌；
/// 若未显式包裹，则自动回退到当前 `Theme.of(context).brightness` 对应的
/// [AkSemantic.light] 或 [AkSemantic.dark]。
class AkControlTheme extends InheritedWidget {
  const AkControlTheme({
    super.key,
    required this.colors,
    this.defaultSize = AkControlSize.md,
    required super.child,
  });

  final AkSemantic colors;
  final AkControlSize defaultSize;

  static AkSemantic colorsOf(BuildContext context) {
    final inherited = context
        .dependOnInheritedWidgetOfExactType<AkControlTheme>();
    if (inherited != null) return inherited.colors;
    return Theme.of(context).brightness == Brightness.light
        ? AkSemantic.light
        : AkSemantic.dark;
  }

  static AkControlSize defaultSizeOf(BuildContext context) {
    final inherited = context
        .dependOnInheritedWidgetOfExactType<AkControlTheme>();
    return inherited?.defaultSize ?? AkControlSize.md;
  }

  @override
  bool updateShouldNotify(AkControlTheme oldWidget) =>
      colors != oldWidget.colors || defaultSize != oldWidget.defaultSize;
}

/// 舞台悬浮 HUD 例外作用域：
/// 将子树强制切换为 [AkSemantic.hudOverlay]（深底高对比 + `#18D1FF`），
/// 即使全局处于「档案（亮色）」主题也不失真。
class AkHudScope extends StatelessWidget {
  const AkHudScope({
    super.key,
    this.defaultSize = AkControlSize.sm,
    required this.child,
  });

  final AkControlSize defaultSize;
  final Widget child;

  @override
  Widget build(BuildContext context) => AkControlTheme(
    colors: AkSemantic.hudOverlay,
    defaultSize: defaultSize,
    child: IconTheme(
      data: IconThemeData(color: AkSemantic.hudOverlay.fg, size: 18),
      child: DefaultTextStyle.merge(
        style: TextStyle(
          fontFamily: AkTypography.sans,
          color: AkSemantic.hudOverlay.fg,
          fontSize: AkTypography.md,
        ),
        child: child,
      ),
    ),
  );
}
