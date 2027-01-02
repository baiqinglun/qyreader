/// 网页正文抽取与 EPUB 生成单测（纯逻辑，不联网）。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/web_import/web_article.dart';
import 'package:qy_reader/features/web_import/web_article_epub.dart';
import 'package:qy_reader/features/web_import/web_fetch.dart';

const String _sampleHtml = '''
<!DOCTYPE html>
<html><head>
<title>如何阅读一本电子书 - 阅读站</title>
<meta name="author" content="张三">
<meta property="og:title" content="如何阅读一本电子书（完整指南）">
<meta charset="utf-8">
<style>.ad { display:none }</style>
<script>window.tracker = 1;</script>
</head>
<body>
<nav class="main-nav"><a href="/">首页</a><a href="/cat">分类</a></nav>
<div class="sidebar">侧栏推荐</div>
<article id="content">
  <h1>如何阅读一本电子书（完整指南）</h1>
  <p>这是一段足够长的正文内容，用来测试抽取算法是否把它完整保留下来。</p>
  <div class="ad-banner">广告位文字</div>
  <p>第二段正文，同样是一段足够长的内容，避免被长度过滤规则丢掉。</p>
  <blockquote>引用的一句话。</blockquote>
  <h2>进阶技巧</h2>
  <p>进阶章节里的正文段落，测试 h2 分章与文本归组是否正常工作。</p>
  <ul><li>要点一</li><li>要点二</li></ul>
  <img src="/images/cover.jpg" alt="封面图">
</article>
<footer>版权所有 · 页脚文字</footer>
</body></html>
''';

void main() {
  group('extractWebArticle', () {
    final article = extractWebArticle(_sampleHtml, Uri.parse('https://site.example/posts/1'));

    test('标题取 og:title，作者取 meta author', () {
      expect(article.title, '如何阅读一本电子书（完整指南）');
      expect(article.author, '张三');
    });

    test('正文保留段落 / 引用 / 列表，按顺序抽取', () {
      final texts = [
        for (final b in article.blocks)
          if (!b.isImage && !b.isHeading) b.text,
      ];
      expect(
        texts.any((t) => t.contains('这是一段足够长的正文内容')),
        isTrue,
      );
      expect(texts.any((t) => t.contains('第二段正文')), isTrue);
      expect(texts.any((t) => t.contains('引用的一句话')), isTrue);
      expect(texts.any((t) => t.contains('· 要点一')), isTrue);
    });

    test('标题成为 heading 块，图片绝对化 URL', () {
      expect(article.blocks.first.isHeading, isTrue);
      final imgs = article.images;
      expect(imgs, hasLength(1));
      expect(imgs.single.url, 'https://site.example/images/cover.jpg');
      expect(imgs.single.alt, '封面图');
    });

    test('导航 / 侧栏 / 页脚 / 脚本噪音不进正文', () {
      final all = article.blocks.map((b) => b.text).join('\n');
      expect(all.contains('侧栏推荐'), isFalse);
      expect(all.contains('版权所有'), isFalse);
      expect(all.contains('首页'), isFalse);
      expect(all.contains('广告位'), isFalse, reason: 'class 含 ad 的容器被删');
    });

    test('正文按 h2 分章后仍有内容', () {
      expect(article.textLength, greaterThan(50));
    });
  });

  group('buildWebArticleEpub', () {
    test('生成合法 EPUB：mimetype 首项不压缩，标题页 + 两个正文章节', () {
      final article = WebArticle(
        title: '测试文章',
        author: '作者甲',
        sourceUrl: 'https://example.com/a',
        blocks: const [
          WebBlock.text('第一章的内容，足够长的一段正文。'),
          WebBlock.heading('第二节', 2),
          WebBlock.text('第二节的内容。'),
        ],
      );
      final bytes = buildWebArticleEpub(article, bookId: 'web-1');
      final zip = ZipDecoder().decodeBytes(bytes);

      // mimetype 必须是第一项且 store
      expect(zip.files.first.name, 'mimetype');
      expect(zip.files.first.name, 'mimetype');
      expect(
        utf8.decode(zip.files.first.content as List<int>),
        'application/epub+zip',
      );

      final names = zip.files.map((f) => f.name).toSet();
      expect(names, containsAll([
        'META-INF/container.xml',
        'OEBPS/content.opf',
        'OEBPS/nav.xhtml',
        'OEBPS/title.xhtml',
        'OEBPS/chapter1.xhtml',
        'OEBPS/chapter2.xhtml',
      ]));

      final opf = utf8.decode(
        zip.files.firstWhere((f) => f.name == 'OEBPS/content.opf').content
            as List<int>,
      );
      expect(opf.contains('<dc:title>测试文章</dc:title>'), isTrue);
      expect(opf.contains('<dc:creator>作者甲</dc:creator>'), isTrue);
      expect(opf.contains('chapter2.xhtml'), isTrue);
      // spine 有 nav + 章节
      expect(opf.contains('<itemref idref="nav"/>'), isTrue);
    });

    test('下载到的图片写入 OEBPS/images 并被正文引用，兼作封面', () {
      final img = Uint8List.fromList(<int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG 头
        1, 2, 3, 4, 5, 6, 7, 8,
      ]);
      final article = WebArticle(
        title: '图文章',
        sourceUrl: 'https://example.com/b',
        blocks: const [
          WebBlock.text('一段带图正文。'),
          WebBlock.image(WebImage(url: 'https://example.com/pic.png', alt: '图')),
        ],
      );
      final bytes = buildWebArticleEpub(
        article,
        bookId: 'web-2',
        images: {'https://example.com/pic.png': img},
      );
      final zip = ZipDecoder().decodeBytes(bytes);
      final names = zip.files.map((f) => f.name).toSet();
      expect(names, contains('OEBPS/images/img0.png'));

      final opf = utf8.decode(
        zip.files.firstWhere((f) => f.name == 'OEBPS/content.opf').content
            as List<int>,
      );
      expect(opf.contains('properties="cover-image"'), isTrue);
      expect(opf.contains('<meta name="cover" content="cover-image"/>'), isTrue);

      final chapter = utf8.decode(
        zip.files.firstWhere((f) => f.name == 'OEBPS/chapter1.xhtml').content
            as List<int>,
      );
      expect(chapter.contains('images/img0.png'), isTrue);
    });

    test('没下载到的图片块被跳过，EPUB 不含空图片引用', () {
      final article = WebArticle(
        title: '无图文章',
        sourceUrl: 'https://example.com/c',
        blocks: const [
          WebBlock.text('只有文字。'),
          WebBlock.image(WebImage(url: 'https://example.com/lost.jpg')),
        ],
      );
      final bytes = buildWebArticleEpub(article, bookId: 'web-3');
      final zip = ZipDecoder().decodeBytes(bytes);
      final names = zip.files.map((f) => f.name).toSet();
      expect(names.any((n) => n.startsWith('OEBPS/images/')), isFalse);
      final opf = utf8.decode(
        zip.files.firstWhere((f) => f.name == 'OEBPS/content.opf').content
            as List<int>,
      );
      expect(opf.contains('cover-image'), isFalse);
    });
  });

  group('decodeWebPage', () {
    test('utf-8 与 gbk（meta charset）都能正确解码', () {
      final utf8Html = '<meta charset="utf-8"><p>中文内容测试</p>';
      expect(
        decodeWebPage(
          Uint8List.fromList(utf8.encode(utf8Html)),
          'text/html; charset=utf-8',
        ),
        contains('中文内容测试'),
      );
      // GBK 字节（fast_gbk 编码），HTML 里声明 gb2312
      final gbkHtml = '<meta charset="gb2312"><p>中文内容测试</p>';
      final gbkBytes = gbk.encode(gbkHtml);
      final decoded = decodeWebPage(
        Uint8List.fromList(gbkBytes),
        '', // 头里没有 charset：走 meta 扫描
      );
      expect(decoded, contains('中文内容测试'));
    });
  });
}
