import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/opds/opds_client.dart';
import 'package:qy_reader/features/opds/opds_models.dart';

void main() {
  group('URL and filename helpers', () {
    test('validateOpdsUrl accepts http/https and rejects invalid schemes', () {
      expect(validateOpdsUrl('http://192.168.1.2:8080/opds'), isNull);
      expect(validateOpdsUrl('https://opds.example.com/catalog'), isNull);
      expect(validateOpdsUrl(''), isNotNull);
      expect(validateOpdsUrl('ftp://example.com/opds'), isNotNull);
      expect(validateOpdsUrl('not a url'), isNotNull);
    });

    test('isSameOrigin checks scheme, host, and effective port', () {
      expect(
        isSameOrigin(
          Uri.parse('https://example.com/a'),
          Uri.parse('https://example.com:443/b'),
        ),
        isTrue,
      );
      expect(
        isSameOrigin(
          Uri.parse('http://example.com/a'),
          Uri.parse('http://example.com:8080/b'),
        ),
        isFalse,
      );
      expect(
        isSameOrigin(
          Uri.parse('https://a.example.com'),
          Uri.parse('https://b.example.com'),
        ),
        isFalse,
      );
    });

    test('resolveDownloadFileName handles RFC 5987 and sanitizes paths', () {
      const link = OpdsLink(
        href: 'http://example.com/dl/1',
        type: 'application/epub+zip',
      );
      expect(
        resolveDownloadFileName(
          bookTitle: 'fallback',
          link: link,
          contentDisposition: "attachment; filename*=UTF-8''%E4%B8%89%E4%BD%93.epub",
        ),
        '三体.epub',
      );
      expect(
        resolveDownloadFileName(
          bookTitle: '../../evil:name?',
          link: link,
        ),
        'evil_name_.epub',
      );
    });
  });

  group('OpdsClient with local HttpServer', () {
    late HttpServer primary;
    late HttpServer other;
    String? primaryAuthHeader;
    String? otherAuthHeader;

    setUp(() async {
      primaryAuthHeader = null;
      otherAuthHeader = null;
      primary = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);

      other.listen((req) async {
        otherAuthHeader = req.headers.value(HttpHeaders.authorizationHeader);
        req.response.headers.contentType = ContentType('application', 'epub+zip');
        req.response.add(utf8.encode('FAKE-EPUB-BYTES'));
        await req.response.close();
      });

      primary.listen((req) async {
        primaryAuthHeader = req.headers.value(HttpHeaders.authorizationHeader);
        final path = req.uri.path;
        if (path == '/opds') {
          req.response.headers.contentType =
              ContentType('application', 'atom+xml', charset: 'utf-8');
          req.response.write('''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Local OPDS</title>
  <link rel="search" type="application/opensearchdescription+xml" href="/search.xml"/>
  <entry>
    <id>b1</id>
    <title>测试书</title>
    <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="/dl/redirect"/>
  </entry>
</feed>''');
          await req.response.close();
        } else if (path == '/search.xml') {
          req.response.headers.contentType = ContentType('application', 'xml');
          req.response.write('''<?xml version="1.0" encoding="UTF-8"?>
<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
  <Url type="application/atom+xml;profile=opds-catalog" template="/search?q={searchTerms}"/>
</OpenSearchDescription>''');
          await req.response.close();
        } else if (path == '/dl/redirect') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(
            HttpHeaders.locationHeader,
            'http://127.0.0.1:${other.port}/book.epub',
          );
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });
    });

    tearDown(() async {
      await primary.close(force: true);
      await other.close(force: true);
    });

    test('sends Basic Auth to same origin and strips it on cross-origin redirect', () async {
      final client = OpdsClient(
        baseUrl: 'http://127.0.0.1:${primary.port}/opds',
        username: 'alice',
        password: 'secret',
      );
      final tempDir = await Directory.systemTemp.createTemp('opds_test_');
      try {
        final feed = await client.fetchFeed('http://127.0.0.1:${primary.port}/opds');
        expect(feed.title, 'Local OPDS');
        expect(
          primaryAuthHeader,
          'Basic ${base64Encode(utf8.encode('alice:secret'))}',
        );

        final tpl = await client.resolveSearchTemplate(feed);
        expect(tpl, 'http://127.0.0.1:${primary.port}/search?q={searchTerms}');

        final entry = feed.bookEntries.first;
        final path = await client.downloadBook(
          entry: entry,
          link: entry.acquisitionLinks.first,
          targetDir: tempDir,
        );
        expect(File(path).existsSync(), isTrue);
        expect(await File(path).readAsString(), 'FAKE-EPUB-BYTES');
        // 跨源重定向不应携带 Authorization 头
        expect(otherAuthHeader, isNull);
      } finally {
        client.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    });
  });
}
