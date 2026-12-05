/// 精排图片排版单测：占位行预留、纯图片段落不缩进、分页把图片行当
/// 整行装箱、尺寸兜底与重排口径。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/data/parsers/epub/epub_image_ref.dart';
import 'package:qy_reader/data/parsers/epub/epub_parser.dart';
import 'package:qy_reader/features/reader/native/native_chapter_source.dart';
import 'package:qy_reader/features/reader/native/native_images.dart';
import 'package:qy_reader/features/reader/native/native_paginator.dart';
import 'package:qy_reader/features/reader/reader_settings.dart';

const String _img = kImagePlaceholder;

/// 假尺寸源：800×600 的图。
class _FakeDims implements ImageDimsSource {
  const _FakeDims();

  @override
  (int, int)? dimsOf(String src) => (800, 600);

  @override
  bool isBroken(String src) => false;
}

const _picRef = EpubImageRef(src: 'img/pic.jpg');

NativeChapter _chapterWithImage({bool imageOnly = false}) =>
    NativeChapter.fromBlocks(
      idx: 0,
      title: '第一章',
      href: 'c1.xhtml',
      blocks: <ParsedBlock>[
        ParsedBlock(text: '第一段，写满一整行的正文内容。$_img结尾。', images: const [_picRef]),
        if (!imageOnly)
          const ParsedBlock(text: '第二段普通正文，行数足够多一些以便换行。'),
        ParsedBlock(text: _img, images: const [_picRef]),
        const ParsedBlock(text: '图片后面的段落。'),
      ],
      fallbackText: '',
    );

ReaderTypeSpec _spec({required bool precise}) => ReaderTypeSpec.fromSettings(
  ReadingSettings(
    fontSize: 18,
    lineHeight: 1.5,
    bodyIndent: ParagraphIndent.two,
    paragraphSpacing: 0.5,
    preciseTypesetting: precise,
  ),
  ReadingTheme.paper,
);

ImageLayoutContext _ctx({double width = 320, double maxHeight = 500}) =>
    ImageLayoutContext(
      library: const _FakeDims(),
      contentWidth: width,
      maxHeight: maxHeight,
    );

void main() {

  test('行内图片真正占宽，不覆盖后续文字；缩放不会放大图片', () {
    const ref = EpubImageRef(src: 'inline.png', widthPx: 100, heightPx: 40);
    final chapter = NativeChapter.fromBlocks(idx: 0, title: 't', href: 't',
      blocks: const [ParsedBlock(text: '甲\uFFFC乙', images: [ref])], fallbackText: '');
    final layout = ChapterLayout.build(chapter: chapter,
      spec: _spec(precise: true), images: _ctx());
    final offset = layout.paragraphs.single.images.single.offset;
    for (final scale in [1.0, 1.5, 2.0]) {
      final painter = layout.measurePainter(0, layout.displayText.length,
        TextAlign.left, 320, scale);
      final image = painter.getBoxesForSelection(TextSelection(
        baseOffset: offset, extentOffset: offset + 1)).single;
      final after = painter.getBoxesForSelection(TextSelection(
        baseOffset: offset + 1, extentOffset: offset + 2)).single;
      expect(image.right - image.left, closeTo(100, 0.01));
      expect(image.bottom - image.top, closeTo(40, 0.01));
      expect(after.left, greaterThanOrEqualTo(image.right - 0.01));
      painter.dispose();
    }
  });

  test('图片前后保存和恢复坐标仍指向原文，而非占位符', () {
    final chapter = NativeChapter.fromBlocks(idx: 0, title: 't', href: 't',
      blocks: const [ParsedBlock(text: '甲。'),
        ParsedBlock(text: '\uFFFC', images: [_picRef]),
        ParsedBlock(text: '乙丙。')], fallbackText: '');
    final layout = ChapterLayout.build(chapter: chapter,
      spec: _spec(precise: true), images: _ctx());
    expect(chapter.text, '甲。\n乙丙。');
    for (var offset = 0; offset < chapter.text.length; offset++) {
      if (chapter.text[offset] == '\n') continue;
      final display = layout.displayOfChapter(offset);
      expect(layout.displayText[display], chapter.text[offset]);
      expect(layout.chapterOfDisplay(display), offset);
    }
  });

  test('精排排版给图片占位符预留显示行（宽高按原书/版心换算）', () {
    final layout = ChapterLayout.build(
      chapter: _chapterWithImage(),
      spec: _spec(precise: true),
      images: _ctx(),
    );

    // 章内三张图（一处行内 + 一处独占段）都有落点。
    final placements = [
      for (final p in layout.paragraphs) ...p.images,
    ];
    expect(placements, hasLength(2));
    // 800×600 的图按 320 版心缩到 320×240。
    for (final placement in placements) {
      expect(placement.width, closeTo(320, 0.01));
      expect(placement.height, closeTo(240, 0.01));
      expect(placement.ref?.src, 'img/pic.jpg');
    }
    // 独占段的图片标 standalone（渲染按段对齐摆位）。
    final standalonePlacement = placements.last;
    expect(standalonePlacement.standalone, isTrue);
  });

  test('占位符有独立的字号 1 × height=图高的样式段（测量=渲染同一份）', () {
    final layout = ChapterLayout.build(
      chapter: _chapterWithImage(),
      spec: _spec(precise: true),
      images: _ctx(),
    );
    final paragraph = layout.paragraphs.first;
    final segments = layout.segmentsOf(
      paragraph.displayStart,
      paragraph.displayEnd,
    );
    final imageSegment = segments.firstWhere(
      (s) => s.$3.fontSize == 1,
      orElse: () => throw StateError('没有图片占位段'),
    );
    expect(imageSegment.$3.height, closeTo(240, 0.01));
    expect(
      layout.displayText.substring(imageSegment.$1, imageSegment.$2),
      _img,
    );
  });

  test('非精排 / 无图库：占位符只留极小行位、不带引用（不画图）', () {
    final layout = ChapterLayout.build(
      chapter: _chapterWithImage(),
      spec: _spec(precise: false),
    );
    final placements = [
      for (final p in layout.paragraphs) ...p.images,
    ];
    expect(placements, hasLength(2));
    for (final placement in placements) {
      expect(placement.ref, isNull);
      expect(placement.height, lessThan(8));
    }
  });

  test('纯图片段落不首行缩进', () {
    final layout = ChapterLayout.build(
      chapter: _chapterWithImage(imageOnly: true),
      spec: _spec(precise: true),
      images: _ctx(),
    );
    final imageParagraph = layout.paragraphs.lastWhere(
      (p) => p.images.isNotEmpty && p.images.first.standalone,
    );
    expect(imageParagraph.indentStart, imageParagraph.displayStart);
  });

  test('图片落点落在所属段的显示区间内', () {
    final chapter = _chapterWithImage();
    final layout = ChapterLayout.build(
      chapter: chapter,
      spec: _spec(precise: true),
      images: _ctx(),
    );
    for (final paragraph in layout.paragraphs) {
      for (final image in paragraph.images) {
        expect(image.offset, greaterThanOrEqualTo(paragraph.displayStart));
        expect(image.offset, lessThan(paragraph.displayEnd));
      }
    }
  });

  test('行内小图不是 standalone，独占段的才是', () {
    final layout = ChapterLayout.build(
      chapter: _chapterWithImage(),
      spec: _spec(precise: true),
      images: _ctx(),
    );
    final placements = [
      for (final p in layout.paragraphs) ...p.images,
    ];
    expect(placements.first.standalone, isFalse); // 段中行内小图
    expect(placements.last.standalone, isTrue); // 独占一段的插图
  });

  test('比整页还高的图被压到一页以内（等比缩）', () {
    final layout = ChapterLayout.build(
      chapter: _chapterWithImage(),
      spec: _spec(precise: true),
      images: _ctx(maxHeight: 200),
    );
    for (final paragraph in layout.paragraphs) {
      for (final image in paragraph.images) {
        expect(image.height, lessThanOrEqualTo(200));
      }
    }
    // 800×600 压到高 200 后宽约 266.67（等比）。
    final first = layout.paragraphs.first.images.first;
    expect(first.height, closeTo(152, 0.01));
    expect(first.width, closeTo(152 * 800 / 600, 0.01));
  });

  test('非精排时正文文本不变（占位符仍在，只是不画图）', () {
    final layout = ChapterLayout.build(
      chapter: _chapterWithImage(),
      spec: _spec(precise: false),
    );
    expect(layout.displayText, contains(_img));
  });

  test('isImageOnlyText：只由占位符与空白组成的段', () {
    expect(isImageOnlyText(_img), isTrue);
    expect(isImageOnlyText('$_img $_img'), isTrue);
    expect(isImageOnlyText('$_img甲'), isFalse);
    expect(isImageOnlyText('普通段落'), isFalse);
    expect(isImageOnlyText(''), isFalse);
  });

  test('NativeChapter 的图片落点按占位符位置配对', () {
    final chapter = _chapterWithImage();
    expect(chapter.imageOffsets, hasLength(2));
    expect(chapter.imageRefs, hasLength(2));
    for (final offset in chapter.imageOffsets) {
      expect(chapter.layoutText.codeUnitAt(offset), 0xFFFC);
    }
    expect(chapter.imageOffsets.first, lessThan(chapter.imageOffsets.last));
    expect(chapter.images, hasLength(2));
    expect(chapter.images.first.ref.src, 'img/pic.jpg');
  });

  test('分页把图片行当整行装箱：放不下就整体挪到下一页', () {
    final chapter = _chapterWithImage();
    final layout = ChapterLayout.build(
      chapter: chapter,
      spec: _spec(precise: true),
      images: _ctx(),
    );
    final key = PaginationKey(
      chapterIdx: 0,
      width: 320,
      height: 300, // 图高 240 + 正文行：一页放不下太多
      textScale: 1,
      signature: _spec(precise: true).metricsSignature,
    );
    final paginator = NativePaginator();
    final pag = paginator.paginate(key: key, layout: layout);
    // 任何一页的实测高度都不超过版心高。
    for (var page = 0; page < pag.pageCount; page++) {
      final (start, end) = pag.rangeOf(page);
      final h = layout.renderedHeight(start, end, 320, 1);
      expect(h, lessThanOrEqualTo(300.01));
    }
    // 含图片的页高至少包括图高（图片不是被裁掉的零头）。
    var imagePageHeight = 0.0;
    for (var page = 0; page < pag.pageCount; page++) {
      final (start, end) = pag.rangeOf(page);
      final text = layout.displayText.substring(
        start,
        math.min(end, layout.displayText.length),
      );
      if (text.contains(_img)) {
        imagePageHeight = math.max(
          imagePageHeight,
          layout.renderedHeight(start, end, 320, 1),
        );
      }
    }
    expect(imagePageHeight, greaterThanOrEqualTo(240));
    expect(
      PaginationValidator.validate(
        pagination: pag,
        layout: layout,
        maxHeight: 300.01,
        width: 320,
        textScale: 1,
      ),
      isTrue,
    );
  });
}
