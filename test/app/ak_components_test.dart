import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';

double _relativeLuminance(Color c) {
  double linear(double channel) => channel <= 0.03928
      ? channel / 12.92
      : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b);
}

double _contrastRatio(Color a, Color b) {
  final la = _relativeLuminance(a);
  final lb = _relativeLuminance(b);
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

Widget _wrap(
  Widget child, {
  Key? key,
  bool light = false,
  Size size = const Size(1280, 720),
}) {
  return MediaQuery(
    data: MediaQueryData(size: size),
    child: MaterialApp(
      key: key,
      theme: buildAppTheme(light: light),
      builder: (context, inner) => AkControlTheme(
        colors: light ? AkSemantic.light : AkSemantic.dark,
        child: inner ?? const SizedBox.shrink(),
      ),
      home: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  group('AkSemantic 双主题对比度与色值定稿校验', () {
    test('暗色终端主题对齐中性灰与官网亮青', () {
      const s = AkSemantic.dark;
      expect(s.isLight, isFalse);
      expect(s.bgCanvas, const Color(0xFF0F0F10));
      expect(s.bgSurface, const Color(0xFF1A1B1C));
      expect(s.bgSurface2, const Color(0xFF232425));
      expect(s.bgSurface3, const Color(0xFF2D2E30));
      expect(s.accent, const Color(0xFF18D1FF));
      expect(s.accentHover, const Color(0xFF7EE5FF));
      expect(s.accentFg, const Color(0xFF000000));
    });

    test('亮色档案主题保留冷白纸面基底与游戏内蓝', () {
      const s = AkSemantic.light;
      expect(s.isLight, isTrue);
      expect(s.bgCanvas, const Color(0xFFF5F5F5));
      expect(s.bgSurface, const Color(0xFFFFFFFF));
      expect(s.bgSurface2, const Color(0xFFEEF1F3));
      expect(s.bgSurface3, const Color(0xFFE3E7EA));
      expect(s.accent, const Color(0xFF0098DC));
      expect(s.accentHover, const Color(0xFF0075A9));
      expect(s.accentFg, const Color(0xFFFFFFFF));
      expect(s.link, const Color(0xFF0072A8));
    });

    for (final entry in {
      'dark': AkSemantic.dark,
      'light': AkSemantic.light,
    }.entries) {
      test('${entry.key} 主题正文与状态色在表面上满足 WCAG AA 对比度', () {
        final s = entry.value;
        // 主文与二级正文在所有常规表面上 >= 4.5:1
        for (final bg in [s.bgCanvas, s.bgSurface, s.bgSurface2]) {
          expect(_contrastRatio(s.fg, bg), greaterThanOrEqualTo(4.5));
          expect(_contrastRatio(s.fgSecondary, bg), greaterThanOrEqualTo(4.5));
          expect(_contrastRatio(s.fgMuted, bg), greaterThanOrEqualTo(4.5));
        }
        // 链接与状态文字在主表面上 >= 4.5:1
        expect(_contrastRatio(s.link, s.bgSurface), greaterThanOrEqualTo(4.5));
        expect(_contrastRatio(s.info, s.bgSurface), greaterThanOrEqualTo(4.5));
        expect(
          _contrastRatio(s.success, s.bgSurface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(s.warning, s.bgSurface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(s.danger, s.bgSurface),
          greaterThanOrEqualTo(4.5),
        );
        // 反相按钮、主按钮（大控件 >= 3:1）、次强调黄、危险实底对比度
        expect(
          _contrastRatio(s.fgInverse, s.bgInverse),
          greaterThanOrEqualTo(10.0),
        );
        expect(
          _contrastRatio(s.accentFg, s.accent),
          greaterThanOrEqualTo(3.0),
        );
        expect(
          _contrastRatio(s.accent2Fg, s.accent2),
          greaterThanOrEqualTo(10.0),
        );
        expect(
          _contrastRatio(const Color(0xFFFFFFFF), s.dangerSolid),
          greaterThanOrEqualTo(7.0),
        );
      });
    }
  });
  group('AkButton 紧凑尺寸上限与交互状态', () {
    testWidgets('全档位高度严格 <= 38px 且可点击', (tester) async {
      var tapped = 0;
      await tester.pumpWidget(
        _wrap(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AkButton(
                key: const Key('xs'),
                label: 'XS',
                size: AkControlSize.xs,
                onPressed: () => tapped++,
              ),
              AkButton(
                key: const Key('sm'),
                label: 'SM',
                size: AkControlSize.sm,
                onPressed: () => tapped++,
              ),
              AkButton(
                key: const Key('md'),
                label: 'MD',
                size: AkControlSize.md,
                onPressed: () => tapped++,
              ),
              AkButton(
                key: const Key('lg'),
                label: 'LG',
                size: AkControlSize.lg,
                variant: AkButtonVariant.primary,
                onPressed: () => tapped++,
              ),
            ],
          ),
        ),
      );

      expect(tester.getSize(find.byKey(const Key('xs'))).height, 24);
      expect(tester.getSize(find.byKey(const Key('sm'))).height, 28);
      expect(tester.getSize(find.byKey(const Key('md'))).height, 32);
      expect(
        tester.getSize(find.byKey(const Key('lg'))).height,
        lessThanOrEqualTo(38),
      );

      await tester.tap(find.byKey(const Key('lg')));
      await tester.pump();
      expect(tapped, 1);
    });

    testWidgets('禁用态不可触发回调且渲染半透明', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const AkButton(
            label: '禁用',
            variant: AkButtonVariant.primary,
            onPressed: null,
          ),
        ),
      );
      final opacity = tester.widget<Opacity>(find.byType(Opacity));
      expect(opacity.opacity, 0.45);
    });
  });

  group('AkSwitch / AkCheckbox / AkTabs / AkNavigation 双形态', () {
    testWidgets('AkSwitch 紧凑尺寸为 34×18 且可切换', (tester) async {
      var value = false;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) => AkSwitch(
              value: value,
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      );
      final rect = tester.getRect(find.byType(AkSwitch));
      expect(rect.size, const Size(34, 18));
      await tester.tapAt(Offset(rect.right + 3, rect.center.dy));
      await tester.pumpAndSettle();
      expect(value, isTrue);
    });

    testWidgets('AkBottomNav 严格为 52px 紧凑高度', (tester) async {
      var selected = 0;
      await tester.pumpWidget(
        _wrap(
          Align(
            alignment: Alignment.bottomCenter,
            child: AkBottomNav(
              selectedIndex: selected,
              onSelected: (i) => selected = i,
              destinations: const [
                AkNavDestination(icon: Icons.book, label: '剧情'),
                AkNavDestination(icon: Icons.person, label: '人物'),
              ],
            ),
          ),
          size: const Size(390, 844),
        ),
      );
      expect(tester.getSize(find.byType(AkBottomNav)).height, 52);
      await tester.tap(find.text('人物'));
      await tester.pump();
      expect(selected, 1);
    });

    testWidgets('AkSideNav 菜单项图标与文字在 38px 容器内垂直居中且可切换', (tester) async {
      var selected = 0;
      await tester.pumpWidget(
        _wrap(
          Align(
            alignment: Alignment.centerLeft,
            child: AkSideNav(
              selectedIndex: selected,
              onSelected: (i) => selected = i,
              destinations: const [
                AkNavDestination(icon: Icons.book, label: '剧情馆'),
                AkNavDestination(icon: Icons.person, label: '人物档案'),
              ],
            ),
          ),
        ),
      );

      final itemContainer = find
          .ancestor(
            of: find.text('剧情馆'),
            matching: find.byType(AnimatedContainer),
          )
          .first;
      final itemRect = tester.getRect(itemContainer);
      final iconRect = tester.getRect(find.byIcon(Icons.book));
      final labelRect = tester.getRect(find.text('剧情馆'));

      expect(itemRect.height, 38);
      expect(iconRect.center.dy, closeTo(itemRect.center.dy, 1.0));
      expect(labelRect.center.dy, closeTo(itemRect.center.dy, 1.0));

      await tester.tap(find.text('人物档案'));
      await tester.pump();
      expect(selected, 1);
    });

    testWidgets('AkTabs 与 AkSegmentedControl 正常切换', (tester) async {
      var tabIndex = 0;
      var segValue = 'a';
      await tester.pumpWidget(
        _wrap(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AkTabs(
                selectedIndex: tabIndex,
                onSelected: (i) => tabIndex = i,
                items: const [
                  AkTabItem(label: '档案'),
                  AkTabItem(label: '立绘'),
                ],
              ),
              const SizedBox(height: 12),
              AkSegmentedControl<String>(
                selected: segValue,
                onChanged: (v) => segValue = v,
                segments: const [
                  AkSegment(value: 'a', label: '终端'),
                  AkSegment(value: 'b', label: '档案'),
                ],
              ),
            ],
          ),
          light: true,
        ),
      );
      await tester.tap(find.text('立绘'));
      await tester.tap(find.text('档案').last);
      await tester.pump();
      expect(tabIndex, 1);
      expect(segValue, 'b');
    });
  });
  group('AkMenu 键盘与边界行为', () {
    testWidgets('菜单保持在窄视口内，并支持方向键和回车', (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String? selected;
      await tester.pumpWidget(
        _wrap(
          AkMenuButton<String>(
            tooltip: '操作',
            itemBuilder: (_) => const [
              AkMenuEntry(value: 'first', label: '第一项'),
              AkMenuEntry(value: 'second', label: '第二项'),
            ],
            onSelected: (value) => selected = value,
          ),
          size: const Size(390, 720),
        ),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final menuRect = tester.getRect(find.byType(SingleChildScrollView).last);
      expect(menuRect.left, greaterThanOrEqualTo(8));
      expect(menuRect.right, lessThanOrEqualTo(382));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, 'second');

      await tester.tap(find.byTooltip('操作'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('第一项'), findsNothing);
    });

    testWidgets('AkSelect 可通过键盘打开并选择条目', (tester) async {
      var selected = 'first';
      await tester.pumpWidget(
        _wrap(
          AkSelect<String>(
            value: selected,
            items: const [
              AkMenuEntry(value: 'first', label: '第一项'),
              AkMenuEntry(value: 'second', label: '第二项'),
            ],
            onChanged: (value) => selected = value!,
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, 'second');
    });
  });

  testWidgets('AkIconButton / AkButton 触控热区扩展且紧约束与 Intrinsic 下尺寸不变', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      _wrap(
        AkIconButton(
          key: const Key('compact-icon-button'),
          icon: Icons.more_horiz,
          size: AkControlSize.sm,
          onPressed: () => tapped = true,
        ),
      ),
    );
    final rect = tester.getRect(find.byKey(const Key('compact-icon-button')));
    expect(rect.size, const Size(28, 28));
    await tester.tapAt(Offset(rect.right + 3, rect.center.dy));
    expect(tapped, isTrue);

    var buttonTapped = false;
    await tester.pumpWidget(
      _wrap(
        AkButton(
          key: const Key('compact-button'),
          label: '执行',
          size: AkControlSize.md,
          onPressed: () => buttonTapped = true,
        ),
      ),
    );
    final buttonRect = tester.getRect(find.byKey(const Key('compact-button')));
    expect(buttonRect.height, 32);
    await tester.tapAt(Offset(buttonRect.right + 3, buttonRect.center.dy));
    expect(buttonTapped, isTrue);

    const buttonKey = Key('constrained-button');
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 120,
          height: 32,
          child: AkButton(
            key: buttonKey,
            label: '执行',
            size: AkControlSize.md,
            onPressed: () {},
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byKey(buttonKey)).height, 32);
    expect(tester.takeException(), isNull);

    const key = Key('intrinsic-switch');
    await tester.pumpWidget(
      _wrap(
        const IntrinsicWidth(
          child: IntrinsicHeight(
            child: AkSwitch(key: key, value: true, onChanged: null),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byKey(key)), const Size(34, 18));
  });

  testWidgets('AkSelect 与 AkButton 聚焦环可见且不改变布局尺寸', (tester) async {
    await tester.pumpWidget(
      _wrap(
        AkSelect<String>(
          value: 'first',
          items: const [AkMenuEntry(value: 'first', label: '第一项')],
          onChanged: (_) {},
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    final focusDecor = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byType(AkSelect<String>),
        matching: find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox && w.position == DecorationPosition.foreground,
        ),
      ),
    );
    final decoration = focusDecor.decoration as BoxDecoration;
    expect(decoration.border, Border.all(color: AkSemantic.dark.borderFocus));

    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    await tester.pumpWidget(
      _wrap(
        AkButton(
          label: '聚焦',
          size: AkControlSize.md,
          focusNode: focusNode,
          onPressed: () {},
        ),
      ),
    );
    final button = find.byType(AkButton);
    final size = tester.getSize(button);
    focusNode.requestFocus();
    await tester.pump();
    expect(tester.getSize(button), size);
  });

  testWidgets('AkSlider 支持键盘操作和 slider 语义', (tester) async {
    var value = 0.5;
    await tester.pumpWidget(
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => AkSlider(
            value: value,
            divisions: 10,
            onChanged: (next) => setState(() => value = next),
          ),
        ),
      ),
    );
    final semantics = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.byType(AkSlider)).flagsCollection.isSlider,
      isTrue,
    );
    semantics.dispose();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(value, closeTo(0.6, 1e-10));
  });

  testWidgets('AkToast 排队显示且不丢弃前一条操作', (tester) async {
    var actionCount = 0;
    await tester.pumpWidget(_wrap(const SizedBox()));
    final context = tester.element(find.byType(Scaffold));
    AkToast.show(
      context,
      '可撤销操作',
      actionLabel: '撤销',
      onAction: () => actionCount++,
      duration: const Duration(hours: 1),
    );
    AkToast.show(context, '后续提示', duration: const Duration(hours: 1));
    await tester.pump();
    expect(find.text('可撤销操作'), findsOneWidget);
    expect(find.text('后续提示'), findsNothing);
    await tester.tap(find.text('撤销'));
    await tester.pump();
    expect(actionCount, 1);
    expect(find.text('可撤销操作'), findsNothing);
    expect(find.text('后续提示'), findsOneWidget);
    AkToast.hide();
    await tester.pump();
  });

  testWidgets('AkToast 在旧宿主销毁或排队宿主卸载后仍可安全推进', (tester) async {
    await tester.pumpWidget(_wrap(const SizedBox(), key: const Key('host-a')));
    final contextA = tester.element(find.byType(Scaffold));
    AkToast.show(contextA, '旧宿主当前提示', duration: const Duration(hours: 1));
    AkToast.show(contextA, '旧宿主排队提示', duration: const Duration(hours: 1));
    await tester.pump();
    expect(find.text('旧宿主当前提示'), findsOneWidget);

    // 卸载旧宿主 Overlay 后，不调用 hide() 直接在新宿主弹出提示，应丢弃失效状态并立即显示。
    await tester.pumpWidget(_wrap(const SizedBox(), key: const Key('host-b')));
    final contextB = tester.element(find.byType(Scaffold));
    AkToast.show(contextB, '新宿主提示', duration: const Duration(hours: 1));
    await tester.pump();
    expect(find.text('新宿主提示'), findsOneWidget);
    expect(find.text('旧宿主排队提示'), findsNothing);
    expect(tester.takeException(), isNull);

    // 排队中若包含已卸载宿主 Overlay 的请求，关闭当前提示时应自动跳过。
    Widget twoHosts({required bool showSecond}) => Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
        children: [
          Expanded(
            child: MaterialApp(
              key: const Key('primary-app'),
              theme: buildAppTheme(),
              home: AkControlTheme(
                colors: AkSemantic.dark,
                child: const Scaffold(body: SizedBox(key: Key('primary-box'))),
              ),
            ),
          ),
          if (showSecond)
            Expanded(
              child: MaterialApp(
                key: const Key('secondary-app'),
                theme: buildAppTheme(),
                home: AkControlTheme(
                  colors: AkSemantic.dark,
                  child: const Scaffold(
                    body: SizedBox(key: Key('secondary-box')),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    AkToast.hide();
    await tester.pumpWidget(twoHosts(showSecond: true));
    final primaryContext = tester.element(find.byKey(const Key('primary-box')));
    final secondaryContext = tester.element(
      find.byKey(const Key('secondary-box')),
    );
    AkToast.show(primaryContext, '当前提示', duration: const Duration(hours: 1));
    AkToast.show(secondaryContext, '失效子队列', duration: const Duration(hours: 1));
    AkToast.show(primaryContext, '有效后续提示', duration: const Duration(hours: 1));
    await tester.pump();

    // 卸载第二个宿主 Overlay，仅保留主宿主。
    await tester.pumpWidget(twoHosts(showSecond: false));
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.text('失效子队列'), findsNothing);
    expect(find.text('有效后续提示'), findsOneWidget);
    expect(tester.takeException(), isNull);

    AkToast.hide();
    await tester.pump();
  });


  group('AkContextMenuRegion 与贴边自动翻转', () {
    testWidgets('嵌套右键区域仅最内层命中，支持分组标题、快捷键列、右键遮罩关闭与底边向上翻转', (tester) async {
      tester.view.physicalSize = const Size(800, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String? outerPicked;
      String? innerPicked;
      await tester.pumpWidget(
        _wrap(
          SizedBox.expand(
            child: AkContextMenuRegion<String>(
              itemBuilder: (_, _) => const [
                AkMenuEntry.header('外层区域'),
                AkMenuEntry(value: 'outer', label: '外层操作'),
              ],
              onSelected: (v) => outerPicked = v,
              child: Align(
                alignment: Alignment.bottomRight,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: AkContextMenuRegion<String>(
                    itemBuilder: (_, _) => const [
                      AkMenuEntry.header('内层对象'),
                      AkMenuEntry(
                        value: 'copy',
                        label: '复制条目',
                        icon: Icons.copy,
                        shortcutLabel: 'Ctrl+C',
                      ),
                      AkMenuEntry(
                        value: 'dup',
                        label: '创建副本',
                        shortcutLabel: 'Ctrl+D',
                      ),
                      AkMenuEntry.divider(),
                      AkMenuEntry(
                        value: 'del',
                        label: '删除条目',
                        danger: true,
                        shortcutLabel: 'Del',
                      ),
                    ],
                    onSelected: (v) => innerPicked = v,
                    child: Container(
                      key: const Key('inner-target'),
                      width: 120,
                      height: 48,
                      alignment: Alignment.center,
                      child: const Text('目标'),
                    ),
                  ),
                ),
              ),
            ),
          ),
          size: const Size(800, 500),
        ),
      );

      final targetCenter = tester.getCenter(
        find.byKey(const Key('inner-target')),
      );
      await tester.tapAt(targetCenter, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();

      // 仅触发内层菜单，不触发外层菜单。
      expect(find.text('内层对象'), findsOneWidget);
      expect(find.text('外层操作'), findsNothing);
      expect(find.text('Ctrl+C'), findsOneWidget);

      // 锚点靠近右下角时，菜单自动翻转到指针上方和左侧并保持在视口内。
      final menuRect = tester.getRect(find.byType(SingleChildScrollView).last);
      expect(menuRect.bottom, lessThanOrEqualTo(500 - 8));
      expect(menuRect.right, lessThanOrEqualTo(800 - 8));
      expect(menuRect.top, lessThan(targetCenter.dy));

      // 右键遮罩空白处直接关闭菜单。
      await tester.tapAt(const Offset(40, 40), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(find.text('内层对象'), findsNothing);
      expect(innerPicked, isNull);
      expect(outerPicked, isNull);

      // 重新右键并选择内层条目。
      await tester.tapAt(targetCenter, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制条目'));
      await tester.pumpAndSettle();
      expect(innerPicked, 'copy');
      expect(outerPicked, isNull);
    });

    testWidgets('打开菜单触发重建后仍操作右键命中的列', (tester) async {
      int? picked;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, rebuild) {
              var column = 0;
              return AkContextMenuRegion<int>(
                onBeforeOpen: (_) => rebuild(() => column = 3),
                itemBuilder: (_, _) => [
                  AkMenuEntry(value: 1, label: '列 $column'),
                ],
                onSelected: (_) => picked = column,
                child: const Text('轨道'),
              );
            },
          ),
        ),
      );
      await tester.tap(find.text('轨道'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('列 3'));
      await tester.pumpAndSettle();
      expect(picked, 3);
    });
    testWidgets('移动端开启 enableLongPress 时长按弹出底部抽屉菜单', (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String? picked;
      await tester.pumpWidget(
        _wrap(
          AkContextMenuRegion<String>(
            enableLongPress: true,
            mobileSheetTitle: '条目操作',
            itemBuilder: (_, _) => const [
              AkMenuEntry.header('条目操作'),
              AkMenuEntry(value: 'edit', label: '编辑条目'),
              AkMenuEntry(value: 'delete', label: '删除条目', danger: true),
            ],
            onSelected: (v) => picked = v,
            child: const SizedBox(
              key: Key('mobile-target'),
              width: 160,
              height: 48,
              child: Center(child: Text('长按我')),
            ),
          ),
          size: const Size(390, 720),
        ),
      );

      await tester.longPress(find.byKey(const Key('mobile-target')));
      await tester.pumpAndSettle();
      expect(find.text('条目操作'), findsOneWidget);
      await tester.tap(find.text('编辑条目'));
      await tester.pumpAndSettle();
      expect(picked, 'edit');
    });

    testWidgets('窄窗右键默认保持锚定浮层，长按未传标题时自动提升首条分组标题', (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        _wrap(
          AkContextMenuRegion<String>(
            enableLongPress: true,
            itemBuilder: (_, _) => const [
              AkMenuEntry.header('自动抽屉标题'),
              AkMenuEntry(value: 'a', label: '操作甲'),
              AkMenuEntry(value: 'b', label: '操作乙'),
            ],
            onSelected: (_) {},
            child: const SizedBox(
              key: Key('narrow-target'),
              width: 160,
              height: 48,
              child: Center(child: Text('窄窗目标')),
            ),
          ),
          size: const Size(390, 720),
        ),
      );

      // 窄桌面窗口右键打开锚定浮层，而不是底部抽屉。
      await tester.tapAt(
        tester.getCenter(find.byKey(const Key('narrow-target'))),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.byType(AkBottomSheet), findsNothing);
      expect(find.text('自动抽屉标题'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 触控长按弹出底部抽屉，自动将首条 header 提升为标题且不重复显示。
      await tester.longPress(find.byKey(const Key('narrow-target')));
      await tester.pumpAndSettle();
      expect(find.byType(AkBottomSheet), findsOneWidget);
      expect(find.text('自动抽屉标题'), findsOneWidget);
      await tester.tap(find.text('操作甲'));
      await tester.pumpAndSettle();
    });

    testWidgets('浅色主题下 AkHudScope 内弹出菜单向浮层与抽屉透传 HUD 深色语义', (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(light: true),
          home: Scaffold(
            body: AkHudScope(
              child: Center(
                child: AkContextMenuRegion<String>(
                  enableLongPress: true,
                  itemBuilder: (_, _) => const [
                    AkMenuEntry.header('HUD 控制'),
                    AkMenuEntry(value: 'pause', label: '暂停播放'),
                  ],
                  onSelected: (_) {},
                  child: const SizedBox(
                    key: Key('hud-menu-target'),
                    width: 160,
                    height: 48,
                    child: Center(child: Text('舞台区域')),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        AkControlTheme.colorsOf(
          tester.element(find.byKey(const Key('hud-menu-target'))),
        ),
        AkSemantic.hudOverlay,
      );

      // 桌面右键锚定浮层应保持 AkSemantic.hudOverlay 前景色。
      await tester.tapAt(
        tester.getCenter(find.byKey(const Key('hud-menu-target'))),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      final rowText = tester.widget<Text>(find.text('暂停播放'));
      expect(rowText.style?.color, AkSemantic.hudOverlay.fg);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 移动端长按底部抽屉同样保持 AkSemantic.hudOverlay 前景色。
      await tester.longPress(find.byKey(const Key('hud-menu-target')));
      await tester.pumpAndSettle();
      expect(find.byType(AkBottomSheet), findsOneWidget);
      final sheetRowText = tester.widget<Text>(find.text('暂停播放'));
      expect(sheetRowText.style?.color, AkSemantic.hudOverlay.fg);
      await tester.tap(find.text('暂停播放'));
      await tester.pumpAndSettle();
    });
  });
  group('AkAccordion 父状态同步', () {
    testWidgets('外部切换 initiallyExpanded 会同步展开状态', (tester) async {
      var expanded = false;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AkButton(
                  key: const Key('toggle-accordion'),
                  label: '切换',
                  onPressed: () => setState(() => expanded = !expanded),
                ),
                AkAccordion(
                  title: '约束清单',
                  initiallyExpanded: expanded,
                  children: const [Text('约束条目内容')],
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('约束条目内容'), findsNothing);

      await tester.tap(find.byKey(const Key('toggle-accordion')));
      await tester.pumpAndSettle();
      expect(find.text('约束条目内容'), findsOneWidget);

      await tester.tap(find.text('约束清单'));
      await tester.pumpAndSettle();
      expect(find.text('约束条目内容'), findsNothing);

      await tester.tap(find.byKey(const Key('toggle-accordion')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('toggle-accordion')));
      await tester.pumpAndSettle();
      expect(find.text('约束条目内容'), findsOneWidget);
    });
  });

  group('业务源码品牌控件约束', () {
    test('设置页与启动页未引入禁用 Material 交互控件', () {
      final forbidden = RegExp(
        r'\b(FilledButton|OutlinedButton|TextButton|IconButton|SwitchListTile|'
        r'CheckboxListTile|AlertDialog|showModalBottomSheet|SnackBar|ListTile|'
        r'ExpansionTile|TabBar|Slider|AppBar)\b',
      );
      for (final path in const [
        'lib/app/home/settings_page.dart',
        'lib/app/home/story_launcher.dart',
        'lib/app/music/msr_music_page.dart',
        'lib/app/music/msr_mini_player.dart',
        'lib/app/music/msr_now_playing_page.dart',
        'lib/app/comic/terra_comic_page.dart',
        'lib/app/comic/terra_comic_detail_page.dart',
        'lib/app/comic/terra_comic_reader_page.dart',
      ]) {
        final source = File(path).readAsStringSync();
        final match = forbidden.firstMatch(source);
        expect(match, isNull, reason: '$path 包含禁用控件：${match?.group(0)}');
      }
    });
  });
}
