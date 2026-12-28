import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/features/reader/native/native_chapter_source.dart';
import 'package:qy_reader/features/reader/native/native_paginator.dart';
import 'package:qy_reader/features/reader/native/native_reader_view.dart';
import 'package:qy_reader/features/reader/reader_settings.dart';

NativeChapter chapter(String text) => NativeChapter.fromCompact(
  idx: 0,
  title: '标题',
  href: 'a.xhtml',
  text: text,
  paragraphStarts: [0],
  paragraphLevels: [0],
  paragraphCentered: [false],
);

const settings = ReadingSettings(
  fontSize: 24,
  lineHeight: 1.5,
  bodyIndent: ParagraphIndent.none,
);

void checkBoundary(String text, int pos) {
  if (pos <= 0 || pos >= text.length) return;
  final reason = '${text.substring(0, pos)}|${text.substring(pos)}';
  expect('，。！？、；：”’）】》」』,.!?'.contains(text[pos]), isFalse, reason: reason);
  expect('“‘（【《「『'.contains(text[pos - 1]), isFalse, reason: reason);
  expect(
    ['……', '——', '⋯⋯'].contains(text.substring(pos - 1, pos + 1)),
    isFalse,
    reason: reason,
  );
}

void main() {
  test('逐行及跨页禁则、混排、精排与脚注标记的原文坐标', () {
    const text =
        '甲乙丙丁戊\u200b，甲乙丙丁——甲乙丙丁……甲乙丙丁⋯⋯甲乙丙丁戊，己庚。她说：“你好！”《三国》【甲】（乙）「书」……今天——明天⋯⋯结束。Flutter 3.8 与中英混排①。';
    var corrections = 0;
    for (final precise in [false, true]) {
      for (final columns in [5, 6, 7, 9, 11]) {
        final layout = ChapterLayout.build(
          chapter: chapter(text),
          spec: ReaderTypeSpec.fromSettings(
            settings.copyWith(
              preciseTypesetting: precise,
              bodyJustify: !precise,
            ),
            ReadingTheme.paper,
          ),
        );
        final key = PaginationKey(
          chapterIdx: 0,
          width: columns * 24.0 + 1,
          height: 73,
          textScale: 1,
          signature: 0,
        );
        final paginator = NativePaginator();
        final plan = paginator
            .measurementFor(
              layout: layout,
              chapterIdx: 0,
              width: key.width,
              textScale: 1,
            )
            .ensure(layout, 0);
        corrections += plan.forcedBreaks.length;
        if (columns == 5) {
          expect(plan.forcedBreaks.first, 4);
        }
        for (final pos in plan.lineStarts) {
          checkBoundary(text, pos);
        }
        for (final pag in [
          paginator.paginate(key: key, layout: layout),
          NativePaginator.computeSafe(key: key, layout: layout),
        ]) {
          expect(
            PaginationValidator.validate(
              pagination: pag,
              layout: layout,
              maxHeight: key.height,
              width: key.width,
              textScale: 1,
            ),
            isTrue,
          );
          final parts = <String>[];
          for (var i = 0; i < pag.pageCount; i++) {
            final (start, end) = pag.rangeOf(i);
            checkBoundary(text, start);
            parts.add(layout.displayText.substring(start, end));
          }
          expect(parts.join(), text);
        }
        for (var i = 0; i < text.length; i++) {
          expect(layout.chapterOfDisplay(layout.displayOfChapter(i)), i);
        }
      }
    }
    expect(corrections, greaterThan(0));
  });

  test('长段中的零宽空格不使闭标点落在行首，分帧与同步分页一致', () {
    final text = '甲乙丙丁戊\u200b，${'甲乙丙丁戊己庚辛壬癸。' * 55}';
    final layout = ChapterLayout.build(
      chapter: chapter(text),
      spec: ReaderTypeSpec.fromSettings(settings, ReadingTheme.paper),
    );
    const key = PaginationKey(
      chapterIdx: 0,
      width: 121,
      height: 145,
      textScale: 1,
      signature: 0,
    );
    final paginator = NativePaginator();
    final task = PaginationTask(
      paginator: paginator,
      layout: layout,
      key: key,
      measurement: paginator.measurementFor(
        layout: layout,
        chapterIdx: 0,
        width: key.width,
        textScale: 1,
      ),
    );
    for (var i = 0; i < 1000 && !task.done; i++) {
      task.advance(const Duration(milliseconds: 2));
    }
    expect(task.done, isTrue);
    expect(task.usedSafeFallback, isFalse);
    expect(
      task.result!.starts,
      paginator.paginate(key: key, layout: layout).starts,
    );
    for (final pos in task.measurement.ensure(layout, 0).lineStarts) {
      checkBoundary(text, pos);
    }
  });

  test('极窄版心和超长标点串保证前进，保留完整字素', () {
    final text = '𠮷中……——“你好！”e\u0301①' * 28;
    final layout = ChapterLayout.build(
      chapter: chapter(text),
      spec: ReaderTypeSpec.fromSettings(settings, ReadingTheme.paper),
    );
    const key = PaginationKey(
      chapterIdx: 0,
      width: 73,
      height: 110,
      textScale: 1.5,
      signature: 0,
    );
    final pagination = NativePaginator().paginate(key: key, layout: layout);
    final offsets = <int>{0};
    var offset = 0;
    for (final ch in text.characters) {
      offset += ch.length;
      offsets.add(offset);
    }
    expect(pagination.starts, everyElement(isIn(offsets)));
    expect(
      PaginationValidator.validate(
        pagination: pagination,
        layout: layout,
        maxHeight: key.height,
        width: key.width,
        textScale: key.textScale,
      ),
      isTrue,
    );
  });

  testWidgets('所有翻页模式单双页均显示完整原文', (tester) async {
    const text = '甲乙丙丁戊\u200b，甲乙丙丁——戊己……庚辛「读书」你好，世界！①';
    for (final mode in PageTurnMode.values) {
      for (final spread in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: spread ? 262 : 121,
                height: 560,
                child: NativeReaderView(
                  marks: const [
                    NativeMark(
                      id: 'test',
                      chapterIndex: 0,
                      start: 3,
                      end: 9,
                      color: Colors.red,
                      underline: true,
                    ),
                  ],
                  key: UniqueKey(),
                  chapters: [chapter(text)],
                  settings: settings.copyWith(
                    pageTurnMode: mode,
                    doublePage: spread,
                  ),
                  theme: ReadingTheme.paper,
                  padding: EdgeInsets.zero,
                  initialChapterIndex: 0,
                  initialOffset: 0,
                  onPosition: (_) {},
                  onCenterTap: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final parts = <String>[];
        for (final paragraph in tester.renderObjectList<RenderParagraph>(
          find.byType(RichText),
        )) {
          final part = paragraph.text.toPlainText();
          if (part.isEmpty || !text.contains(part)) continue;
          final start = parts.join().length;
          parts.add(part);
          double? top;
          for (var i = 0; i < part.length; i++) {
            final boxes = paragraph.getBoxesForSelection(
              TextSelection(baseOffset: i, extentOffset: i + 1),
            );
            if (boxes.isEmpty || part[i] == '\u200b') continue;
            final box = boxes.first;
            if (top != box.top) checkBoundary(text, start + i);
            expect(box.right, lessThanOrEqualTo(paragraph.size.width + 0.1));
            top = box.top;
          }
        }
        expect(parts.first, '甲乙丙丁');
        expect(parts.join(), text);
      }
    }
  });
}
