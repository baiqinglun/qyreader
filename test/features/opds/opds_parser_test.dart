import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/opds/opds_parser.dart';

void main() {
  group('OPDS 1.2 Atom XML parser', () {
    test('parses navigation, books, covers, relative urls, and formats', () {
      const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/terms/">
  <title>我的书库</title>
  <subtitle>OPDS 测试源</subtitle>
  <link rel="search" type="application/opensearchdescription+xml" href="/opds/search.xml"/>
  <link rel="next" type="application/atom+xml;profile=opds-catalog" href="page2.xml"/>
  <entry>
    <id>nav-1</id>
    <title>最近更新</title>
    <summary>按时间倒序</summary>
    <link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="/opds/recent"/>
  </entry>
  <entry>
    <id>book-1</id>
    <title>三体</title>
    <author><name>刘慈欣</name></author>
    <dc:publisher>重庆出版社</dc:publisher>
    <category label="科幻"/>
    <summary>&lt;p&gt;地球往事&lt;br/&gt;第一部&lt;/p&gt;</summary>
    <link rel="http://opds-spec.org/image/thumbnail" type="image/jpeg" href="/covers/1-thumb.jpg"/>
    <link rel="http://opds-spec.org/image" type="image/jpeg" href="/covers/1.jpg"/>
    <link rel="http://opds-spec.org/acquisition" type="application/x-mobipocket-ebook" href="/dl/1.mobi"/>
    <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="/dl/1.epub"/>
    <link rel="http://opds-spec.org/acquisition" type="application/pdf" href="/dl/1.pdf"/>
  </entry>
</feed>''';

      final feed = parseOpdsFeed(xml, baseUrl: 'http://example.com/opds/index.xml');
      expect(feed.title, '我的书库');
      expect(feed.subtitle, 'OPDS 测试源');
      expect(feed.searchUrl, 'http://example.com/opds/search.xml');
      expect(feed.searchIsOpenSearchDesc, isTrue);
      expect(feed.nextUrl, 'http://example.com/opds/page2.xml');

      expect(feed.navigationEntries, hasLength(1));
      expect(feed.navigationEntries.first.title, '最近更新');
      expect(
        feed.navigationEntries.first.navigationUrl,
        'http://example.com/opds/recent',
      );

      expect(feed.bookEntries, hasLength(1));
      final book = feed.bookEntries.first;
      expect(book.title, '三体');
      expect(book.authorText, '刘慈欣');
      expect(book.publisher, '重庆出版社');
      expect(book.categories, ['科幻']);
      expect(book.summary, '地球往事\n第一部');
      expect(book.thumbnailUrl, 'http://example.com/covers/1-thumb.jpg');
      expect(book.coverUrl, 'http://example.com/covers/1.jpg');

      // 支持格式排序：EPUB 优先于 MOBI，过滤掉 PDF
      final supported = book.supportedAcquisitionLinks;
      expect(supported.map((l) => l.inferredFormat).toList(), ['EPUB', 'MOBI']);
      expect(supported.first.href, 'http://example.com/dl/1.epub');
    });

    test('parses OpenSearch description and expands template', () {
      const osd = '''<?xml version="1.0" encoding="UTF-8"?>
<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
  <ShortName>Test</ShortName>
  <Url type="application/atom+xml;profile=opds-catalog" template="/opds/search?q={searchTerms}&amp;page={startPage?}"/>
</OpenSearchDescription>''';

      final tpl = parseOpenSearchTemplate(
        osd,
        baseUrl: 'http://example.com/opds/search.xml',
      );
      expect(tpl, 'http://example.com/opds/search?q={searchTerms}&page={startPage?}');
      expect(
        expandSearchTemplate(tpl!, '余华 活着'),
        'http://example.com/opds/search?q=%E4%BD%99%E5%8D%8E+%E6%B4%BB%E7%9D%80&page=',
      );
    });
  });

  group('OPDS 2.0 JSON parser', () {
    test('parses navigation, publications, and templated search', () {
      const json = '''{
  "metadata": { "title": "Z-Lib OPDS 2" },
  "links": [
    { "rel": "search", "href": "/search{?query}", "templated": true },
    { "rel": "next", "href": "/catalog?page=2" }
  ],
  "navigation": [
    { "title": "热门", "href": "/popular" }
  ],
  "publications": [
    {
      "metadata": {
        "title": "活着",
        "author": [{ "name": "余华" }],
        "description": "<b>经典</b>小说",
        "language": "zh"
      },
      "images": [
        { "href": "/img/small.jpg", "width": 200 },
        { "href": "/img/large.jpg", "width": 600 }
      ],
      "links": [
        { "rel": "http://opds-spec.org/acquisition", "type": "application/epub+zip", "href": "/books/huozhe.epub" }
      ]
    }
  ]
}''';

      final feed = parseOpdsFeed(
        json,
        baseUrl: 'https://books.example.com/catalog',
        contentType: 'application/opds+json',
      );
      expect(feed.title, 'Z-Lib OPDS 2');
      expect(feed.nextUrl, 'https://books.example.com/catalog?page=2');
      expect(feed.searchUrl, 'https://books.example.com/search{?query}');
      expect(
        expandSearchTemplate(feed.searchUrl!, '三体'),
        'https://books.example.com/search?query=%E4%B8%89%E4%BD%93',
      );
      expect(feed.navigationEntries, hasLength(1));
      expect(feed.bookEntries, hasLength(1));
      final book = feed.bookEntries.first;
      expect(book.title, '活着');
      expect(book.authorText, '余华');
      expect(book.summary, '经典小说');
      expect(book.thumbnailUrl, 'https://books.example.com/img/small.jpg');
      expect(book.coverUrl, 'https://books.example.com/img/large.jpg');
      expect(book.acquisitionLinks.first.inferredFormat, 'EPUB');
    });
  });
}
