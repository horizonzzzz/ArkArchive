import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

/// 受控 Markdown 渲染组件。
///
/// 使用官方 `markdown` 包解析 CommonMark / GFM AST，只渲染白名单内的节点。
/// 原始 HTML 与远程图片不会被执行或加载：HTML 按纯文本原样展示，图片只显示
/// 文本占位，避免代理输出触发额外网络请求或注入。
class AgentMarkdown extends StatefulWidget {
  const AgentMarkdown({
    super.key,
    required this.data,
    this.baseStyle,
    this.onLinkTap,
  });

  final String data;
  final TextStyle? baseStyle;

  /// 传入后链接文本可点击，仅回调 `(label, url)`，不会自动发起请求。
  final void Function(String label, String url)? onLinkTap;

  @override
  State<AgentMarkdown> createState() => _AgentMarkdownState();
}

const _blockTags = {
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'p',
  'blockquote',
  'ul',
  'ol',
  'pre',
  'hr',
  'table',
};

class _AgentMarkdownState extends State<AgentMarkdown> {
  List<md.Node> _nodes = const [];
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void initState() {
    super.initState();
    _parse();
  }

  @override
  void didUpdateWidget(covariant AgentMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data) {
      _parse();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _parse() {
    final document = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    );
    _nodes = document.parse(widget.data);
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final c = AkControlTheme.colorsOf(context);
    final base = (widget.baseStyle ?? const TextStyle()).copyWith(
      color: widget.baseStyle?.color ?? c.fg,
      fontFamily: widget.baseStyle?.fontFamily ?? AkTypography.sans,
      fontSize: widget.baseStyle?.fontSize ?? AkTypography.md,
      height: widget.baseStyle?.height ?? 1.55,
    );
    if (_nodes.isEmpty) return const SizedBox.shrink();

    return _buildBlocks(_nodes, base: base, colors: c);
  }

  Widget _buildBlocks(
    List<md.Node> nodes, {
    required TextStyle base,
    required AkSemantic colors,
    double spacing = AkSpacing.s2,
  }) {
    final children = <Widget>[];
    for (final node in nodes) {
      final widget = _buildBlock(node, base: base, colors: colors);
      if (widget == null) continue;
      if (children.isNotEmpty) children.add(SizedBox(height: spacing));
      children.add(widget);
    }
    if (children.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  Widget? _buildBlock(
    md.Node node, {
    required TextStyle base,
    required AkSemantic colors,
  }) {
    if (node is md.Text) {
      final text = node.textContent.trim();
      if (text.isEmpty) return null;
      return _selectable([md.Text(text)], style: base, colors: colors);
    }
    if (node is! md.Element) return null;

    switch (node.tag) {
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final level = switch (node.tag) {
          'h1' => 1,
          'h2' => 2,
          _ => 3,
        };
        final size = switch (level) {
          1 => AkTypography.xl,
          2 => AkTypography.lg,
          _ => AkTypography.base,
        };
        final style = base.copyWith(
          fontSize: size,
          fontWeight: level >= 3 ? FontWeight.w600 : FontWeight.w700,
          height: AkTypography.lhHeading,
        );
        return _selectable(
          node.children ?? const <md.Node>[],
          style: style,
          colors: colors,
        );
      case 'p':
        final children = node.children ?? const <md.Node>[];
        if (children.isEmpty) return null;
        return _selectable(children, style: base, colors: colors);
      case 'blockquote':
        final children = node.children ?? const <md.Node>[];
        if (children.isEmpty) return null;
        final quoteBase = base.copyWith(color: colors.fgSecondary);
        return Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AkSpacing.s3,
            vertical: AkSpacing.s1,
          ),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: colors.accent, width: 3),
            ),
          ),
          child: _buildBlocks(
            children,
            base: quoteBase,
            colors: colors,
            spacing: AkSpacing.s1,
          ),
        );
      case 'ul':
      case 'ol':
        return _buildList(node, base: base, colors: colors);
      case 'pre':
        return _buildCodeBlock(node, base: base, colors: colors);
      case 'hr':
        return SizedBox(
          width: double.infinity,
          height: 1,
          child: ColoredBox(color: colors.borderSubtle),
        );
      case 'table':
        return _buildTable(node, base: base, colors: colors);
      default:
        final children = node.children ?? const <md.Node>[];
        if (children.isEmpty) return null;
        final hasBlock = children.any(
          (child) => child is md.Element && _blockTags.contains(child.tag),
        );
        if (hasBlock) {
          return _buildBlocks(children, base: base, colors: colors);
        }
        return _selectable([node], style: base, colors: colors);
    }
  }

  Widget? _buildList(
    md.Element list, {
    required TextStyle base,
    required AkSemantic colors,
  }) {
    final ordered = list.tag == 'ol';
    final start = int.tryParse(list.attributes['start'] ?? '') ?? 1;
    final items = <md.Element>[];
    for (final child in list.children ?? const <md.Node>[]) {
      if (child is md.Element && child.tag == 'li') items.add(child);
    }
    if (items.isEmpty) return null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < items.length; i++)
          Padding(
            padding: EdgeInsets.only(
              bottom: i == items.length - 1 ? 0 : AkSpacing.s1,
            ),
            child: _buildListItem(
              items[i],
              ordered: ordered,
              number: start + i,
              base: base,
              colors: colors,
            ),
          ),
      ],
    );
  }

  Widget _buildListItem(
    md.Element item, {
    required bool ordered,
    required int number,
    required TextStyle base,
    required AkSemantic colors,
  }) {
    final extracted = _extractItemContent(item);
    final checked = extracted.checked;

    final Widget marker;
    if (checked != null) {
      marker = SizedBox(
        width: 22,
        child: Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(
            checked ? Icons.check_box : Icons.check_box_outline_blank,
            size: AkSpacing.s4,
            color: checked ? colors.accent : colors.fgMuted,
          ),
        ),
      );
    } else {
      marker = SizedBox(
        width: 22,
        child: Text(ordered ? '$number.' : '•', style: base),
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        marker,
        Expanded(
          child: _buildListItemContent(
            extracted.nodes,
            base: base,
            colors: colors,
          ),
        ),
      ],
    );
  }

  ({bool? checked, List<md.Node> nodes}) _extractItemContent(md.Element item) {
    bool? checked;
    final nodes = <md.Node>[];
    for (final child in item.children ?? const <md.Node>[]) {
      if (child is md.Element &&
          child.tag == 'input' &&
          child.attributes['type'] == 'checkbox') {
        checked = child.attributes.containsKey('checked');
        continue;
      }
      if (child is md.Element && child.tag == 'p') {
        final filtered = <md.Node>[];
        for (final content in child.children ?? const <md.Node>[]) {
          if (content is md.Element &&
              content.tag == 'input' &&
              content.attributes['type'] == 'checkbox') {
            checked = content.attributes.containsKey('checked');
          } else {
            filtered.add(content);
          }
        }
        if (filtered.isNotEmpty) nodes.add(md.Element('p', filtered));
        continue;
      }
      nodes.add(child);
    }
    return (checked: checked, nodes: nodes);
  }

  Widget _buildListItemContent(
    List<md.Node> nodes, {
    required TextStyle base,
    required AkSemantic colors,
  }) {
    final chunks = <Widget>[];
    final inline = <md.Node>[];

    void flushInline() {
      if (inline.isEmpty) return;
      chunks.add(
        _selectable(List<md.Node>.of(inline), style: base, colors: colors),
      );
      inline.clear();
    }

    for (final node in nodes) {
      if (node is md.Element && _blockTags.contains(node.tag)) {
        flushInline();
        final widget = _buildBlock(node, base: base, colors: colors);
        if (widget != null) chunks.add(widget);
      } else {
        inline.add(node);
      }
    }
    flushInline();

    if (chunks.isEmpty) return const SizedBox.shrink();
    if (chunks.length == 1) return chunks.single;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < chunks.length; i++) ...[
          if (i > 0) const SizedBox(height: AkSpacing.s1),
          chunks[i],
        ],
      ],
    );
  }

  Widget? _buildCodeBlock(
    md.Element pre, {
    required TextStyle base,
    required AkSemantic colors,
  }) {
    md.Element? codeElement;
    for (final child in pre.children ?? const <md.Node>[]) {
      if (child is md.Element && child.tag == 'code') {
        codeElement = child;
        break;
      }
    }

    var code = codeElement?.textContent ?? pre.textContent;
    if (code.endsWith('\n')) {
      code = code.substring(0, code.length - 1);
    }

    var lang = '';
    final classes = codeElement?.attributes['class'] ?? '';
    for (final part in classes.split(' ')) {
      if (part.startsWith('language-')) {
        lang = part.substring('language-'.length);
        break;
      }
    }

    return Container(
      decoration: BoxDecoration(
        color: colors.bgSurface2,
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AkSpacing.s2,
              vertical: 2,
            ),
            decoration: BoxDecoration(
              color: colors.bgSurface3,
              border: Border(
                bottom: BorderSide(color: colors.borderSubtle),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    lang.isEmpty ? 'code' : lang,
                    style: TextStyle(
                      color: colors.fgMuted,
                      fontSize: AkTypography.overline,
                    ),
                  ),
                ),
                AkIconButton(
                  icon: Icons.copy_outlined,
                  tooltip: '复制代码',
                  size: AkControlSize.xs,
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: code));
                  },
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(AkSpacing.s2),
            child: SelectableText(
              code,
              style: base.copyWith(
                fontFamily: 'monospace',
                fontSize: 12.5,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget? _buildTable(
    md.Element table, {
    required TextStyle base,
    required AkSemantic colors,
  }) {
    final rows = <({bool header, List<md.Element> cells})>[];
    var columns = 0;
    for (final section in table.children ?? const <md.Node>[]) {
      if (section is! md.Element) continue;
      for (final row in section.children ?? const <md.Node>[]) {
        if (row is! md.Element || row.tag != 'tr') continue;
        final cells = <md.Element>[];
        for (final cell in row.children ?? const <md.Node>[]) {
          if (cell is md.Element && (cell.tag == 'th' || cell.tag == 'td')) {
            cells.add(cell);
          }
        }
        if (cells.isEmpty) continue;
        if (cells.length > columns) columns = cells.length;
        rows.add((header: cells.first.tag == 'th', cells: cells));
      }
    }
    if (rows.isEmpty) return null;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        border: TableBorder.all(color: colors.borderSubtle),
        children: [
          for (final row in rows)
            TableRow(
              decoration: row.header
                  ? BoxDecoration(color: colors.bgSurface2)
                  : null,
              children: [
                for (var i = 0; i < columns; i++)
                  _buildTableCell(
                    i < row.cells.length ? row.cells[i] : null,
                    header: row.header,
                    base: base,
                    colors: colors,
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildTableCell(
    md.Element? cell, {
    required bool header,
    required TextStyle base,
    required AkSemantic colors,
  }) {
    final style = header
        ? base.copyWith(fontWeight: FontWeight.w700)
        : base;
    final align = switch (cell?.attributes['align']) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      _ => TextAlign.left,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AkSpacing.s2,
        vertical: AkSpacing.s1,
      ),
      child: Text.rich(
        TextSpan(
          style: style,
          children: _inlineSpans(
            cell?.children ?? const <md.Node>[],
            style: style,
            colors: colors,
          ),
        ),
        textAlign: align,
      ),
    );
  }

  Widget _selectable(
    List<md.Node> nodes, {
    required TextStyle style,
    required AkSemantic colors,
  }) {
    return SelectableText.rich(
      TextSpan(
        style: style,
        children: _inlineSpans(nodes, style: style, colors: colors),
      ),
    );
  }

  List<InlineSpan> _inlineSpans(
    List<md.Node> nodes, {
    required TextStyle style,
    required AkSemantic colors,
  }) {
    return [
      for (final node in nodes) _inlineNode(node, style: style, colors: colors),
    ];
  }

  InlineSpan _inlineNode(
    md.Node node, {
    required TextStyle style,
    required AkSemantic colors,
  }) {
    if (node is md.Text) {
      return TextSpan(text: node.text, style: style);
    }
    if (node is! md.Element) {
      return TextSpan(text: node.textContent, style: style);
    }

    switch (node.tag) {
      case 'br':
        return TextSpan(text: '\n', style: style);
      case 'strong':
        return _inlineChildren(
          node,
          style.copyWith(fontWeight: FontWeight.w700),
          colors,
        );
      case 'em':
        return _inlineChildren(
          node,
          style.copyWith(fontStyle: FontStyle.italic),
          colors,
        );
      case 'del':
        return _inlineChildren(
          node,
          style.copyWith(decoration: TextDecoration.lineThrough),
          colors,
        );
      case 'code':
        return TextSpan(
          text: node.textContent,
          style: style.copyWith(
            fontFamily: 'monospace',
            backgroundColor: colors.bgSurface3,
          ),
        );
      case 'img':
        final alt = node.attributes['alt'] ?? '';
        return TextSpan(
          text: alt.isEmpty ? '[图片]' : '[图片：$alt]',
          style: style,
        );
      case 'a':
        final label = node.textContent;
        final href = node.attributes['href'] ?? '';
        final linkStyle = style.copyWith(
          color: colors.accent,
          decoration: TextDecoration.underline,
          decorationColor: colors.accent,
        );
        TapGestureRecognizer? recognizer;
        final onLinkTap = widget.onLinkTap;
        if (onLinkTap != null) {
          recognizer = TapGestureRecognizer()
            ..onTap = () => onLinkTap(label, href);
          _recognizers.add(recognizer);
        }
        return TextSpan(
          text: label,
          style: linkStyle,
          recognizer: recognizer,
        );
      default:
        return _inlineChildren(node, style, colors);
    }
  }

  InlineSpan _inlineChildren(
    md.Element node,
    TextStyle style,
    AkSemantic colors,
  ) {
    final children = node.children;
    if (children == null || children.isEmpty) {
      return TextSpan(text: '', style: style);
    }
    return TextSpan(
      style: style,
      children: [
        for (final child in children)
          _inlineNode(child, style: style, colors: colors),
      ],
    );
  }
}
