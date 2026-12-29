import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:xingji/core/markdown_preview.dart';
import 'package:xingji/ui/markdown_view.dart';
import 'package:xingji/ui/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  bool hasElementTag(List<md.Node> nodes, String tag, {String? textContains}) {
    for (final node in nodes) {
      if (node is md.Element) {
        if (node.tag == tag &&
            (textContains == null || node.textContent.contains(textContains))) {
          return true;
        }
        if (node.children != null &&
            hasElementTag(node.children!, tag, textContains: textContains)) {
          return true;
        }
      }
    }
    return false;
  }

  test('解析图 1 真实中文标点加粗、行内代码与列表，并保留代码块内的星号原文', () {
    const sample = '''
狠心收拢战线：确立“1 主攻 + 1 稳盘 + 1 副线 + 1 机会”，简历彻底做减法
- **主攻（50% 投递精力）**：`AI Agent 与产品工程 / AI 全栈`（最能放大你优势）；
- **稳盘（25%） **: `Python/Java 平台后端`（HC 盘子最大）；
- **差异化副线（15%）**说明：`AI 评测`（**不碰**纯渗透/红队/对齐科研）；
- 这是**（重点）**补充，`保持 **不是粗体** 原样`
''';
    final nodes = parseXingjiMarkdown(sample);
    expect(hasElementTag(nodes, 'ul'), isTrue);
    expect(
      hasElementTag(nodes, 'strong', textContains: '主攻（50% 投递精力）'),
      isTrue,
    );
    expect(hasElementTag(nodes, 'strong', textContains: '稳盘（25%）'), isTrue);
    expect(
      hasElementTag(nodes, 'strong', textContains: '差异化副线（15%）'),
      isTrue,
    );
    expect(hasElementTag(nodes, 'strong', textContains: '不碰'), isTrue);
    expect(hasElementTag(nodes, 'strong', textContains: '（重点）'), isTrue);
    expect(
      hasElementTag(nodes, 'code', textContains: 'AI Agent 与产品工程 / AI 全栈'),
      isTrue,
    );
    expect(
      hasElementTag(nodes, 'code', textContains: '保持 **不是粗体** 原样'),
      isTrue,
    );
    expect(hasElementTag(nodes, 'strong', textContains: '不是粗体'), isFalse);
  });

  test('安全策略：禁用原始 HTML 解析，仅放行 http/https/mailto 链接', () {
    final nodes = parseXingjiMarkdown('<script>alert(1)</script>\n\n<b>bold</b>');
    expect(hasElementTag(nodes, 'script'), isFalse);
    expect(hasElementTag(nodes, 'b'), isFalse);
    final plain = nodes.map((n) => n.textContent).join('\n');
    expect(plain, contains('<script>alert(1)</script>'));
    expect(plain, contains('<b>bold</b>'));

    expect(parseSafeMarkdownUri('https://example.com/a')?.host, 'example.com');
    expect(parseSafeMarkdownUri('http://localhost:8080')?.scheme, 'http');
    expect(parseSafeMarkdownUri('mailto:user@example.com')?.scheme, 'mailto');
    expect(parseSafeMarkdownUri('javascript:alert(1)'), isNull);
    expect(parseSafeMarkdownUri('file:///C:/Windows/win.ini'), isNull);
    expect(parseSafeMarkdownUri('data:text/html,<b>x</b>'), isNull);
    expect(parseSafeMarkdownUri('xingji://open?id=1'), isNull);
    expect(parseSafeMarkdownUri('https://'), isNull);
  });

  test('stripMarkdownPreview 清理常见语法标记用于卡片与历史摘要', () {
    const body = '''
## 春备计划
- **主攻（50%）**：`AI Agent` 与 [文档](https://example.com)
> 记得按时复盘
- [x] 整理简历
''';
    final preview = stripMarkdownPreview(body);
    expect(preview, contains('春备计划'));
    expect(preview, contains('主攻（50%）'));
    expect(preview, contains('AI Agent'));
    expect(preview, contains('文档'));
    expect(preview, isNot(contains('**')));
    expect(preview, isNot(contains('`')));
    expect(preview, isNot(contains('https://example.com')));
    expect(preview, isNot(contains('##')));
  });

  testWidgets('XingjiMarkdownView 渲染丰富语法、拦截远程图并安全处理链接与代码复制', (tester) async {
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    const content = '''
# 一级标题

第一行
第二行

- **主攻（50% 投递精力）**：`AI Agent`
- [ ] 待办任务
- [x] 已完成任务

> 引用提示

```dart
final x = 42;
```

| 列一 | 列二 |
| --- | --- |
| A | B |

![远程图](https://example.com/pixel.png)

<script>alert(1)</script>

[安全链接](https://example.com/docs) 和 [危险链接](javascript:alert(1))
''';

    for (final dark in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: xingjiTheme(dark: dark),
          home: const Scaffold(
            body: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: XingjiMarkdownView(data: content),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(Image), findsNothing);
      expect(find.textContaining('[已拦截外部图片：远程图]'), findsOneWidget);
      expect(find.textContaining('<script>alert(1)</script>'), findsOneWidget);
      expect(find.text('一级标题'), findsOneWidget);
      expect(find.text('列一'), findsOneWidget);
      expect(find.text('final x = 42;'), findsOneWidget);
    }

    await tester.tap(find.byTooltip('复制代码'));
    await tester.pumpAndSettle();
    expect(copied, 'final x = 42;');
  });

  testWidgets('MarkdownEditingController 严格保持字符偏移与中文输入组合态', (tester) async {
    const sample =
        '# 标题\n- **粗体** 和 `code` 与 ~~删除~~ [链接](https://a.com)\n> 引用\n```\nblock\n```';
    final controller = MarkdownEditingController(text: sample);
    controller.value = const TextEditingValue(
      text: sample,
      selection: TextSelection.collapsed(offset: 10),
      composing: TextRange(start: 6, end: 10),
    );
    addTearDown(controller.dispose);

    TextSpan? built;
    await tester.pumpWidget(
      MaterialApp(
        theme: xingjiTheme(),
        home: Builder(
          builder: (context) {
            built = controller.buildTextSpan(
              context: context,
              style: const TextStyle(fontSize: 15),
              withComposing: true,
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(built, isNotNull);
    expect(built!.toPlainText(), sample);
    expect(built!.toPlainText().length, sample.length);

    final hasComposingUnderline = (built!.children ?? const <InlineSpan>[])
        .whereType<TextSpan>()
        .any((s) => s.style?.decoration == TextDecoration.underline);
    expect(hasComposingUnderline, isTrue);
  });
}
