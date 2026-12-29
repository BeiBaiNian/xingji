import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;

import '../core/markdown_preview.dart';
import 'theme.dart';

/// Offline-safe Markdown renderer tailored to XingJi's visual language.
///
/// - Never fetches remote images (`![alt](url)` renders as a safe notice).
/// - Never interprets raw HTML (rendered literally via [parseXingjiMarkdown]).
/// - Links only accept `http`, `https`, and `mailto`, opening a confirmation
///   dialog with copy support rather than invoking arbitrary URI schemes.
class XingjiMarkdownView extends StatefulWidget {
  const XingjiMarkdownView({
    super.key,
    required this.data,
    this.textColor,
    this.baseFontSize = 16,
    this.selectable = true,
  });

  final String data;
  final Color? textColor;
  final double baseFontSize;
  final bool selectable;

  @override
  State<XingjiMarkdownView> createState() => _XingjiMarkdownViewState();
}

class _XingjiMarkdownViewState extends State<XingjiMarkdownView> {
  final List<TapGestureRecognizer> _recognizers = [];
  late List<md.Node> _nodes;

  @override
  void initState() {
    super.initState();
    _nodes = parseXingjiMarkdown(widget.data);
  }

  @override
  void didUpdateWidget(covariant XingjiMarkdownView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data) {
      _nodes = parseXingjiMarkdown(widget.data);
    }
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  Future<void> _onLinkTap(Uri uri) async {
    if (!mounted) return;
    final urlText = uri.toString();
    final copied = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('外部链接'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('为保护隐私，星记不会静默访问外部网址。可核对后复制链接：'),
              const SizedBox(height: 10),
              SelectableText(
                urlText,
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 13,
                  color: colorsOf(dialogContext).cyan,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: urlText));
              if (dialogContext.mounted) Navigator.pop(dialogContext, true);
            },
            icon: const Icon(Icons.copy_outlined, size: 17),
            label: const Text('复制链接'),
          ),
        ],
      ),
    );
    if (copied == true && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已复制链接')));
    }
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final c = colorsOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final baseColor = widget.textColor ?? Theme.of(context).colorScheme.onSurface;
    final mutedOverride = widget.textColor != null &&
            widget.textColor != Theme.of(context).colorScheme.onSurface
        ? widget.textColor!
        : null;
    final baseStyle = TextStyle(
      fontSize: widget.baseFontSize,
      height: 1.75,
      color: baseColor,
    );

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: _buildBlocks(
        context,
        _nodes,
        baseStyle: baseStyle,
        colors: c,
        dark: dark,
        mutedOverride: mutedOverride,
        listDepth: 0,
      ),
    );

    if (!widget.selectable) return content;
    return SelectionArea(child: content);
  }

  List<Widget> _buildBlocks(
    BuildContext context,
    List<md.Node> nodes, {
    required TextStyle baseStyle,
    required XingjiColors colors,
    required bool dark,
    required Color? mutedOverride,
    required int listDepth,
    bool compact = false,
  }) {
    final widgets = <Widget>[];
    final inlineBuffer = <md.Node>[];

    void flushInline() {
      if (inlineBuffer.isEmpty) return;
      final spans = _buildInlines(
        inlineBuffer,
        style: baseStyle,
        colors: colors,
        dark: dark,
        mutedOverride: mutedOverride,
      );
      inlineBuffer.clear();
      if (spans.isEmpty) return;
      widgets.add(
        Text.rich(
          TextSpan(style: baseStyle, children: spans),
          softWrap: true,
        ),
      );
    }

    for (var i = 0; i < nodes.length; i++) {
      final node = nodes[i];
      if (node is md.Text ||
          (node is md.Element && !_blockTags.contains(node.tag))) {
        inlineBuffer.add(node);
        continue;
      }
      flushInline();
      final element = node as md.Element;
      final blockWidget = _buildBlockElement(
        context,
        element,
        baseStyle: baseStyle,
        colors: colors,
        dark: dark,
        mutedOverride: mutedOverride,
        listDepth: listDepth,
      );
      if (blockWidget != null) {
        if (widgets.isNotEmpty) {
          widgets.add(SizedBox(height: compact ? 6 : 10));
        }
        widgets.add(blockWidget);
      }
    }
    flushInline();
    return widgets;
  }

  Widget? _buildBlockElement(
    BuildContext context,
    md.Element element, {
    required TextStyle baseStyle,
    required XingjiColors colors,
    required bool dark,
    required Color? mutedOverride,
    required int listDepth,
  }) {
    final children = element.children ?? const <md.Node>[];
    switch (element.tag) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        final level = int.parse(element.tag.substring(1));
        final size = switch (level) {
          1 => 22.0,
          2 => 19.0,
          3 => 17.0,
          4 => 15.5,
          5 => 15.0,
          _ => 14.0,
        };
        final headingStyle = baseStyle.copyWith(
          fontSize: size,
          height: 1.35,
          fontWeight: level <= 2 ? FontWeight.w700 : FontWeight.w600,
          color: level == 6 ? (mutedOverride ?? colors.muted) : baseStyle.color,
        );
        final text = Text.rich(
          TextSpan(
            style: headingStyle,
            children: _buildInlines(
              children,
              style: headingStyle,
              colors: colors,
              dark: dark,
              mutedOverride: mutedOverride,
            ),
          ),
        );
        if (level <= 2) {
          return Padding(
            padding: EdgeInsets.only(top: level == 1 ? 6 : 4, bottom: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                text,
                const SizedBox(height: 6),
                Divider(color: colors.line.withValues(alpha: .7)),
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(top: 4),
          child: text,
        );

      case 'p':
        final spans = _buildInlines(
          children,
          style: baseStyle,
          colors: colors,
          dark: dark,
          mutedOverride: mutedOverride,
        );
        if (spans.isEmpty) return null;
        return Text.rich(TextSpan(style: baseStyle, children: spans));

      case 'ul' || 'ol':
        final ordered = element.tag == 'ol';
        final start = int.tryParse(element.attributes['start'] ?? '') ?? 1;
        return _buildList(
          context,
          children,
          ordered: ordered,
          start: start,
          baseStyle: baseStyle,
          colors: colors,
          dark: dark,
          mutedOverride: mutedOverride,
          listDepth: listDepth,
        );

      case 'blockquote':
        final accent = mutedOverride ?? colors.cyan;
        final quoteStyle = baseStyle.copyWith(
          color: mutedOverride ?? colors.muted,
        );
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: dark ? .09 : .05),
            border: Border(
              left: BorderSide(color: accent.withValues(alpha: .7), width: 3.5),
            ),
            borderRadius: const BorderRadius.horizontal(
              right: Radius.circular(10),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: _buildBlocks(
              context,
              children,
              baseStyle: quoteStyle,
              colors: colors,
              dark: dark,
              mutedOverride: mutedOverride,
              listDepth: listDepth,
              compact: true,
            ),
          ),
        );

      case 'pre':
        return _buildCodeBlock(
          context,
          element,
          colors: colors,
          dark: dark,
          mutedOverride: mutedOverride,
        );

      case 'hr':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Divider(color: colors.line),
        );

      case 'table':
        return _buildTable(
          element,
          baseStyle: baseStyle,
          colors: colors,
          dark: dark,
          mutedOverride: mutedOverride,
        );

      default:
        final spans = _buildInlines(
          children,
          style: baseStyle,
          colors: colors,
          dark: dark,
          mutedOverride: mutedOverride,
        );
        if (spans.isEmpty) return null;
        return Text.rich(TextSpan(style: baseStyle, children: spans));
    }
  }

  Widget _buildList(
    BuildContext context,
    List<md.Node> items, {
    required bool ordered,
    required int start,
    required TextStyle baseStyle,
    required XingjiColors colors,
    required bool dark,
    required Color? mutedOverride,
    required int listDepth,
  }) {
    final rows = <Widget>[];
    var index = start;
    for (final item in items) {
      if (item is! md.Element || item.tag != 'li') continue;
      final itemChildren = List<md.Node>.from(item.children ?? const []);
      bool? checkboxChecked;

      // Extract GFM task list checkbox if present at the start of <li> or <p>.
      if (itemChildren.isNotEmpty) {
        final first = itemChildren.first;
        if (first is md.Element &&
            first.tag == 'input' &&
            first.attributes['type'] == 'checkbox') {
          checkboxChecked = first.attributes['checked'] == 'true';
          itemChildren.removeAt(0);
        } else if (first is md.Element &&
            first.tag == 'p' &&
            (first.children?.isNotEmpty ?? false)) {
          final pFirst = first.children!.first;
          if (pFirst is md.Element &&
              pFirst.tag == 'input' &&
              pFirst.attributes['type'] == 'checkbox') {
            checkboxChecked = pFirst.attributes['checked'] == 'true';
            final nextPChildren = List<md.Node>.from(first.children!)
              ..removeAt(0);
            itemChildren[0] = md.Element('p', nextPChildren);
          }
        }
      }

      final markerColor = mutedOverride ?? colors.cyan;
      final Widget leading;
      if (checkboxChecked != null) {
        leading = Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Icon(
            checkboxChecked
                ? Icons.check_box_outlined
                : Icons.check_box_outline_blank,
            size: 18,
            color: checkboxChecked ? (mutedOverride ?? colors.muted) : markerColor,
          ),
        );
      } else if (ordered) {
        leading = Text(
          '$index.',
          style: baseStyle.copyWith(
            color: mutedOverride ?? colors.muted,
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
      } else {
        final bullet = switch (listDepth % 3) {
          0 => '•',
          1 => '◦',
          _ => '▪',
        };
        leading = Text(
          bullet,
          style: baseStyle.copyWith(
            color: markerColor,
            fontWeight: FontWeight.w700,
          ),
        );
      }

      final itemStyle = checkboxChecked == true
          ? baseStyle.copyWith(
              color: mutedOverride ?? colors.muted,
              decoration: TextDecoration.lineThrough,
            )
          : baseStyle;

      rows.add(
        Padding(
          padding: EdgeInsets.only(
            left: listDepth > 0 ? 12 : 4,
            bottom: 4,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: ordered ? 26 : 20,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: leading,
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: _buildBlocks(
                    context,
                    itemChildren,
                    baseStyle: itemStyle,
                    colors: colors,
                    dark: dark,
                    mutedOverride: mutedOverride,
                    listDepth: listDepth + 1,
                    compact: true,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      index++;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: rows,
    );
  }

  Widget _buildCodeBlock(
    BuildContext context,
    md.Element pre, {
    required XingjiColors colors,
    required bool dark,
    required Color? mutedOverride,
  }) {
    String language = '';
    String code = pre.textContent;
    final children = pre.children;
    if (children != null && children.isNotEmpty && children.first is md.Element) {
      final codeEl = children.first as md.Element;
      if (codeEl.tag == 'code') {
        code = codeEl.textContent;
        final cls = codeEl.attributes['class'] ?? '';
        if (cls.startsWith('language-')) {
          language = cls.substring('language-'.length).trim();
        }
      }
    }
    if (code.endsWith('\n')) code = code.substring(0, code.length - 1);

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.raised.withValues(alpha: dark ? .78 : .9),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.line.withValues(alpha: .8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 6, 4),
            child: Row(
              children: [
                Text(
                  language.isEmpty ? '代码' : language,
                  style: TextStyle(
                    fontSize: 11,
                    color: mutedOverride ?? colors.muted,
                    fontFamily: 'Consolas',
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: '复制代码',
                  visualDensity: VisualDensity.compact,
                  iconSize: 15,
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: code));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('已复制代码')),
                      );
                    }
                  },
                  icon: Icon(
                    Icons.copy_outlined,
                    color: mutedOverride ?? colors.muted,
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: colors.line.withValues(alpha: .6)),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: Text(
              code,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontFamilyFallback: const [
                  'Cascadia Code',
                  'JetBrains Mono',
                  'monospace',
                ],
                fontSize: 13.5,
                height: 1.55,
                color: mutedOverride ?? Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTable(
    md.Element table, {
    required TextStyle baseStyle,
    required XingjiColors colors,
    required bool dark,
    required Color? mutedOverride,
  }) {
    final rows = <({bool isHeader, List<md.Element> cells})>[];
    void collectRows(md.Element section, {required bool isHeader}) {
      for (final child in section.children ?? const <md.Node>[]) {
        if (child is md.Element && child.tag == 'tr') {
          final cells = (child.children ?? const <md.Node>[])
              .whereType<md.Element>()
              .where((e) => e.tag == 'th' || e.tag == 'td')
              .toList();
          if (cells.isNotEmpty) rows.add((isHeader: isHeader, cells: cells));
        }
      }
    }

    for (final child in table.children ?? const <md.Node>[]) {
      if (child is md.Element && child.tag == 'thead') {
        collectRows(child, isHeader: true);
      } else if (child is md.Element && child.tag == 'tbody') {
        collectRows(child, isHeader: false);
      } else if (child is md.Element && child.tag == 'tr') {
        collectRows(table, isHeader: false);
        break;
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    final columnCount = rows.fold<int>(
      0,
      (maxCols, r) => r.cells.length > maxCols ? r.cells.length : maxCols,
    );
    if (columnCount == 0) return const SizedBox.shrink();

    TextAlign alignFor(md.Element cell) {
      final styleAttr = cell.attributes['style'] ?? '';
      if (styleAttr.contains('right')) return TextAlign.right;
      if (styleAttr.contains('center')) return TextAlign.center;
      return TextAlign.left;
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(
            color: colors.line.withValues(alpha: .85),
            borderRadius: BorderRadius.circular(10),
          ),
          children: [
            for (final row in rows)
              TableRow(
                decoration: row.isHeader
                    ? BoxDecoration(
                        color: colors.raised.withValues(alpha: dark ? .8 : .9),
                      )
                    : null,
                children: [
                  for (var col = 0; col < columnCount; col++)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: col < row.cells.length
                          ? Text.rich(
                              TextSpan(
                                style: row.isHeader
                                    ? baseStyle.copyWith(
                                        fontSize: baseStyle.fontSize! - 1,
                                        fontWeight: FontWeight.w600,
                                      )
                                    : baseStyle.copyWith(
                                        fontSize: baseStyle.fontSize! - 1,
                                      ),
                                children: _buildInlines(
                                  row.cells[col].children ?? const [],
                                  style: row.isHeader
                                      ? baseStyle.copyWith(
                                          fontSize: baseStyle.fontSize! - 1,
                                          fontWeight: FontWeight.w600,
                                        )
                                      : baseStyle.copyWith(
                                          fontSize: baseStyle.fontSize! - 1,
                                        ),
                                  colors: colors,
                                  dark: dark,
                                  mutedOverride: mutedOverride,
                                ),
                              ),
                              textAlign: alignFor(row.cells[col]),
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  List<InlineSpan> _buildInlines(
    List<md.Node> nodes, {
    required TextStyle style,
    required XingjiColors colors,
    required bool dark,
    required Color? mutedOverride,
  }) {
    final spans = <InlineSpan>[];
    for (final node in nodes) {
      if (node is md.Text) {
        spans.add(TextSpan(text: node.text, style: style));
        continue;
      }
      if (node is! md.Element) continue;
      final children = node.children ?? const <md.Node>[];
      switch (node.tag) {
        case 'br':
          spans.add(TextSpan(text: '\n', style: style));
        case 'strong':
          final strongStyle = style.copyWith(fontWeight: FontWeight.w700);
          spans.add(
            TextSpan(
              style: strongStyle,
              children: _buildInlines(
                children,
                style: strongStyle,
                colors: colors,
                dark: dark,
                mutedOverride: mutedOverride,
              ),
            ),
          );
        case 'em':
          final emStyle = style.copyWith(fontStyle: FontStyle.italic);
          spans.add(
            TextSpan(
              style: emStyle,
              children: _buildInlines(
                children,
                style: emStyle,
                colors: colors,
                dark: dark,
                mutedOverride: mutedOverride,
              ),
            ),
          );
        case 'del':
          final delStyle = style.copyWith(
            decoration: TextDecoration.lineThrough,
          );
          spans.add(
            TextSpan(
              style: delStyle,
              children: _buildInlines(
                children,
                style: delStyle,
                colors: colors,
                dark: dark,
                mutedOverride: mutedOverride,
              ),
            ),
          );
        case 'code':
          final codeText = node.textContent;
          final codeStyle = style.copyWith(
            fontFamily: 'Consolas',
            fontFamilyFallback: const [
              'Cascadia Code',
              'JetBrains Mono',
              'monospace',
            ],
            fontSize: (style.fontSize ?? widget.baseFontSize) - 1.5,
            backgroundColor: dark
                ? colors.raised
                : colors.cyan.withValues(alpha: .09),
            color: mutedOverride ??
                (dark ? colors.cyan : const Color(0xFF1D4ED8)),
          );
          spans.add(TextSpan(text: codeText, style: codeStyle));
        case 'a':
          final safeUri = parseSafeMarkdownUri(node.attributes['href']);
          if (safeUri == null) {
            // Disallowed schemes (javascript:, file:, etc.) stay plain text.
            spans.addAll(
              _buildInlines(
                children,
                style: style,
                colors: colors,
                dark: dark,
                mutedOverride: mutedOverride,
              ),
            );
          } else {
            final recognizer = TapGestureRecognizer()
              ..onTap = () => _onLinkTap(safeUri);
            _recognizers.add(recognizer);
            final linkColor = mutedOverride ?? colors.cyan;
            final linkStyle = style.copyWith(
              color: linkColor,
              decoration: TextDecoration.underline,
              decorationColor: linkColor.withValues(alpha: .7),
            );
            spans.add(
              TextSpan(
                text: node.textContent,
                style: linkStyle,
                recognizer: recognizer,
              ),
            );
          }
        case 'img':
          // Offline-first privacy rule: never fetch remote image URLs.
          final alt = node.attributes['alt']?.trim() ?? '';
          final label = alt.isEmpty ? '[已拦截外部图片]' : '[已拦截外部图片：$alt]';
          spans.add(
            TextSpan(
              text: label,
              style: style.copyWith(
                fontSize: (style.fontSize ?? widget.baseFontSize) - 1.5,
                color: mutedOverride ?? colors.muted,
                backgroundColor: colors.raised.withValues(alpha: .65),
              ),
            ),
          );
        default:
          spans.addAll(
            _buildInlines(
              children,
              style: style,
              colors: colors,
              dark: dark,
              mutedOverride: mutedOverride,
            ),
          );
      }
    }
    return spans;
  }

  static const _blockTags = {
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'p',
    'ul',
    'ol',
    'li',
    'blockquote',
    'pre',
    'hr',
    'table',
  };
}

/// Lightweight source-mode Markdown highlighter for [TextField].
///
/// Strictly preserves character offsets and IME composing underline so cursor
/// positioning and Chinese input composition remain unaffected.
class MarkdownEditingController extends TextEditingController {
  MarkdownEditingController({super.text, this.markdownEnabled = true});

  bool markdownEnabled;

  static const _maxHighlightLength = 50000;

  static final _headingLine = RegExp(r'^(#{1,6})(\s+.*)$');
  static final _quoteLine = RegExp(r'^(\s*>\s?)(.*)$');
  static final _listLine = RegExp(
    r'^(\s*(?:[-*+]|\d+\.)\s+(?:\[[ xX]\]\s+)?)(.*)$',
  );
  static final _fenceLine = RegExp(r'^\s*```');
  static final _inlinePattern = RegExp(
    r'(`[^`\n]+`)|(\*\*(?=\S)[^\n*]+?\*\*)|(~~(?=\S)[^\n~]+?~~)|(\[[^\]\n]+\]\([^)\n]+\))',
  );

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final text = value.text;
    if (!markdownEnabled ||
        text.isEmpty ||
        text.length > _maxHighlightLength) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    final c = Theme.of(context).extension<XingjiColors>();
    if (c == null) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final dark = Theme.of(context).brightness == Brightness.dark;
    final base = style ?? const TextStyle();
    final composing = withComposing &&
            value.isComposingRangeValid &&
            !value.composing.isCollapsed
        ? value.composing
        : null;

    final children = <TextSpan>[];
    var inFence = false;
    var offset = 0;

    void push(int start, int end, TextStyle spanStyle) {
      if (end <= start) return;
      if (composing == null ||
          end <= composing.start ||
          start >= composing.end) {
        children.add(
          TextSpan(text: text.substring(start, end), style: spanStyle),
        );
        return;
      }
      if (start < composing.start) {
        children.add(
          TextSpan(
            text: text.substring(start, composing.start),
            style: spanStyle,
          ),
        );
      }
      final compStart = start > composing.start ? start : composing.start;
      final compEnd = end < composing.end ? end : composing.end;
      children.add(
        TextSpan(
          text: text.substring(compStart, compEnd),
          style: spanStyle.copyWith(decoration: TextDecoration.underline),
        ),
      );
      if (end > composing.end) {
        children.add(
          TextSpan(
            text: text.substring(composing.end, end),
            style: spanStyle,
          ),
        );
      }
    }

    void highlightInline(int lineOffset, String segment, TextStyle lineStyle) {
      var cursor = 0;
      for (final match in _inlinePattern.allMatches(segment)) {
        if (match.start > cursor) {
          push(lineOffset + cursor, lineOffset + match.start, lineStyle);
        }
        final absStart = lineOffset + match.start;
        final absEnd = lineOffset + match.end;
        if (match.group(1) != null) {
          // Inline code: `...`
          push(
            absStart,
            absEnd,
            lineStyle.copyWith(
              fontFamily: 'Consolas',
              fontFamilyFallback: const ['monospace'],
              backgroundColor: dark
                  ? c.raised
                  : c.cyan.withValues(alpha: .08),
              color: dark ? c.cyan : const Color(0xFF1D4ED8),
            ),
          );
        } else if (match.group(2) != null) {
          // Bold: **...**
          final markerStyle = lineStyle.copyWith(color: c.muted);
          push(absStart, absStart + 2, markerStyle);
          push(
            absStart + 2,
            absEnd - 2,
            lineStyle.copyWith(fontWeight: FontWeight.w700),
          );
          push(absEnd - 2, absEnd, markerStyle);
        } else if (match.group(3) != null) {
          // Strikethrough: ~~...~~
          final markerStyle = lineStyle.copyWith(color: c.muted);
          push(absStart, absStart + 2, markerStyle);
          push(
            absStart + 2,
            absEnd - 2,
            lineStyle.copyWith(
              decoration: TextDecoration.lineThrough,
              color: c.muted,
            ),
          );
          push(absEnd - 2, absEnd, markerStyle);
        } else if (match.group(4) != null) {
          // Link: [label](url)
          final raw = match.group(4)!;
          final split = raw.indexOf('](');
          if (split > 0) {
            push(absStart, absStart + 1, lineStyle.copyWith(color: c.muted));
            push(
              absStart + 1,
              absStart + split,
              lineStyle.copyWith(color: c.cyan),
            );
            push(
              absStart + split,
              absEnd,
              lineStyle.copyWith(color: c.muted),
            );
          } else {
            push(absStart, absEnd, lineStyle);
          }
        }
        cursor = match.end;
      }
      if (cursor < segment.length) {
        push(lineOffset + cursor, lineOffset + segment.length, lineStyle);
      }
    }

    while (offset <= text.length) {
      final nl = text.indexOf('\n', offset);
      final lineEnd = nl == -1 ? text.length : nl;
      final line = text.substring(offset, lineEnd);

      if (_fenceLine.hasMatch(line)) {
        inFence = !inFence;
        push(
          offset,
          lineEnd,
          base.copyWith(
            fontFamily: 'Consolas',
            color: c.muted,
          ),
        );
      } else if (inFence) {
        push(
          offset,
          lineEnd,
          base.copyWith(
            fontFamily: 'Consolas',
            backgroundColor: c.raised.withValues(alpha: .55),
          ),
        );
      } else {
        final heading = _headingLine.firstMatch(line);
        final quote = heading == null ? _quoteLine.firstMatch(line) : null;
        final list =
            heading == null && quote == null ? _listLine.firstMatch(line) : null;
        if (heading != null) {
          final prefixLen = heading.group(1)!.length;
          push(
            offset,
            offset + prefixLen,
            base.copyWith(color: c.cyan, fontWeight: FontWeight.w700),
          );
          highlightInline(
            offset + prefixLen,
            heading.group(2)!,
            base.copyWith(fontWeight: FontWeight.w700),
          );
        } else if (quote != null) {
          final prefixLen = quote.group(1)!.length;
          push(
            offset,
            offset + prefixLen,
            base.copyWith(color: c.cyan, fontWeight: FontWeight.w700),
          );
          highlightInline(
            offset + prefixLen,
            quote.group(2)!,
            base.copyWith(color: c.muted),
          );
        } else if (list != null) {
          final prefixLen = list.group(1)!.length;
          push(
            offset,
            offset + prefixLen,
            base.copyWith(color: c.cyan, fontWeight: FontWeight.w700),
          );
          highlightInline(offset + prefixLen, list.group(2)!, base);
        } else {
          highlightInline(offset, line, base);
        }
      }

      if (nl == -1) break;
      push(nl, nl + 1, base);
      offset = nl + 1;
    }

    return TextSpan(style: base, children: children);
  }
}
