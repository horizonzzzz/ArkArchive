import 'package:arknights_story_player/story_editor/agent/agent_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'agent_ui_test_helpers.dart';

Widget _wrap(Widget child) =>
    wrapAgentWidget(child, width: 800, height: 2000, scrollable: true);

Iterable<TextSpan> _walkSpans(InlineSpan span) sync* {
  if (span is TextSpan) {
    yield span;
    for (final child in span.children ?? const <InlineSpan>[]) {
      yield* _walkSpans(child);
    }
  }
}

String _plain(InlineSpan span) =>
    _walkSpans(span).map((s) => s.text ?? '').join();

String _selectablePlain(SelectableText widget) =>
    _plain(widget.textSpan ?? TextSpan(text: widget.data));

List<String> _renderedTexts(WidgetTester tester) => tester
    .widgetList<SelectableText>(find.byType(SelectableText))
    .map(_selectablePlain)
    .toList();

List<TextSpan> _allSpans(WidgetTester tester) => [
  ...tester
      .widgetList<SelectableText>(find.byType(SelectableText))
      .expand((w) => _walkSpans(w.textSpan ?? TextSpan(text: w.data))),
  ...tester
      .widgetList<Text>(find.byType(Text))
      .expand((w) => _walkSpans(w.textSpan ?? TextSpan(text: w.data))),
];

void main() {
  testWidgets('渲染各级标题、粗体、斜体、行内代码、删除线与硬换行', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const AgentMarkdown(
          data:
              '# 标题一\n## 标题二\n### 标题三\n'
              '普通 **加粗** 与 *斜体* 以及 `inline code`\n\n'
              '#### 标题四\n###### 标题六\n\n~~删除线~~\n\n第一行  \n第二行',
        ),
      ),
    );

    final texts = _renderedTexts(tester);
    expect(
      texts,
      containsAll([
        '标题一',
        '标题二',
        '标题三',
        '标题四',
        '标题六',
        '普通 加粗 与 斜体 以及 inline code',
        '删除线',
        '第一行\n第二行',
      ]),
    );

    final spans = _allSpans(tester);
    expect(
      spans.firstWhere((s) => s.text == '加粗').style?.fontWeight,
      FontWeight.w700,
    );
    expect(
      spans.firstWhere((s) => s.text == '斜体').style?.fontStyle,
      FontStyle.italic,
    );
    final inlineCode = spans.firstWhere((s) => s.text == 'inline code');
    expect(inlineCode.style?.fontFamily, 'monospace');
    expect(inlineCode.style?.backgroundColor, isNotNull);
    final heading = spans.firstWhere((s) => s.text == '标题四');
    expect(heading.style?.fontWeight, FontWeight.w600);
    expect(heading.style?.fontSize, AkTypography.base);
    expect(
      spans.firstWhere((s) => s.text == '删除线').style?.decoration,
      TextDecoration.lineThrough,
    );
  });

  testWidgets('渲染无序嵌套列表、有序列表、引用块、分隔线与只读任务列表', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const AgentMarkdown(
          data:
              '- 一级\n  - 二级\n    - 三级\n'
              '1. 步骤一\n2. 步骤二\n'
              '> 引用内容\n'
              '---',
        ),
      ),
    );
    final texts = _renderedTexts(tester);
    expect(texts, containsAll(['一级', '二级', '三级', '步骤一', '步骤二', '引用内容']));
    expect(find.text('•'), findsNWidgets(3));
    expect(find.text('1.'), findsOneWidget);
    expect(find.text('2.'), findsOneWidget);

    await tester.pumpWidget(
      _wrap(const AgentMarkdown(data: '- [ ] 待办\n- [x] 完成')),
    );
    expect(_renderedTexts(tester), containsAll(['待办', '完成']));
    expect(find.byIcon(Icons.check_box_outline_blank), findsOneWidget);
    expect(find.byIcon(Icons.check_box), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('•'), findsNothing);
  });

  testWidgets('围栏代码块与缩进代码块等宽显示，围栏代码可一键复制', (tester) async {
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
    SelectableText codeWidget(String data) => tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .firstWhere((w) => w.data == data);
    expect(
      codeWidget('final a = 1;\nprint(a);').style?.fontFamily,
      'monospace',
    );
    await tester.tap(find.byTooltip('复制代码'));
    await tester.pump();
    expect(copied, 'final a = 1;\nprint(a);');

    await tester.pumpWidget(
      _wrap(const AgentMarkdown(data: '    indented\n    line')),
    );
    expect(_renderedTexts(tester), contains('indented\nline'));
    expect(codeWidget('indented\nline').style?.fontFamily, 'monospace');
  });

  testWidgets('链接仅回调 label 与 url，HTML 与远程图片降级为纯文本且不加载资源', (tester) async {
    String? tappedLabel;
    String? tappedUrl;
    await tester.pumpWidget(
      _wrap(
        AgentMarkdown(
          data:
              '访问 [文档](https://example.com/doc)\n\n'
              '<script>alert(1)</script>\n\n'
              '![封面](https://example.com/a.png)\n\n'
              '行内 <img src="https://example.com/x.png"> 结束\n\n'
              '![](https://example.com/b.png)',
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
    expect(
      texts.any(
        (t) => t.contains('行内 <img src="https://example.com/x.png"> 结束'),
      ),
      isTrue,
    );
    expect(texts, contains('[图片]'));
    expect(find.byType(Image), findsNothing);

    final link = _allSpans(tester).firstWhere((s) => s.text == '文档');
    expect(link.style?.decoration, TextDecoration.underline);
    // SelectableText 基于 EditableText，无法用 tapOnText 命中，直接验证链接 span 绑定的识别器回调。
    (link.recognizer! as TapGestureRecognizer).onTap!();
    expect(tappedLabel, '文档');
    expect(tappedUrl, 'https://example.com/doc');
  });

  testWidgets('GFM 表格支持行内样式且窄宽度可横向滚动', (tester) async {
    setTestSurface(tester, size: const Size(300, 600));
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

    final plainTexts = _allSpans(tester).map((s) => s.text ?? '').toList();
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
    final spans = _allSpans(tester).toList();
    expect(
      spans.firstWhere((s) => s.text == '甲').style?.fontWeight,
      FontWeight.w700,
    );
    expect(
      spans.firstWhere((s) => s.text == '旧值').style?.decoration,
      TextDecoration.lineThrough,
    );
    final inlineCode = spans.firstWhere((s) => s.text == 'code');
    expect(inlineCode.style?.fontFamily, 'monospace');
    expect(inlineCode.style?.backgroundColor, isNotNull);

    final horizontalScrolls = tester
        .widgetList<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .where((w) => w.scrollDirection == Axis.horizontal);
    expect(horizontalScrolls, isNotEmpty);
  });
}
