/// EPUB 图片提取与图片库单测：测试内动态构造最小 EPUB（zip），不依赖
/// 二进制 fixture。覆盖：
/// - 解析器把 `<img>` 折算成占位符并记录引用（行内 / 块级 / 裸图）；
/// - 引用带原书尺寸（width/height 属性、CSS width 百分比）；
/// - `NativeImageLibrary` 的按需解压、缺图判定与图片头尺寸解析。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/data/parsers/epub/epub_image_ref.dart';
import 'package:qy_reader/data/parsers/epub/epub_parser.dart';
import 'package:qy_reader/features/reader/native/native_images.dart';

const String _containerXml = '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
''';

String _opf({required String xhtmlName}) => '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:uuid:1234</dc:identifier>
    <dc:title>插图之书</dc:title>
    <dc:creator>张三</dc:creator>
    <dc:language>zh-CN</dc:language>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="css" href="style.css" media-type="text/css"/>
    <item id="pic" href="Images/pic.jpg" media-type="image/jpeg"/>
    <item id="ch1" href="text/$xhtmlName" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>
''';

const String _nav = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>目录</title></head>
<body>
  <nav epub:type="toc">
    <ol><li><a href="text/ch1.xhtml">第一章</a></li></ol>
  </nav>
</body>
</html>
''';

/// 极小 PNG 头：89 'PNG' + IHDR（宽 2 高 3）。
final Uint8List _pngBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x02, // 宽 = 2
  0x00, 0x00, 0x00, 0x03, // 高 = 3
  0x08, 0x06, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, // IHDR CRC（解析器不校验）
  0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

/// 极小 JPEG 头：SOI + SOF0（高 5 宽 7）+ EOI。
final Uint8List _jpegBytes = Uint8List.fromList(<int>[
  0xFF, 0xD8, //
  0xFF, 0xC0, 0x00, 0x0B, 0x08, //
  0x00, 0x05, // 高 = 5
  0x00, 0x07, // 宽 = 7
  0x01, 0x01, 0x00, 0x00, 0x00,
  0xFF, 0xD9,
]);

/// 极小 GIF 头：'GIF89a' + 逻辑屏幕宽 11 高 9。
final Uint8List _gifBytes = Uint8List.fromList(<int>[
  0x47, 0x49, 0x46, 0x38, 0x39, 0x61, //
  0x0B, 0x00, // 宽 = 11
  0x09, 0x00, // 高 = 9
  0x00, 0x00, 0x00,
]);

/// WebP VP8X（扩展格式）：宽 100 高 50。
final Uint8List _webpVp8xBytes = Uint8List.fromList(<int>[
  0x52, 0x49, 0x46, 0x46, // 'RIFF'
  0x1A, 0x00, 0x00, 0x00, //
  0x57, 0x45, 0x42, 0x50, // 'WEBP'
  0x56, 0x50, 0x38, 0x58, // 'VP8X'
  0x0A, 0x00, 0x00, 0x00, // chunk size
  0x00, 0x00, 0x00, 0x00, // flags
  0x63, 0x00, 0x00, // 宽 - 1 = 99
  0x31, 0x00, 0x00, // 高 - 1 = 49
]);

/// WebP VP8（有损）：宽 320 高 240。
final Uint8List _webpVp8Bytes = Uint8List.fromList(<int>[
  0x52, 0x49, 0x46, 0x46, // 'RIFF'
  0x1A, 0x00, 0x00, 0x00, //
  0x57, 0x45, 0x42, 0x50, // 'WEBP'
  0x56, 0x50, 0x38, 0x20, // 'VP8 '
  0x0A, 0x00, 0x00, 0x00, // chunk size
  0x00, 0x00, 0x00, // frame tag
  0x9D, 0x01, 0x2A, // 同步码
  0x40, 0x01, // 宽 = 0x0140 = 320
  0xF0, 0x00, // 高 = 240
]);

/// WebP VP8L（无损）：宽 64 高 32。
final Uint8List _webpVp8lBytes = Uint8List.fromList(<int>[
  0x52, 0x49, 0x46, 0x46, // 'RIFF'
  0x12, 0x00, 0x00, 0x00, //
  0x57, 0x45, 0x42, 0x50, // 'WEBP'
  0x56, 0x50, 0x38, 0x4C, // 'VP8L'
  0x05, 0x00, 0x00, 0x00, // chunk size
  0x2F, // 签名
  0x3F, 0xC0, 0x07, 0x00, // 宽-1 = 63（低 14 位）/ 高-1 = 31（次 14 位）
]);

/// 带 APP0（EXIF）段的 JPEG：SOI + APP0 + SOF0（高 5 宽 7）+ EOI。
final Uint8List _jpegExifBytes = Uint8List.fromList(<int>[
  0xFF, 0xD8, // SOI
  0xFF, 0xE1, 0x00, 0x10, // APP0，段长 16（含长度字段本身）
  0x45, 0x78, 0x69, 0x66, 0x00, 0x00, // 'Exif' + 填充
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0xFF, 0xC0, 0x00, 0x0B, 0x08, // SOF0
  0x00, 0x05, // 高 = 5
  0x00, 0x07, // 宽 = 7
  0x01, 0x01, 0x00, 0x00, 0x00,
  0xFF, 0xD9, // EOI
]);

Uint8List _buildEpub({required String xhtml, String css = ''}) {
  final encoder = ZipEncoder();
  final archive = Archive();
  void add(String name, List<int> bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  void addText(String name, String content) => add(name, utf8.encode(content));

  addText('mimetype', 'application/epub+zip');
  addText('META-INF/container.xml', _containerXml);
  addText('OEBPS/content.opf', _opf(xhtmlName: 'ch1.xhtml'));
  addText('OEBPS/nav.xhtml', _nav);
  addText('OEBPS/text/ch1.xhtml', xhtml);
  if (css.isNotEmpty) addText('OEBPS/style.css', css);
  add('OEBPS/Images/pic.jpg', _jpegBytes);
  add('OEBPS/Images/pic.png', _pngBytes);
  return Uint8List.fromList(encoder.encode(archive));
}

void main() {

  test('图片只改变排版坐标：旧进度、FTS、笔记的正文坐标不变', () {
    for (final body in [
      '<p>甲。<img src="../Images/pic.png"/>乙丙。</p>',
      '<p>甲。</p><p><img src="../Images/pic.png"/></p><p>乙丙。</p>',
      '<p>甲 <img src="../Images/pic.png"/> 乙。</p>',
      '<p>这是一个超过二十五个字符的扫描重排正文段落还没有结束所以应该合并</p>'
          '<p><img src="../Images/pic.png"/></p><p>后续文字。</p>',
    ]) {
      String html(String b) => '<html xmlns="http://www.w3.org/1999/xhtml">'
          '<head><title>t</title></head><body>$b</body></html>';
      final actual = parseEpub(_buildEpub(xhtml: html(body)), 't.epub');
      final withoutImages = body.replaceAll(RegExp(r'<img[^>]*>'), '');
      final baseline = parseEpub(_buildEpub(xhtml: html(withoutImages)), 't.epub');
      expect(actual.chapters.map((c) => c.bodyText).toList(),
          baseline.chapters.map((c) => c.bodyText).toList());
      expect(actual.chapters.single.bodyText, isNot(contains(kImagePlaceholder)));
      expect(actual.chapters.single.layoutText, contains(kImagePlaceholder));
    }
  });

  test('两个真实图片可并发读尺寸，不因共享游标被误判坏图', () async {
    final file = await writeTempEpub(_buildEpub(xhtml:
      '<html xmlns="http://www.w3.org/1999/xhtml"><body><p>正文</p></body></html>'));
    final lib = (await NativeImageLibrary.open(file))!;
    addTearDown(lib.dispose);
    await lib.ensureDims(const [
      EpubImageRef(src: 'OEBPS/Images/pic.jpg'),
      EpubImageRef(src: 'OEBPS/Images/pic.png'),
    ]);
    expect(lib.dimsOf('OEBPS/Images/pic.jpg'), (7, 5));
    expect(lib.dimsOf('OEBPS/Images/pic.png'), (2, 3));
    expect(lib.isBroken('OEBPS/Images/pic.png'), isFalse);
  });

  test('内联 CSS 覆盖 HTML 尺寸，auto 清除样式表固定高度', () {
    final parsed = parseEpub(_buildEpub(xhtml:
      '<html xmlns="http://www.w3.org/1999/xhtml"><body><p>'
      '<img src="../Images/pic.png" width="600" height="200" '
      'style="width:100px;height:auto"/></p></body></html>',
      css: 'img { height: 300px; }'), 't.epub');
    final image = parsed.chapters.single.imageRefs.single;
    expect(image.widthPx, 100);
    expect(image.heightPx, isNull);
  });

  test('关闭图库时仍有在途读取：结束后不再回写缓存或通知', () async {
    final file = await writeTempEpub(_buildEpub(xhtml:
      '<html xmlns="http://www.w3.org/1999/xhtml"><body><p>正文</p></body></html>'));
    final lib = (await NativeImageLibrary.open(file))!;
    var notifications = 0;
    lib.addListener(() => notifications++);
    final pending = lib.ensureDims(const [EpubImageRef(src: 'OEBPS/Images/pic.jpg')]);
    lib.dispose();
    await pending;
    expect(notifications, 0);
    expect(lib.dimsOf('OEBPS/Images/pic.jpg'), isNull);
  });

  group('解析器：图片占位符与引用', () {
    test('块级图片自成一段，引用带 zip 路径与原书尺寸', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p>前文段落。</p>
<div class="illust"><img src="../Images/pic.jpg" width="300" height="200"/></div>
<p>后文段落。</p>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      expect(parsed.chapters, hasLength(1));
      final chapter = parsed.chapters.single;
      // 块级图片自成一段：占位符独占一行，夹在两段之间。
      expect(chapter.layoutText, '前文段落。\n\uFFFC\n后文段落。');
      expect(chapter.imageOffsets, hasLength(1));
      expect(chapter.imageRefs, hasLength(1));
      expect(chapter.layoutText.codeUnitAt(chapter.imageOffsets.single), 0xFFFC);
      final ref = chapter.imageRefs.single;
      expect(ref.src, 'OEBPS/Images/pic.jpg');
      expect(ref.widthPx, 300);
      expect(ref.heightPx, 200);
    });

    test('行内图片占位符嵌在段中文本里', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p>文字<img src="../Images/pic.png"/>继续。</p>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      final chapter = parsed.chapters.single;
      expect(chapter.layoutText, '文字\uFFFC继续。');
      expect(chapter.imageRefs.single.src, 'OEBPS/Images/pic.png');
    });

    test('CSS width 百分比折算成 widthPct', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head>
<title>t</title>
<link href="../style.css" type="text/css" rel="stylesheet"/>
</head><body>
<div class="logo"><img class="logo" src="../Images/pic.jpg"/></div>
</body></html>
''';
      const css = 'img.logo { width: 100%; }';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml, css: css), '插图之书.epub');
      final ref = parsed.chapters.single.imageRefs.single;
      expect(ref.widthPct, closeTo(1.0, 0.001));
      expect(ref.widthPx, isNull);
    });

    test('外链与缺失 src 不产生占位符', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p><img src="https://example.com/a.jpg"/>甲</p>
<p><img/>乙</p>
<p><img src="../Images/not-exist.jpg"/>丙</p>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      final chapter = parsed.chapters.single;
      // 外链 / 空 src 不产生占位符；zip 里缺文件只是引用指不到条目，
      // 解析层照常保留（由图片库运行时判 broken）。
      expect(chapter.imageRefs, hasLength(1));
      expect(chapter.imageRefs.single.src, 'OEBPS/Images/not-exist.jpg');
      expect(chapter.layoutText, '甲\n乙\n\uFFFC丙');
      expect(chapter.imageOffsets, [chapter.layoutText.indexOf(kImagePlaceholder)]);
    });

    test('svg 里的 image 标签也能提取', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p>甲</p>
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="50">
  <image xlink:href="../Images/pic.png" width="100" height="50"/>
</svg>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      expect(parsed.chapters.single.imageRefs.single.src, 'OEBPS/Images/pic.png');
    });

    test('整书无图时正文与旧解析一致（不含占位符）', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p>普通段落。</p>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      expect(parsed.chapters.single.bodyText, contains('普通段落。'));
      expect(
        parsed.chapters.single.bodyText.contains(kImagePlaceholder),
        isFalse,
      );
    });
  });

  group('imageSizeOf：图片头尺寸解析', () {
    test('PNG IHDR', () {
      expect(imageSizeOf(_pngBytes), (2, 3));
    });

    test('JPEG SOF0', () {
      expect(imageSizeOf(_jpegBytes), (7, 5));
    });

    test('未知格式返回 null', () {
      expect(imageSizeOf(Uint8List.fromList([1, 2, 3, 4])), isNull);
    });
  });

  group('NativeImageLibrary：按需解压与尺寸', () {
    late NativeImageLibrary library;

    setUp(() async {
      final file = await writeTempEpub(
        _buildEpub(
          xhtml: '<html xmlns="http://www.w3.org/1999/xhtml"><body>'
              '<p>正文</p></body></html>',
        ),
      );
      final opened = await NativeImageLibrary.open(file);
      expect(opened, isNotNull);
      library = opened!;
    });

    tearDown(() => library.dispose());

    test('条目存在性与按需读取', () async {
      expect(library.canLoad('OEBPS/Images/pic.png'), isTrue);
      expect(library.canLoad('OEBPS/Images/none.jpg'), isFalse);
      final bytes = await library.readEntry('OEBPS/Images/pic.png');
      expect(bytes, isNotNull);
      expect(bytes, _pngBytes);
      // 再读一次命中缓存，内容一致。
      expect(await library.readEntry('OEBPS/Images/pic.png'), _pngBytes);
    });

    test('ensureDims 解析图片头并递增 revision；缺图记为 broken', () async {
      const ref = EpubImageRef(src: 'OEBPS/Images/pic.png');
      const missing = EpubImageRef(src: 'OEBPS/Images/none.jpg');
      expect(library.hasDimsFor([ref, missing]), isFalse);
      final before = library.revision;
      await library.ensureDims([ref, missing]);
      expect(library.hasDimsFor([ref, missing]), isTrue);
      expect(library.dimsOf(ref.src), (2, 3));
      expect(library.isBroken(missing.src), isTrue);
      expect(library.isBroken(ref.src), isFalse);
      expect(library.revision, greaterThan(before));
      // 已就绪的引用不再触发新 revision。
      final stable = library.revision;
      await library.ensureDims([ref]);
      expect(library.revision, stable);
    });

    test('缺图尺寸上下文按极小占位处理', () async {
      const missing = EpubImageRef(src: 'OEBPS/Images/none.jpg');
      await library.ensureDims([missing]);
      final ctx = ImageLayoutContext(
        library: _LibraryAdapter(library),
        contentWidth: 320,
        maxHeight: 500,
      );
      final (w, h) = ctx.sizeFor(missing);
      expect(h, lessThan(8));
      expect(w, lessThan(16));
    });
  });

  group('ImageLayoutContext：显示尺寸换算', () {
    test('显式 width/height 超宽时等比压回版心', () {
      final (w, h) = _ctx().sizeFor(
        const EpubImageRef(src: 'a.jpg', widthPx: 600, heightPx: 400),
      );
      expect(w, closeTo(320, 0.01));
      expect(h, closeTo(320 * 400 / 600, 0.01));
    });

    test('满宽兜底（尺寸未就绪）与高度封顶', () {
      final (w, h) = _ctx().sizeFor(const EpubImageRef(src: 'b.jpg'));
      expect(w, closeTo(320, 0.01));
      expect(h, closeTo(320 * 0.75, 0.01));
      final tall = _ctx().sizeFor(
        const EpubImageRef(src: 'c.jpg', widthPx: 200, heightPx: 4000),
      );
      expect(tall.$2, closeTo(452, 0.01)); // maxHeight 封顶
      expect(tall.$1, lessThan(200));
    });

    test('CSS 百分比宽度按版心换算', () {
      final (w, h) = _ctx().sizeFor(
        const EpubImageRef(src: 'd.jpg', widthPct: 0.5),
      );
      expect(w, closeTo(160, 0.01));
    });
  });

  group('解析器：图片路径与样式边界', () {
    test('src 带 fragment 时按路径解析（去掉锚点）', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p><img src="../Images/pic.jpg#p12"/></p>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      expect(parsed.chapters.single.imageRefs.single.src, 'OEBPS/Images/pic.jpg');
    });

    test('src 的百分号编码被解码', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p><img src="../Images/pic%20one.jpg"/></p>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      expect(parsed.chapters.single.imageRefs.single.src, 'OEBPS/Images/pic one.jpg');
    });

    test('多级相对路径按文档所在目录解析', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p><img src="../../Images/pic.jpg"/></p>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      expect(parsed.chapters.single.imageRefs.single.src, 'Images/pic.jpg');
    });

    test('内联 style 的 width/height 生效', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p><img src="../Images/pic.jpg" style="width:200px;height:100px"/></p>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      final ref = parsed.chapters.single.imageRefs.single;
      expect(ref.widthPx, 200);
      expect(ref.heightPx, 100);
    });

    test('外部 CSS 的 height 声明生效', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p><img src="../Images/pic.jpg"/></p>
</body></html>
''';
      const css = 'img { height: 120px; }';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml, css: css), '插图之书.epub');
      final ref = parsed.chapters.single.imageRefs.single;
      expect(ref.heightPx, 120);
      expect(ref.widthPx, isNull);
    });

    test('CSS 百分比高度被忽略（没有基准高度，交给内在宽高比）', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p><img src="../Images/pic.jpg"/></p>
</body></html>
''';
      const css = 'img { height: 100%; }';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml, css: css), '插图之书.epub');
      final ref = parsed.chapters.single.imageRefs.single;
      expect(ref.heightPx, isNull);
      expect(ref.widthPx, isNull);
      expect(ref.widthPct, isNull);
    });

    test('图片在标题里也提取（占位符留在标题文本中）', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<h2>小标题<img src="../Images/pic.jpg"/></h2>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      final chapter = parsed.chapters.single;
      expect(chapter.imageRefs.single.src, 'OEBPS/Images/pic.jpg');
      expect(chapter.layoutText, contains(kImagePlaceholder));
    });

    test('嵌套块里的图片按文档顺序提取', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<div class="wrap"><p>甲</p><p>乙<img src="../Images/pic.png"/></p></div>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      final chapter = parsed.chapters.single;
      expect(chapter.imageRefs.single.src, 'OEBPS/Images/pic.png');
      expect(chapter.layoutText, contains('甲'));
      expect(chapter.layoutText, contains('乙$kImagePlaceholder'));
    });

    test('img 的 xlink:href 也能取到 src', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<p><img xlink:href="../Images/pic.png"/></p>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      expect(parsed.chapters.single.imageRefs.single.src, 'OEBPS/Images/pic.png');
    });

    test('裸图（不在块级元素里）自成一段', () {
      const xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
<section><img src="../Images/pic.png"/></section>
</body></html>
''';
      final parsed = parseEpub(_buildEpub(xhtml: xhtml), '插图之书.epub');
      final chapter = parsed.chapters.single;
      expect(chapter.imageRefs.single.src, 'OEBPS/Images/pic.png');
      expect(chapter.layoutText.trim(), kImagePlaceholder);
    });
  });

  group('pairImageRefs：占位符与引用配对', () {
    test('引用多于占位符时只输出能配上的部分', () {
      const a = EpubImageRef(src: 'a.jpg');
      const b = EpubImageRef(src: 'b.jpg');
      final paired = pairImageRefs('甲$kImagePlaceholder乙', [a, b]);
      expect(paired, hasLength(1));
      expect(paired.single.offset, 1);
      expect(paired.single.ref, a);
    });

    test('没有占位符时不产出', () {
      expect(pairImageRefs('纯文字', [const EpubImageRef(src: 'a.jpg')]), isEmpty);
    });

    test('正文为空或没有引用时不产出', () {
      expect(pairImageRefs('', [const EpubImageRef(src: 'a.jpg')]), isEmpty);
      expect(pairImageRefs(kImagePlaceholder, const []), isEmpty);
    });
  });

  group('NativeImageLibrary：条目与容错', () {
    test('非 zip 文件打开失败', () async {
      final file = await writeTempFile('这不是 zip 文件');
      expect(await NativeImageLibrary.open(file), isNull);
    });

    test('空文件打开失败', () async {
      final file = await writeTempFile('');
      expect(await NativeImageLibrary.open(file), isNull);
    });

    test('不存在的条目读不到内容', () async {
      final file = await writeTempEpub(
        _buildEpub(
          xhtml: '<html xmlns="http://www.w3.org/1999/xhtml"><body>'
              '<p>正文</p></body></html>',
        ),
      );
      final lib = await NativeImageLibrary.open(file);
      expect(lib, isNotNull);
      expect(await lib!.readEntry('OEBPS/Images/none.png'), isNull);
      lib.dispose();
    });

    test('条目名大小写不敏感', () async {
      final file = await writeTempEpub(
        _buildEpub(
          xhtml: '<html xmlns="http://www.w3.org/1999/xhtml"><body>'
              '<p>正文</p></body></html>',
        ),
      );
      final lib = await NativeImageLibrary.open(file);
      expect(lib, isNotNull);
      expect(lib!.canLoad('oebps/images/PIC.PNG'), isTrue);
      expect(await lib.readEntry('OEBPS/Images/pic.png'), _pngBytes);
      lib.dispose();
    });

    test('stored（不压缩）条目能读出原字节', () async {
      final file = await writeTempEpub(_buildStoredZip(_pngBytes));
      final lib = await NativeImageLibrary.open(file);
      expect(lib, isNotNull);
      expect(await lib!.readEntry('OEBPS/Images/pic.png'), _pngBytes);
      expect(lib.dimsOf('OEBPS/Images/pic.png'), isNull);
      lib.dispose();
    });
  });

  group('imageSizeOf：更多图片头', () {
    test('GIF 逻辑屏幕尺寸', () {
      expect(imageSizeOf(_gifBytes), (11, 9));
    });

    test('WebP VP8X（扩展格式）', () {
      expect(imageSizeOf(_webpVp8xBytes), (100, 50));
    });

    test('WebP VP8（有损）', () {
      expect(imageSizeOf(_webpVp8Bytes), (320, 240));
    });

    test('WebP VP8L（无损）', () {
      expect(imageSizeOf(_webpVp8lBytes), (64, 32));
    });

    test('JPEG 带 APP0 段时仍能找到 SOF', () {
      expect(imageSizeOf(_jpegExifBytes), (7, 5));
    });

    test('数据截断时返回 null', () {
      expect(imageSizeOf(_pngBytes.sublist(0, 12)), isNull);
      expect(imageSizeOf(_gifBytes.sublist(0, 5)), isNull);
    });
  });
}

ImageLayoutContext _ctx() => const ImageLayoutContext(
  library: _LibraryAdapter(null),
  contentWidth: 320,
  maxHeight: 500,
);

/// 把可空的库适配成 [ImageDimsSource]（测试假源）。
class _LibraryAdapter implements ImageDimsSource {
  const _LibraryAdapter(this.library);

  final NativeImageLibrary? library;

  @override
  (int, int)? dimsOf(String src) => library?.dimsOf(src);

  @override
  bool isBroken(String src) => library?.isBroken(src) ?? false;
}

/// 写临时 EPUB 文件（zip 读取测试用）。
Future<String> writeTempEpub(Uint8List bytes) async {
  final dir = await Directory.systemTemp.createTemp('qy_epub_img_test');
  final file = '${dir.path}${Platform.pathSeparator}book.epub';
  await File(file).writeAsBytes(bytes, flush: true);
  return file;
}

/// 写临时普通文件（非 zip 容错测试用）。
Future<String> writeTempFile(String content) async {
  final dir = await Directory.systemTemp.createTemp('qy_epub_img_test');
  final file = '${dir.path}${Platform.pathSeparator}raw.bin';
  await File(file).writeAsString(content, flush: true);
  return file;
}

/// 构造一个「图片以 stored（不压缩）方式存放」的 zip。
///
/// EPUB 里 JPEG/PNG 本来就压不动，很多书就是这样存的——图片库的
/// 按需解压必须同时支持 store（method 0）与 deflate（method 8）。
Uint8List _buildStoredZip(Uint8List pngBytes) {
  final encoder = ZipEncoder();
  final archive = Archive();
  final file = ArchiveFile('OEBPS/Images/pic.png', pngBytes.length, pngBytes)
    ..compression = CompressionType.none;
  archive.addFile(file);
  return Uint8List.fromList(encoder.encode(archive));
}
