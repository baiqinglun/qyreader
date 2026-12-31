import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/data/parsers/epub/epub_block_style.dart';
import 'package:qy_reader/data/parsers/epub/epub_parser.dart';
import 'package:qy_reader/features/reader/native/native_chapter_source.dart';
import 'package:qy_reader/features/reader/native/native_paginator.dart';
import 'package:qy_reader/features/reader/native/native_reader_view.dart';
import 'package:qy_reader/features/reader/reader_settings.dart';

ChapterLayout layoutOf(List<ParsedBlock> blocks, {bool precise = true}) =>
    ChapterLayout.build(
      chapter: NativeChapter.fromBlocks(
        idx: 0,
        title: '',
        href: 'a',
        blocks: blocks,
        fallbackText: '',
      ),
      spec: ReaderTypeSpec.fromSettings(
        ReadingSettings(
          fontSize: 20,
          lineHeight: 1.5,
          bodyIndent: ParagraphIndent.none,
          preciseTypesetting: precise,
          paragraphSpacing: 0,
        ),
        ReadingTheme.paper,
      ),
    );

ChapterMeasurement measure(
  ChapterLayout layout,
  double width, [
  double scale = 1,
]) => NativePaginator().measurementFor(
  layout: layout,
  chapterIdx: 0,
  width: width,
  textScale: scale,
);

Pagination pack(
  ChapterLayout layout,
  double width,
  double height, [
  double scale = 1,
]) {
  final result = measure(
    layout,
    width,
    scale,
  ).packAllExact(layout, maxHeight: height, width: width, textScale: scale);
  final text = StringBuffer();
  for (var i = 0; i < result.pageCount; i++) {
    final (a, b) = result.rangeOf(i);
    expect(b, greaterThan(a));
    expect(
      result.heightOf(i),
      closeTo(layout.renderedHeight(a, b, width, scale), 0.01),
    );
    expect(result.heightOf(i), lessThanOrEqualTo(height + 0.01));
    text.write(layout.displayText.substring(a, b));
  }
  expect(text.toString(), layout.displayText);
  return result;
}

void main() {
  testWidgets('短行与段末不撑满，按实际字框点击划线（未开启长按选字）', (tester) async {
    const text = '开头 FlutterReader 结尾';
    final l = layoutOf(const [ParsedBlock(text: text)]);
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 270,
            height: 400,
            child: NativeReaderView(
              chapters: [l.chapter],
              settings: const ReadingSettings(
                preciseTypesetting: true,
                fontSize: 20,
                bodyIndent: ParagraphIndent.none,
              ),
              theme: ReadingTheme.paper,
              padding: EdgeInsets.zero,
              initialChapterIndex: 0,
              initialOffset: 0,
              onPosition: (_) {},
              onCenterTap: () {},
              marks: const [
                NativeMark(
                  id: 'short',
                  chapterIndex: 0,
                  start: 1,
                  end: 2,
                  color: Colors.red,
                  underline: true,
                ),
              ],
              onMarkTap: (_) => tapped = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final runs = tester.renderObjectList<RenderParagraph>(
      find.byType(RichText),
    );
    for (final word in ['开头', '结尾']) {
      final run = runs.firstWhere((p) => p.text.toPlainText().contains(word));
      final i = run.text.toPlainText().indexOf(word);
      final box = run
          .getBoxesForSelection(
            TextSelection(baseOffset: i + 1, extentOffset: i + 2),
          )
          .first
          .toRect();
      expect(box.right, closeTo(40, 0.1));
      if (word == '开头') await tester.tapAt(run.localToGlobal(box.center));
    }
    expect(tapped, isTrue);
  });

  test('缓存复用同一版式，切换精排、宽度或缩放重新测量', () {
    final l = layoutOf(const [ParsedBlock(text: '他说：“《春天》。”她笑了。')]);
    final paginator = NativePaginator();
    ChapterMeasurement get(ChapterLayout layout, double w, double scale) =>
        paginator.measurementFor(
          layout: layout,
          chapterIdx: 0,
          width: w,
          textScale: scale,
        );
    final m = get(l, 160, 1);
    final normal = ChapterLayout.build(
      chapter: l.chapter,
      spec: ReaderTypeSpec.fromSettings(
        const ReadingSettings(
          fontSize: 20,
          lineHeight: 1.5,
          bodyIndent: ParagraphIndent.none,
          paragraphSpacing: 0,
        ),
        ReadingTheme.paper,
      ),
    );
    expect(get(l, 160, 1), same(m));
    expect(get(normal, 160, 1), isNot(same(m)));
    expect(get(l, 170, 1), isNot(same(m)));
    expect(get(l, 160, 1.2), isNot(same(m)));
  });

  test('相邻标点挤压与切片一致，保留原文、居中诗行和普通模式', () {
    const text = '他说：“《春天》。”她笑了。';
    for (final precise in [true, false]) {
      final l = layoutOf(const [
        ParsedBlock(text: text),
        ParsedBlock(
          text: text,
          style: EpubBlockStyle(textAlign: EpubTextAlign.center),
        ),
      ], precise: precise);
      final p = l.paragraphs.first;
      final painter = l.measurePainter(0, text.length, p.align, 1000, 1);
      expect(painter.width, closeTo(precise ? 271 : 280, 0.1));
      painter.dispose();
      expect(l.segmentsOf(2, 3).single.$3.letterSpacing, precise ? -3 : 0);
      final poem = l.paragraphs.last;
      expect(
        l
            .segmentsOf(poem.displayStart, poem.displayEnd)
            .single
            .$3
            .letterSpacing,
        0,
      );
      for (var i = 0; i < text.length; i++) {
        expect(l.chapterOfDisplay(l.displayOfChapter(i)), i);
      }
    }
  });

  test('短中文行在长词前自然收尾，英文与数字整组换行，超宽回退', () {
    final l = layoutOf(const [ParsedBlock(text: '开头 FlutterReader 结束。')]);
    expect(measure(l, 270).ensure(l, 0).forcedBreaks, contains(3));
    final d = layoutOf(const [ParsedBlock(text: '版本 QY-2026.12 更新到 35.5% 了。')]);
    final starts = measure(d, 161).ensure(d, 0).lineStarts;
    expect(starts.where((i) => i > 6 && i < 13), isEmpty);
    final narrow = layoutOf([
      ParsedBlock(text: '𠮷中……——“你好！”e\u0301①QY-2026.12' * 16),
    ]);
    final pages = pack(narrow, 73, 100, 1.5);
    var at = 0;
    final boundaries = {0};
    for (final c in narrow.displayText.characters) {
      boundaries.add(at += c.length);
    }
    expect(pages.starts, everyElement(isIn(boundaries)));
  });

  test('四行正文分为两行加两行，单行屏幕保持前进', () {
    const blocks = [ParsedBlock(text: '甲乙丙丁戊己庚辛壬癸天地玄黄宇宙洪荒日月')];
    expect(pack(layoutOf(blocks, precise: false), 100, 90).starts, [0, 15]);
    expect(pack(layoutOf(blocks), 100, 90).starts, [0, 10]);
    expect(pack(layoutOf(blocks), 100, 30).starts, [0, 5, 10, 15]);
  });

  test('页末单行段首或标题随下页正文，按真实行高和段距判断', () {
    const style = EpubBlockStyle(
      fontSize: 20,
      lineHeight: 1.5,
      marginTop: 0,
      marginBottom: 0,
    );
    for (final heading in [true, false]) {
      final l = layoutOf([
        const ParsedBlock(text: '甲乙丙丁戊己庚辛壬癸', style: style),
        if (heading) const ParsedBlock(text: '标题', level: 1, style: style),
        const ParsedBlock(text: '天地玄黄宇宙洪荒', style: style),
      ]);
      expect(pack(l, 101, 90).starts, [0, l.paragraphs[1].indentStart]);
    }
  });

  test('重复段落平移断点，隔离字号、缩进和宽度，淘汰后按原样重测', () {
    const text = '开头 FlutterReader 结束。';
    const repeat = ParsedBlock(text: text);
    final l = layoutOf([
      repeat,
      repeat,
      const ParsedBlock(text: text, style: EpubBlockStyle(fontSize: 10)),
      const ParsedBlock(text: text, style: EpubBlockStyle(indentPx: 40)),
      for (var i = 0; i < 40; i++) ParsedBlock(text: '他回答：“第$i段。”'),
      repeat,
    ]);
    final m = measure(l, 270);
    for (var i = 0; i < l.paragraphs.length; i++) {
      final plan = m.ensure(l, i);
      if (i == 0 || i == 1 || i == l.paragraphs.length - 1) {
        expect(plan.forcedBreaks, [l.paragraphs[i].displayStart + 3]);
      }
      if (i == 2) expect(plan.lineStarts, [0]);
      if (i == 3) expect(plan.lineStarts.first, 0);
    }
    expect(measure(l, 600).ensure(l, 0).lineStarts, [0]);
    final pages = pack(l, 270, 120);
    final task = PaginationTask(
      paginator: NativePaginator(),
      layout: l,
      key: const PaginationKey(
        chapterIdx: 0,
        width: 270,
        height: 120,
        textScale: 1,
        signature: 0,
      ),
      measurement: m,
    );
    for (var i = 0; i < 500 && !task.done; i++) {
      task.advance(const Duration(milliseconds: 4));
    }
    expect(task.usedSafeFallback, isFalse);
    expect(task.result!.starts, pages.starts);
    expect(task.result!.pageHeights, pages.pageHeights);
  });

  test('外部页表即使声明高度合规也要独立测量', () {
    final l = layoutOf(const [ParsedBlock(text: '开头 FlutterReader 结束。')]);
    expect(
      PaginationValidator.validate(
        pagination: Pagination(
          starts: const [0],
          textLength: l.displayText.length,
          pageHeights: const [1],
        ),
        layout: l,
        maxHeight: 30,
        width: 270,
        textScale: 1,
      ),
      isFalse,
    );
  });
}
