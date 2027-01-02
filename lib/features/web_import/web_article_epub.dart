/// 把抽取好的网页文章打包成合法 EPUB 3（mimetype 首项且不压缩）。
///
/// 结构与 `weread_epub.dart` 同源：标题页 + 按 h1/h2 切章的正文；
/// 图片写入 `images/`（键为原文 URL），首个下载成功的图片兼作封面。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'web_article.dart';

/// 生成网页文章的 EPUB。
///
/// [images]：原文 URL → 已下载的字节；没下载到的图片在正文里整块跳过。
Uint8List buildWebArticleEpub(
  WebArticle article, {
  required String bookId,
  Map<String, Uint8List> images = const {},
}) {
  final title = article.title.trim().isEmpty
      ? '未命名文章'
      : article.title.trim();
  final archive = Archive();

  // 图片本地名：url → `img<n>.<ext>`（扩展名按字节嗅探，兜底 jpg）。
  final imageNames = <String, String>{};
  var imgIndex = 0;
  for (final img in article.images) {
    final bytes = images[img.url];
    if (bytes == null || bytes.isEmpty) continue;
    final ext = imageExtOf(bytes) ?? 'jpg';
    imageNames[img.url] = 'img${imgIndex++}.$ext';
  }

  // mimetype 必须是 zip 的第一项且 store（不压缩）。
  archive.addFile(
    ArchiveFile.bytes('mimetype', utf8.encode('application/epub+zip'))
      ..compression = CompressionType.none,
  );
  archive.addFile(
    ArchiveFile.string('META-INF/container.xml', _containerXml),
  );

  // 正文按 h1/h2 分章；首个下载成功的图片兼作封面。
  final chapters = _splitChapters(article, title, imageNames);
  final coverName = imageNames.values.isEmpty ? null : imageNames.values.first;

  archive.addFile(
    ArchiveFile.string(
      'OEBPS/content.opf',
      _contentOpf(
        bookId: bookId,
        title: title,
        author: article.author,
        chapters: chapters,
        imageNames: imageNames.values.toSet(),
        coverName: coverName,
      ),
    ),
  );
  archive.addFile(
    ArchiveFile.string('OEBPS/nav.xhtml', _navXhtml(title, chapters)),
  );
  archive.addFile(ArchiveFile.string('OEBPS/style.css', _styleCss));
  for (final chapter in chapters) {
    archive.addFile(
      ArchiveFile.string('OEBPS/${chapter.fileName}', chapter.xhtml),
    );
  }
  images.forEach((url, bytes) {
    final name = imageNames[url];
    if (name == null) return;
    archive.addFile(ArchiveFile.bytes('OEBPS/images/$name', bytes));
  });

  return ZipEncoder().encodeBytes(archive);
}

/// 一个正文章节。
class _Chapter {
  const _Chapter(this.title, this.fileName, this.xhtml);

  final String title;
  final String fileName;
  final String xhtml;
}

/// 按 h1/h2 切章；标题前的内容归第一章（标题用文章名）。
List<_Chapter> _splitChapters(
  WebArticle article,
  String title,
  Map<String, String> imageNames,
) {
  final groups = <(String?, List<WebBlock>)>[(null, <WebBlock>[])];
  for (final block in article.blocks) {
    if (block.isHeading && block.level <= 2) {
      groups.add((block.text, <WebBlock>[]));
      continue;
    }
    if (block.isImage && !imageNames.containsKey(block.image!.url)) {
      continue; // 没下载到的图片：跳过
    }
    groups.last.$2.add(block);
  }
  // 全是空组（只有图片但都没下到）：至少留一章，避免 spine 为空。
  final nonEmpty = groups.where((g) => g.$2.isNotEmpty).toList();
  final effective = nonEmpty.isEmpty
      ? [
          (
            null,
            <WebBlock>[const WebBlock.text('(正文抽取失败，仅有来源链接)')],
          ),
        ]
      : nonEmpty;

  final out = <_Chapter>[];
  // 标题页（含来源链接）。
  out.add(
    _Chapter(
      title,
      'title.xhtml',
      _chapterXhtml(
        title,
        title,
        [
          '<p style="text-align:center;color:#888;">来源：<a href="${_attr(article.sourceUrl)}">${_xml(article.sourceUrl)}</a></p>',
        ],
      ),
    ),
  );
  for (var i = 0; i < effective.length; i++) {
    final entry = effective[i];
    final chapterTitle = (entry.$1 ?? title).trim();
    out.add(
      _Chapter(
        chapterTitle,
        'chapter${i + 1}.xhtml',
        _chapterXhtml(title, chapterTitle, _blocksHtml(entry.$2, imageNames)),
      ),
    );
  }
  return out;
}

List<String> _blocksHtml(
  List<WebBlock> blocks,
  Map<String, String> imageNames,
) {
  return [
    for (final b in blocks)
      switch (b.type) {
        'image' =>
          '<p><img src="images/${_attr(imageNames[b.image!.url] ?? '')}" alt="${_attr(b.image!.alt)}"/></p>',
        'heading' => '<h2>${_xml(b.text)}</h2>',
        _ => '<p>${_xml(b.text)}</p>',
      },
  ];
}

String _chapterXhtml(
  String bookTitle,
  String chapterTitle,
  List<String> bodyHtml,
) =>
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<html xmlns="http://www.w3.org/1999/xhtml" '
    'xmlns:epub="http://www.idpf.org/2007/ops" lang="zh-CN">'
    '<head><title>${_xml(chapterTitle)}</title>'
    '<link rel="stylesheet" type="text/css" href="style.css"/></head>'
    '<body><section epub:type="chapter">'
    '<h1>${_xml(chapterTitle == bookTitle ? bookTitle : chapterTitle)}</h1>'
    '${bodyHtml.join()}'
    '</section></body></html>';

String _containerXml =
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<container version="1.0" '
    'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
    '<rootfiles><rootfile full-path="OEBPS/content.opf" '
    'media-type="application/oebps-package+xml"/></rootfiles></container>';

String _contentOpf({
  required String bookId,
  required String title,
  String? author,
  required List<_Chapter> chapters,
  required Set<String> imageNames,
  String? coverName,
}) {
  final modified = DateTime.now()
      .toUtc()
      .toIso8601String()
      .replaceAll(RegExp(r'\.\d+Z$'), 'Z');
  final creator = (author ?? '').trim();
  return '<?xml version="1.0" encoding="UTF-8"?>'
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
      'unique-identifier="bookid">'
      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
      '<dc:identifier id="bookid">urn:qyreader-web:${_xml(bookId)}</dc:identifier>'
      '<dc:title>${_xml(title)}</dc:title>'
      '${creator.isEmpty ? '' : '<dc:creator>${_xml(creator)}</dc:creator>'}'
      '<dc:language>zh-CN</dc:language>'
      '<meta property="dcterms:modified">$modified</meta>'
      '${coverName == null ? '' : '<meta name="cover" content="cover-image"/>'}'
      '</metadata>'
      '<manifest>'
      '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" '
      'properties="nav"/>'
      '<item id="style" href="style.css" media-type="text/css"/>'
      '${coverName == null ? '' : '<item id="cover-image" href="images/$coverName" '
          'media-type="${mediaTypeOf(coverName)}" properties="cover-image"/>'}'
      '${[
        for (final c in chapters)
          '<item id="f-${c.fileName}" href="${c.fileName}" '
              'media-type="application/xhtml+xml"/>',
      ].join()}'
      '${[
        for (final name in imageNames)
          '<item id="i-$name" href="images/$name" '
              'media-type="${mediaTypeOf(name)}"/>',
      ].join()}'
      '</manifest>'
      '<spine><itemref idref="nav"/>'
      '${chapters.map((c) => '<itemref idref="f-${c.fileName}"/>').join()}'
      '</spine>'
      '</package>';
}

String _navXhtml(String title, List<_Chapter> chapters) =>
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<html xmlns="http://www.w3.org/1999/xhtml" '
    'xmlns:epub="http://www.idpf.org/2007/ops" lang="zh-CN">'
    '<head><title>目录</title></head><body>'
    '<nav epub:type="toc" id="toc"><h1>目录</h1>'
    '<ol>${chapters.map((c) => '<li><a href="${c.fileName}">${_xml(c.title)}</a></li>').join()}</ol>'
    '</nav></body></html>';

const String _styleCss =
    'html, body { margin: 0; padding: 0; }\n'
    'body { padding: 1.2em; line-height: 1.7; }\n'
    'h1 { font-size: 1.4em; }\n'
    'img { max-width: 100%; }\n'
    'p { margin: 0 0 .8em; }\n';

/// 图片字节 → 扩展名（按 magic bytes；认不出返回 null）。
String? imageExtOf(Uint8List bytes) {
  if (bytes.length < 12) return null;
  if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return 'jpg';
  if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47) {
    return 'png';
  }
  if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) return 'gif';
  if (bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'webp';
  }
  return null;
}

/// 扩展名 → EPUB media-type。
String mediaTypeOf(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : name;
  return switch (ext) {
    'png' => 'image/png',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    _ => 'image/jpeg',
  };
}

String _xml(String input) => input
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

String _attr(String input) => _xml(input);
