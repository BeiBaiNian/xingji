import 'package:markdown/markdown.dart' as md;

/// Safe GFM block syntaxes excluding [md.HtmlBlockSyntax] so raw HTML is
/// never parsed or rendered.
const List<md.BlockSyntax> _safeBlockSyntaxes = [
  md.EmptyBlockSyntax(),
  md.FencedCodeBlockSyntax(),
  md.TableSyntax(),
  md.SetextHeaderSyntax(),
  md.HeaderSyntax(),
  md.CodeBlockSyntax(),
  md.BlockquoteSyntax(),
  md.HorizontalRuleSyntax(),
  md.UnorderedListWithCheckboxSyntax(),
  md.OrderedListWithCheckboxSyntax(),
  md.LinkReferenceDefinitionSyntax(),
  md.ParagraphSyntax(),
];

/// Handles `**...**` strong spans adjacent to CJK characters or fullwidth
/// punctuation where strict CommonMark flanking rules fail (for example:
/// `这是**（重点）**说明`, `**主攻（50% 投递精力）**说明`, or
/// `**主攻（50% 投递精力） **:`).
class _CjkStrongSyntax extends md.InlineSyntax {
  _CjkStrongSyntax()
    : super(
        r'\*\*(?=\S)((?:[^*\n]|(?<!\*)\*(?!\*))+?)\*\*',
        startCharacter: 0x2A, // '*'
      );

  static final _cjkOrFullwidthPunct = RegExp(
    r'[\u3000-\u303F\uFF00-\uFFEF\u2018-\u201F\u2026\u2014]',
  );
  static final _trailingPunctSpace = RegExp(
    r'[）)】》」』”’！？：；，。]\s+$',
  );
  static final _cjkChar = RegExp(r'[\u3400-\u9FFF\uF900-\uFAFF]');

  bool _needsCjkFallback(String source, int start, int end, String inner) {
    final trimmedRight = _trailingPunctSpace.hasMatch(inner);
    if (trimmedRight) return true;
    if (inner.endsWith(' ') || inner.endsWith('\t')) return false;
    final first = inner[0];
    final last = inner[inner.length - 1];
    final prev = start > 0 ? source[start - 1] : '';
    final next = end < source.length ? source[end] : '';
    final openBlocked =
        _cjkOrFullwidthPunct.hasMatch(first) && _cjkChar.hasMatch(prev);
    final closeBlocked =
        _cjkOrFullwidthPunct.hasMatch(last) && _cjkChar.hasMatch(next);
    return openBlocked || closeBlocked;
  }

  static bool _hasUnbalancedBackticks(String text) {
    var count = 0;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x60) count++;
    }
    return count.isOdd;
  }

  @override
  bool tryMatch(md.InlineParser parser, [int? startMatchPos]) {
    final pos = startMatchPos ?? parser.pos;
    if (parser.source.codeUnitAt(pos) != 0x2A) return false;
    final match = pattern.matchAsPrefix(parser.source, pos);
    if (match == null) return false;
    final raw = match.group(1)!;
    final end = pos + match.group(0)!.length;
    if (_hasUnbalancedBackticks(raw)) return false;
    if (!_needsCjkFallback(parser.source, pos, end, raw)) return false;
    final inner = _trailingPunctSpace.hasMatch(raw) ? raw.trimRight() : raw;
    if (inner.isEmpty) return false;
    parser.writeText();
    final children = parser.document.parseInline(inner);
    parser.addNode(md.Element('strong', children));
    parser.consume(match.group(0)!.length);
    return true;
  }

  @override
  bool onMatch(md.InlineParser parser, Match match) => false;
}

/// Parses Markdown into AST nodes with raw HTML disabled and CJK bold
/// punctuation compatibility enabled.
List<md.Node> parseXingjiMarkdown(String source) {
  if (source.isEmpty) return const [];
  final doc = md.Document(
    encodeHtml: false,
    extensionSet: md.ExtensionSet.none,
    withDefaultBlockSyntaxes: false,
    withDefaultInlineSyntaxes: false,
    blockSyntaxes: _safeBlockSyntaxes,
    inlineSyntaxes: [
      md.EscapeSyntax(),
      md.CodeSyntax(),
      md.EmailAutolinkSyntax(),
      md.AutolinkSyntax(),
      md.AutolinkExtensionSyntax(),
      md.LineBreakSyntax(),
      md.LinkSyntax(),
      md.ImageSyntax(),
      md.StrikethroughSyntax(),
      _CjkStrongSyntax(),
      md.EmphasisSyntax.asterisk(),
      md.EmphasisSyntax.underscore(),
      md.SoftLineBreakSyntax(),
    ],
  );
  return doc.parse(source);
}

/// Returns a validated [Uri] if [rawUrl] uses an explicitly allowed safe
/// scheme (`http`, `https`, or `mailto`); returns `null` for all others.
Uri? parseSafeMarkdownUri(String? rawUrl) {
  if (rawUrl == null) return null;
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'http' || scheme == 'https') {
    return uri.host.isNotEmpty ? uri : null;
  }
  if (scheme == 'mailto') {
    return uri.path.isNotEmpty ? uri : null;
  }
  return null;
}

/// Strips Markdown syntax markers to produce clean plain-text previews for
/// agenda cards and history lists.
String stripMarkdownPreview(String markdown, {int maxInputLength = 1500}) {
  final trimmed = markdown.trim();
  if (trimmed.isEmpty) return '';
  final sample = trimmed.length > maxInputLength
      ? trimmed.substring(0, maxInputLength)
      : trimmed;
  final nodes = parseXingjiMarkdown(sample);
  final buffer = StringBuffer();

  void visit(md.Node node) {
    if (node is md.Text) {
      buffer.write(node.text);
      return;
    }
    if (node is! md.Element) return;
    switch (node.tag) {
      case 'img':
        final alt = node.attributes['alt']?.trim() ?? '';
        if (alt.isNotEmpty) buffer.write(alt);
        return;
      case 'input':
        if (node.attributes['type'] == 'checkbox') {
          buffer.write(node.attributes['checked'] == 'true' ? '☑ ' : '☐ ');
        }
        return;
      case 'br' || 'hr':
        buffer.write(' ');
        return;
    }
    final isBlock = const {
      'p',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'li',
      'blockquote',
      'pre',
      'tr',
      'th',
      'td',
    }.contains(node.tag);
    if (isBlock && buffer.isNotEmpty) buffer.write(' ');
    for (final child in node.children ?? const <md.Node>[]) {
      visit(child);
    }
  }

  for (final node in nodes) {
    visit(node);
  }
  return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}
