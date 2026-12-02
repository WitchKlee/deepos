import 'package:dsh_app/state/artifacts.dart';
import 'package:dsh_app/state/composer_insert.dart';
import 'package:dsh_app/ui/chat/artifact_preview.dart';
import 'package:dsh_app/ui/chat/html_live_preview.dart';
import 'package:dsh_app/ui/chat/render/file_path_links.dart';
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('splitPathLine', () {
    test('parses :line, :line:col, :line-end, and #Lline suffixes', () {
      expect(splitPathLine('/root/workspace/app.py:42'), (path: '/root/workspace/app.py', line: 42));
      expect(splitPathLine('/root/workspace/app.py:42:10'), (path: '/root/workspace/app.py', line: 42));
      expect(splitPathLine('/root/workspace/app.py:42-50'), (path: '/root/workspace/app.py', line: 42));
      expect(splitPathLine('src/main.dart#L18'), (path: 'src/main.dart', line: 18));
      expect(splitPathLine('src/main.dart#L18-L30'), (path: 'src/main.dart', line: 18));
      expect(splitPathLine('</root/a b.py:7>'), (path: '</root/a b.py>', line: 7));
    });

    test('leaves plain paths, invalid lines, and http URLs untouched', () {
      expect(splitPathLine('/root/workspace/app.py'), (path: '/root/workspace/app.py', line: null));
      expect(splitPathLine('/root/workspace/app.py:0'), (path: '/root/workspace/app.py:0', line: null));
      expect(splitPathLine('http://127.0.0.1:8080'), (path: 'http://127.0.0.1:8080', line: null));
      expect(splitPathLine('https://localhost:3000/app'), (path: 'https://localhost:3000/app', line: null));
    });
  });

  group('linkifyFilePaths', () {
    test('preserves exact String identity when no linkable paths exist', () {
      const plain = '这是一段普通中文回复，包含价格 \$10 和版本 v1.2，没有任何文件路径。';
      expect(identical(linkifyFilePaths(plain), plain), isTrue);

      const withMime = '返回的 Content-Type 是 `text/html` 和 `application/json`，日期是 2026/05/01。';
      expect(identical(linkifyFilePaths(withMime), withMime), isTrue);
    });

    test('linkifies backtick-wrapped workspace and absolute paths with :line', () {
      expect(
        linkifyFilePaths('修改了 `/root/workspace/app.py:42` 和 `src/index.html`。'),
        '修改了 [/root/workspace/app.py:42](/root/workspace/app.py:42) 和 [src/index.html](src/index.html)。',
      );
      expect(
        linkifyFilePaths('查看 `./lib/main.dart#L15` 与 `/root/workspace/Makefile`。'),
        '查看 [./lib/main.dart#L15](./lib/main.dart#L15) 与 [/root/workspace/Makefile](/root/workspace/Makefile)。',
      );
      expect(
        linkifyFilePaths('报告已保存到 `/root/手机存储/报告.pdf`。'),
        '报告已保存到 [/root/手机存储/报告.pdf](/root/手机存储/报告.pdf)。',
      );
    });

    test('linkifies bare known absolute and ./ paths while preserving trailing punctuation', () {
      expect(
        linkifyFilePaths('入口在 /root/workspace/index.html，配置文件在 /sdcard/Download/report.pdf。'),
        '入口在 [/root/workspace/index.html](/root/workspace/index.html)，配置文件在 [/sdcard/Download/report.pdf](/sdcard/Download/report.pdf)。',
      );
      expect(
        linkifyFilePaths('位于/root/workspace/app.py:12（已修复）和 ./src/util.ts:9, 请确认。'),
        '位于[/root/workspace/app.py:12](/root/workspace/app.py:12)（已修复）和 [./src/util.ts:9](./src/util.ts:9), 请确认。',
      );
    });

    test('skips fenced code blocks, existing links/images, URLs, HTML tags, math, and directories', () {
      const input = '''
```bash
cat /root/workspace/app.py:42
```

~~~python
# /root/workspace/secret.py
~~~

已链接：[`/root/workspace/app.py`](/root/workspace/app.py) 和 ![图](/root/workspace/a.png)
网址：https://example.com/root/workspace/app.py 与 http://127.0.0.1:8080/index.html
标签：<a href="/root/workspace/index.html">link</a>
数学：\$/root/workspace/a.py\$ 和 ``/root/workspace/double.py``
目录：/root/workspace/ 和参数 `-f/root/a.py`
''';
      expect(identical(linkifyFilePaths(input), input), isTrue);
    });

    test('MarkdownBody.prepareSource only auto-linkifies when repairBareViews is true', () {
      const sample = '已生成 `/root/workspace/demo.html`。';
      expect(MarkdownBody.prepareSource(sample, repairBareViews: false), sample);
      expect(
        MarkdownBody.prepareSource(sample, repairBareViews: true),
        '已生成 [/root/workspace/demo.html](/root/workspace/demo.html)。',
      );
    });
  });

  group('HTML live preview & Pick Element helpers', () {
    test('isLoopbackPreviewUri matches only http(s) loopback addresses', () {
      expect(isLoopbackPreviewUri(Uri.parse('http://127.0.0.1:8080/')), isTrue);
      expect(isLoopbackPreviewUri(Uri.parse('http://localhost:3000/app?x=1')), isTrue);
      expect(isLoopbackPreviewUri(Uri.parse('https://[::1]:5173/')), isTrue);
      expect(isLoopbackPreviewUri(Uri.parse('https://example.com/')), isFalse);
      expect(isLoopbackPreviewUri(Uri.parse('file:///root/index.html')), isFalse);
      expect(isLoopbackPreviewUri(Uri.parse('javascript:alert(1)')), isFalse);
    });

    test('previewModeOf and artifactPreviewable enable in-app HTML preview', () {
      expect(previewModeOf('/root/workspace/index.html'), PreviewMode.html);
      expect(previewModeOf('/root/workspace/page.HTM'), PreviewMode.html);
      expect(
        artifactPreviewable(const Artifact(path: '/root/workspace/index.html', origin: ArtifactOrigin.linked, turn: 0)),
        isTrue,
      );
      expect(
        artifactPreviewable(const Artifact(path: '/root/workspace/saved.mhtml', origin: ArtifactOrigin.linked, turn: 0)),
        isFalse,
      );
    });

    test('formatPickedElementSnippet builds readable prompt block', () {
      final snippet = formatPickedElementSnippet(
        {
          'sel': '#hero > button.cta',
          'tag': 'button',
          'text': '立即开始',
          'html': '<button class="cta">立即开始</button>',
        },
        sourceLabel: 'index.html',
      );
      expect(snippet, contains('`<button>`'));
      expect(snippet, contains('`#hero > button.cta`'));
      expect(snippet, contains('（index.html）'));
      expect(snippet, contains('文字：立即开始'));
      expect(snippet, contains('```html\n<button class="cta">立即开始</button>\n```'));
    });

    test('insertComposerSnippet appends cleanly with newline and moves caret', () {
      final empty = insertComposerSnippet(TextEditingValue.empty, '页面元素 `<button>`');
      expect(empty.text, '页面元素 `<button>`\n');
      expect(empty.selection.baseOffset, empty.text.length);

      const existing = TextEditingValue(
        text: '请把这里改大一点',
        selection: TextSelection.collapsed(offset: 8),
      );
      final merged = insertComposerSnippet(existing, '页面元素 `<h1>`');
      expect(merged.text, '请把这里改大一点\n页面元素 `<h1>`\n');
      expect(merged.selection.baseOffset, merged.text.length);
    });
  });
}
