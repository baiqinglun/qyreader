import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/data/parsers/epub/epub_parser.dart';

Uint8List _book(String body, {String notes = '', bool nav = false}) {
  final zip = Archive();
  void add(String name, String text) {
    final bytes = utf8.encode(text);
    zip.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add(
    'META-INF/container.xml',
    '<container><rootfiles><rootfile full-path="O/book.opf"/></rootfiles></container>',
  );
  add(
    'O/book.opf',
    '''<package><manifest>
    <item id="a" href="text/a.xhtml" media-type="application/xhtml+xml"/>
    <item id="b" href="notes.xhtml" media-type="application/xhtml+xml"/>
    ${nav ? '<item id="toc" properties="nav" href="toc.xhtml" media-type="application/xhtml+xml"/>' : ''}
    </manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>''',
  );
  if (nav) {
    add(
      'O/toc.xhtml',
      '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol>
  <li><a href="text/a.xhtml#ch1">第一章</a></li>
  <li><a href="text/a.xhtml#ch2">第二章</a></li>
  </ol></nav></body></html>''',
    );
  }
  add(
    'O/text/a.xhtml',
    '<html xmlns:epub="http://www.idpf.org/2007/ops"><body>$body</body></html>',
  );
  add(
    'O/notes.xhtml',
    '<html xmlns:epub="http://www.idpf.org/2007/ops"><body>$notes</body></html>',
  );
  return Uint8List.fromList(ZipEncoder().encode(zip));
}

void main() {
  test('同章重复引用、图片与空白不改变正文坐标，反向链接不触发', () {
    final c = parseEpub(
      _book(
        '''<p>甲 <img src="abc.jpg"/>   乙 <a epub:type="noteref" href="#n">[1]</a> 丙<a role="doc-noteref" href="#n">[1]</a></p>
    <aside epub:type="footnote" id="n"><p>注解第一段</p><p>第二段<a role="doc-backlink" href="#ch1">↩</a></p></aside>''',
      ),
      'a',
    ).chapters.first;
    expect(c.footnotes, hasLength(2));
    expect(c.footnotes.map((n) => n.start), [
      c.bodyText.indexOf('[1]'),
      c.bodyText.lastIndexOf('[1]'),
    ]);
    for (final n in c.footnotes) {
      expect(c.bodyText.substring(n.start, n.end), '[1]');
      expect(n.targetIndex, 0);
      expect(n.offset, c.bodyText.indexOf('注解'));
      expect(n.body, '注解第一段\n第二段');
    }
  });
  test('目录拆章及目录外尾注，跨文件相对路径和转义片段', () async {
    final parsed = await parseEpubInIsolate(
      _book(
        '''<p id="ch1">第一章<a href="#fn1"><sup>1</sup></a></p>
    <p id="ch2">第二章<a epub:type="noteref" href="../notes.xhtml#%E6%B3%A8">※</a></p>
    <p><a name="fn1"/>同文件注释</p>''',
        nav: true,
        notes: '<p>附录</p><p id="注">外部注释</p>',
      ),
      'a',
    );
    final cs = parsed.chapters;
    expect(cs, hasLength(3));
    expect(cs[0].footnotes.single.targetIndex, 1);
    expect(cs[0].footnotes.single.offset, cs[1].bodyText.indexOf('同文件'));
    expect(cs[1].footnotes.single.targetIndex, 2);
    expect(cs[1].footnotes.single.offset, cs[2].bodyText.indexOf('外部'));
    expect(cs[1].footnotes.single.body, '外部注释');
  });
  test('普通内外链接、缺失或损坏目标保持普通文本', () {
    final c = parseEpub(
      _book(
        '''<p><a href="#ch2">下一节</a><a href="#ch2">2</a><a href="https://example.org/#fn1"><sup>1</sup></a>
    <a epub:type="noteref" href="#missing">[3]</a><a epub:type="noteref" href="#%XX">[4]</a>
    <a href="../notes.xhtml#fn9">[9]</a><a href="#fn2">[2]</a></p>
    <p id="fn2"></p><p id="ch2">正文</p><p id="fn1">说明</p>''',
      ),
      'a',
    ).chapters.first;
    expect(c.footnotes, isEmpty);
    expect(c.bodyText, contains('下一节21'));
  });
}
