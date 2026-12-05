/// 精排图片在阅读面的端到端链路：解析出的引用 → 图片库读到尺寸 → 排版
/// 预留显示行 → 绘制层拿到解码后的位图。
///
/// 这里是「真图片库 + 真阅读面」的组合测试（不是假源）：图片从临时 zip
/// 里按需解压，尺寸从 PNG 头解析，位图由引擎解码。
library;

import 'dart:io';
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/data/parsers/epub/epub_image_ref.dart';
import 'package:qy_reader/data/parsers/epub/epub_parser.dart';
import 'package:qy_reader/features/reader/native/native_chapter_source.dart';
import 'package:qy_reader/features/reader/native/native_images.dart';
import 'package:qy_reader/features/reader/native/native_reader_view.dart';
import 'package:qy_reader/features/reader/reader_settings.dart';

const String _pngPath = 'OEBPS/Images/pic.png';

/// 1×1 透明 PNG（合法可解码；显示尺寸由引用上的 width/height 决定）。
final Uint8List _pngBytes = Uint8List.fromList(<int>[137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82,0,0,0,32,0,0,0,24,8,6,0,0,0,155,83,255,52,0,0,0,39,73,68,65,84,120,156,237,206,33,1,0,0,12,4,161,235,95,122,139,241,6,129,167,171,91,74,64,64,64,64,64,64,64,64,64,64,96,29,120,226,67,250,76,72,203,71,112,0,0,0,0,73,69,78,68,174,66,96,130]);

/// 一张 200×150 的插图（显示尺寸走引用上的显式宽高，与原书一致）。
const EpubImageRef _picRef = EpubImageRef(
  src: _pngPath,
  widthPx: 200,
  heightPx: 150,
);

/// 插图夹在两段正文之间。
NativeChapter _chapter() => NativeChapter.fromBlocks(
  idx: 0,
  title: '第一章',
  href: 'c1.xhtml',
  blocks: <ParsedBlock>[
    const ParsedBlock(text: '这是插图前面的一段正文，内容足够长以便换行排版。'),
    const ParsedBlock(text: kImagePlaceholder, images: <EpubImageRef>[_picRef]),
    const ParsedBlock(text: '这是插图后面的一段正文，同样有一定长度。'),
  ],
  fallbackText: '',
);

/// 写一个只含图片条目的 zip（图片库按需解压用）。
Future<String> _writeImageZip() async {
  final encoder = ZipEncoder();
  final archive = Archive();
  archive.addFile(ArchiveFile(_pngPath, _pngBytes.length, _pngBytes));
  final dir = await Directory.systemTemp.createTemp('qy_reader_img_test');
  final file = '${dir.path}${Platform.pathSeparator}book.epub';
  await File(file).writeAsBytes(
    Uint8List.fromList(encoder.encode(archive)),
    flush: true,
  );
  return file;
}

/// 图片绘制层（私有类，按类型名找）。
Finder _imageRunHost() => find.byWidgetPredicate(
  (widget) => widget.runtimeType.toString() == '_ImageRunHost',
);

Widget _host(NativeReaderView view) =>
    MaterialApp(home: Scaffold(body: RepaintBoundary(
        key: const ValueKey('image-pixels'), child: view)));

void main() {
  testWidgets('阅读面挂了图片库：正文正常渲染并挂上图片绘制层', (tester) async {
    final file = await tester.runAsync(_writeImageZip);
    final library = await tester.runAsync(() => NativeImageLibrary.open(file!));
    expect(library, isNotNull);
    addTearDown(library!.dispose);

    // 尺寸先补齐（阅读面内部也会补，但那是真实异步，等不到 fake 时钟）。
    await tester.runAsync(() => library.ensureDims([_picRef]));
    expect(library.dimsOf(_pngPath), (32, 24));

    await tester.pumpWidget(
      _host(
        NativeReaderView(
          chapters: [_chapter()],
          settings: const ReadingSettings(
            fontSize: 18,
            lineHeight: 1.7,
            paragraphSpacing: 0.4,
            preciseTypesetting: true,
          ),
          padding: const EdgeInsets.all(16),
          theme: ReadingTheme.paper,
          initialChapterIndex: 0,
          initialOffset: 0,
          onPosition: (_) {},
          onCenterTap: () {},
          images: library,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(_imageRunHost(), findsOneWidget);
  });

  testWidgets('图片解码后绘制层拿到位图', (tester) async {
    final file = await tester.runAsync(_writeImageZip);
    final library = await tester.runAsync(() => NativeImageLibrary.open(file!));
    expect(library, isNotNull);
    addTearDown(library!.dispose);
    await tester.runAsync(() => library.ensureDims([_picRef]));

    await tester.pumpWidget(
      _host(
        NativeReaderView(
          chapters: [_chapter()],
          settings: const ReadingSettings(
            fontSize: 18,
            lineHeight: 1.7,
            paragraphSpacing: 0.4,
            preciseTypesetting: true,
          ),
          padding: const EdgeInsets.all(16),
          theme: ReadingTheme.paper,
          initialChapterIndex: 0,
          initialOffset: 0,
          onPosition: (_) {},
          onCenterTap: () {},
          images: library,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 解码是真实异步（引擎回调），给事件循环一点时间。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();

    // 解码结果按「路径 + 目标宽度」缓存，宽度取决于设备像素比——扫一遍。
    var decoded = false;
    for (var width = 48; width <= 2048; width++) {
      if (library.decodedSync(_pngPath, width) != null) {
        decoded = true;
        break;
      }
    }
    expect(decoded, isTrue);
    // A decoded cache entry alone cannot prove that the image was painted.
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('image-pixels')));
    final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 1));
    final bytes = await tester.runAsync(() => image!.toByteData(
      format: ui.ImageByteFormat.rawRgba));
    var red = 0;
    for (var i = 0; i < bytes!.lengthInBytes; i += 4) {
      if (bytes.getUint8(i) > 240 &&
          bytes.getUint8(i + 1) < 15 &&
          bytes.getUint8(i + 2) < 15) {
        red++;
      }
    }
    expect(red, greaterThan(20000));
    final screenshot = Platform.environment['QY_IMAGE_SCREENSHOT'];
    if (screenshot != null) {
      await tester.runAsync(() async {
        final png = await image!.toByteData(format: ui.ImageByteFormat.png);
        await File(screenshot).writeAsBytes(png!.buffer.asUint8List());
      });
    }
    image!.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有图片库时正文照常渲染（不挂图片绘制层）', (tester) async {
    await tester.pumpWidget(
      _host(
        NativeReaderView(
          chapters: [_chapter()],
          settings: const ReadingSettings(
            fontSize: 18,
            lineHeight: 1.7,
            paragraphSpacing: 0.4,
            preciseTypesetting: true,
          ),
          padding: const EdgeInsets.all(16),
          theme: ReadingTheme.paper,
          initialChapterIndex: 0,
          initialOffset: 0,
          onPosition: (_) {},
          onCenterTap: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(_imageRunHost(), findsNothing);
  });
}
