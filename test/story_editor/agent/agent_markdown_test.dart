import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/agent_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: buildAppTheme(light: false),
    builder: (context, inner) => AkControlTheme(
      colors: AkSemantic.dark,
      child: inner ?? const SizedBox.shrink(),
    ),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    ),
  );
}

String _plainText(SelectableText widget) {
  final span = widget.textSpan ?? TextSpan(text: widget.data);
  final buffer = StringBuffer();
  void visit(InlineSpan s) {
    if (s is TextSpan) {
      buffer.write(s.text ?? '');
      for (final child in s.children ?? const <InlineSpan>[]) {
        visit(child);
      }
    }
  }

  visit(span);
  return buffer.toString();
}

List<String> _renderedTexts(WidgetTester tester) {
  return tester
      .widgetList<SelectableText>(find.byType(SelectableText))
      .map(_plainText)
      .toList();
}

Iterable<TextSpan> _allSpans(SelectableText widget) sync* {
  final root = widget.textSpan ?? TextSpan(text: widget.data);
  Iterable<TextSpan> visit(InlineSpan span) sync* {
    if (span is TextSpan) {
      yield span;
      for (final child in span.children ?? const <InlineSpan>[]) {
        yield* visit(child);
      }
    }
  }

  yield* visit(root);
}

String _spanPlain(InlineSpan span) {
  final buffer = StringBuffer();
  void visit(InlineSpan s) {
    if (s is TextSpan) {
      buffer.write(s.text ?? '');
      for (final child in s.children ?? const <InlineSpan>[]) {
        visit(child);
      }
    }
  }

  visit(span);
  return buffer.toString();
}

Iterable<TextSpan> _visitSpans(InlineSpan span) sync* {
  if (span is TextSpan) {
    yield span;
    for (final child in span.children ?? const <InlineSpan>[]) {
      yield* _visitSpans(child);
    }
  }
}

List<String> _textWidgetsPlain(WidgetTester tester) {
  return tester
      .widgetList<Text>(find.byType(Text))
      .map((w) => _spanPlain(w.textSpan ?? TextSpan(text: w.data)))
      .toList();
}

Iterable<TextSpan> _allTextSpans(WidgetTester tester) sync* {
  for (final text in tester.widgetList<Text>(find.byType(Text))) {
    yield* _visitSpans(text.textSpan ?? TextSpan(text: text.data));
  }
}

void main() {
  testWidgets('渲染 1-3 级标题、粗体、斜体与行内代码', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const AgentMarkdown(
          data:
              '# 标题一\n## 标题二\n### 标题三\n'
              '普通 **加粗** 与 *斜体* 以及 `inline code`',
        ),
      ),
    );

    final texts = _renderedTexts(tester);
    expect(texts, contains('标题一'));
    expect(texts, contains('标题二'));
    expect(texts, contains('标题三'));
    expect(texts, contains('普通 加粗 与 斜体 以及 inline code'));

    final spans = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .expand(_allSpans)
        .toList();
    final bold = spans.firstWhere((s) => s.text == '加粗');
    expect(bold.style?.fontWeight, FontWeight.w700);
    final italic = spans.firstWhere((s) => s.text == '斜体');
    expect(italic.style?.fontStyle, FontStyle.italic);
    final inlineCode = spans.firstWhere((s) => s.text == 'inline code');
    expect(inlineCode.style?.fontFamily, 'monospace');
    expect(inlineCode.style?.backgroundColor, isNotNull);
  });

  testWidgets('围栏代码块等宽显示并可一键复制', (tester) async {
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await tester.pumpWidget(
      _wrap(const AgentMarkdown(data: '```dart\nfinal a = 1;\nprint(a);\n```')),
    );

    expect(_renderedTexts(tester), contains('final a = 1;\nprint(a);'));
    final codeWidget = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .firstWhere((w) => w.data == 'final a = 1;\nprint(a);');
    expect(codeWidget.style?.fontFamily, 'monospace');

    await tester.tap(find.byTooltip('复制代码'));
    await tester.pump();
    expect(copied, 'final a = 1;\nprint(a);');
  });

  testWidgets('渲染无序列表、有序列表、引用块与分隔线', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const AgentMarkdown(
          data:
              '- 项目一\n- 项目二\n'
              '1. 步骤一\n2. 步骤二\n'
              '> 引用内容\n'
              '---',
        ),
      ),
    );

    final texts = _renderedTexts(tester);
    expect(texts, contains('项目一'));
    expect(texts, contains('项目二'));
    expect(texts, contains('步骤一'));
    expect(texts, contains('步骤二'));
    expect(texts, contains('引用内容'));
    expect(find.text('•'), findsNWidgets(2));
    expect(find.text('1.'), findsOneWidget);
    expect(find.text('2.'), findsOneWidget);
  });

  testWidgets('链接仅回调 label 与 url，HTML 与远程图片按纯文本展示', (tester) async {
    String? tappedLabel;
    String? tappedUrl;
    await tester.pumpWidget(
      _wrap(
        AgentMarkdown(
          data:
              '访问 [文档](https://example.com/doc)\n\n'
              '<script>alert(1)</script>\n\n'
              '![封面](https://example.com/a.png)',
          onLinkTap: (label, url) {
            tappedLabel = label;
            tappedUrl = url;
          },
        ),
      ),
    );

    final texts = _renderedTexts(tester);
    expect(texts.any((t) => t.contains('<script>alert(1)</script>')), isTrue);
    expect(texts.any((t) => t.contains('[图片：封面]')), isTrue);
    expect(find.byType(Image), findsNothing);

    final spans = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .expand(_allSpans)
        .toList();
    final link = spans.firstWhere((s) => s.text == '文档');
    expect(link.style?.decoration, TextDecoration.underline);

    // SelectableText 基于 EditableText，无法用 tapOnText 命中，直接验证
    // 链接 span 绑定的识别器回调。
    final recognizer = link.recognizer! as TapGestureRecognizer;
    recognizer.onTap!();
    expect(tappedLabel, '文档');
    expect(tappedUrl, 'https://example.com/doc');
  });

  testWidgets('渲染 4-6 级标题、删除线与硬换行', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const AgentMarkdown(
          data: '#### 标题四\n###### 标题六\n\n~~删除线~~\n\n第一行  \n第二行',
        ),
      ),
    );

    final texts = _renderedTexts(tester);
    expect(texts, contains('标题四'));
    expect(texts, contains('标题六'));
    expect(texts, contains('删除线'));
    expect(texts, contains('第一行\n第二行'));

    final spans = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .expand(_allSpans)
        .toList();
    final heading = spans.firstWhere((s) => s.text == '标题四');
    expect(heading.style?.fontWeight, FontWeight.w600);
    expect(heading.style?.fontSize, AkTypography.base);
    final deleted = spans.firstWhere((s) => s.text == '删除线');
    expect(deleted.style?.decoration, TextDecoration.lineThrough);
  });

  testWidgets('支持嵌套列表', (tester) async {
    await tester.pumpWidget(
      _wrap(const AgentMarkdown(data: '- 一级\n  - 二级\n    - 三级')),
    );

    final texts = _renderedTexts(tester);
    expect(texts, contains('一级'));
    expect(texts, contains('二级'));
    expect(texts, contains('三级'));
    expect(find.text('•'), findsNWidgets(3));
  });

  testWidgets('任务列表渲染只读图标', (tester) async {
    await tester.pumpWidget(
      _wrap(const AgentMarkdown(data: '- [ ] 待办\n- [x] 完成')),
    );

    final texts = _renderedTexts(tester);
    expect(texts, contains('待办'));
    expect(texts, contains('完成'));
    expect(find.byIcon(Icons.check_box_outline_blank), findsOneWidget);
    expect(find.byIcon(Icons.check_box), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('•'), findsNothing);
  });

  testWidgets('GFM 表格支持行内样式且窄宽度可横向滚动', (tester) async {
    tester.view.physicalSize = const Size(300, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _wrap(
        const AgentMarkdown(
          data:
              '| 名称列 | 说明列 | 备注列 | 附加列 |\n'
              '| --- | :---: | ---: | --- |\n'
              '| **甲** | ~~旧值~~ | `code` | 一段较长的单元格内容 |',
        ),
      ),
    );
    expect(tester.takeException(), isNull);

    final table = tester.widget<Table>(find.byType(Table));
    expect(table.children.length, 2);
    final headerDecoration = table.children.first.decoration as BoxDecoration?;
    expect(headerDecoration?.color, AkSemantic.dark.bgSurface2);

    final plainTexts = _textWidgetsPlain(tester);
    expect(
      plainTexts,
      containsAll([
        '名称列',
        '说明列',
        '备注列',
        '附加列',
        '甲',
        '旧值',
        'code',
        '一段较长的单元格内容',
      ]),
    );

    final spans = _allTextSpans(tester).toList();
    final strong = spans.firstWhere((s) => s.text == '甲');
    expect(strong.style?.fontWeight, FontWeight.w700);
    final deleted = spans.firstWhere((s) => s.text == '旧值');
    expect(deleted.style?.decoration, TextDecoration.lineThrough);
    final inlineCode = spans.firstWhere((s) => s.text == 'code');
    expect(inlineCode.style?.fontFamily, 'monospace');
    expect(inlineCode.style?.backgroundColor, isNotNull);

    final horizontalScrolls = tester
        .widgetList<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .where((w) => w.scrollDirection == Axis.horizontal);
    expect(horizontalScrolls, isNotEmpty);
  });

  testWidgets('HTML img 与空 alt 图片不加载资源', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const AgentMarkdown(
          data:
              '行内 <img src="https://example.com/x.png"> 结束\n\n'
              '![](https://example.com/a.png)',
        ),
      ),
    );

    final texts = _renderedTexts(tester);
    expect(
      texts.any(
        (t) => t.contains('行内 <img src="https://example.com/x.png"> 结束'),
      ),
      isTrue,
    );
    expect(texts, contains('[图片]'));
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('缩进代码块等宽渲染', (tester) async {
    await tester.pumpWidget(
      _wrap(const AgentMarkdown(data: '    indented\n    line')),
    );

    expect(_renderedTexts(tester), contains('indented\nline'));
    final codeWidget = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .firstWhere((w) => w.data == 'indented\nline');
    expect(codeWidget.style?.fontFamily, 'monospace');
  });
}
