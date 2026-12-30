import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/data/parsers/epub/epub_parser.dart';
import 'package:qy_reader/features/reader/native/native_chapter_source.dart';
import 'package:qy_reader/features/reader/native/native_reader_view.dart';
import 'package:qy_reader/features/reader/reader_settings.dart';
import 'package:qy_reader/features/reader/widgets/footnote_bubble.dart';

void main() {
  for (final cross in [false, true]) {
    testWidgets('${cross ? "跨章" : "同章"}跳转、返回中间页与留在此处', (tester) async {
      tester.view.physicalSize = const Size(360, 560);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey<NativeReaderViewState>();
      final text = '${"甲乙丙丁" * 180}①${"戊己庚辛" * 200}注释内容';
      final ref = text.indexOf('①');
      final target = text.indexOf('注释内容');
      final chapters = [
        NativeChapter.fromCompact(
          idx: 0,
          tocIndex: 2,
          title: '正文',
          href: 'a',
          text: text,
          paragraphStarts: [0],
          paragraphLevels: [0],
          paragraphCentered: [false],
          footnotes: [
            EpubFootnote(ref, ref + 1, cross ? 4 : 2, target, '注释内容'),
          ],
        ),
        if (cross)
          NativeChapter.fromCompact(
            idx: 1,
            tocIndex: 4,
            title: '尾注',
            href: 'b',
            text: text,
            paragraphStarts: [0],
            paragraphLevels: [0],
            paragraphCentered: [false],
          ),
      ];
      final events = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NativeReaderView(
              key: key,
              chapters: chapters,
              settings: const ReadingSettings(
                bodyIndent: ParagraphIndent.none,
                fontSize: 18,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              theme: ReadingTheme.night,
              initialChapterIndex: 0,
              initialOffset: ref,
              onPosition: (_) {},
              onCenterTap: () {},
              onSelection: (_) {},
              onFootnoteHold: () => events.add('hold'),
              onFootnoteEnd: (stay) => events.add('$stay'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final state = key.currentState!;
      final origin = state.currentPageOffset;
      expect(origin, greaterThan(0));
      Future<void> open() async {
        final paragraph = tester
            .renderObjectList<RenderParagraph>(find.byType(RichText))
            .firstWhere((p) => p.text.toPlainText().contains('①'));
        final i = paragraph.text.toPlainText().indexOf('①');
        final rect = paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: i, extentOffset: i + 1),
            )
            .first
            .toRect();
        await tester.tapAt(paragraph.localToGlobal(rect.center));
        await tester.pumpAndSettle();
        expect(find.text('跳转'), findsOneWidget);
        expect(state.currentPageOffset, origin);
      }

      await open();
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(events, isEmpty);
      for (final stay in [false, true]) {
        await open();
        await tester.tap(find.text('跳转'));
        await tester.pumpAndSettle();
        expect(state.isOffsetVisible(cross ? 1 : 0, target), isTrue);
        expect(find.text('返回'), findsOneWidget);
        expect(find.text('留在此处'), findsOneWidget);
        final landed = state.currentPageOffset;
        await tester.tap(find.text(stay ? '留在此处' : '返回'));
        await tester.pumpAndSettle();
        expect(find.text('返回'), findsNothing);
        expect(find.text('留在此处'), findsNothing);
        expect(state.currentChapter, stay && cross ? 1 : 0);
        expect(state.currentPageOffset, stay ? landed : origin);
      }
      expect(events, ['hold', 'false', 'hold', 'true']);
    });
  }

  testWidgets('四角长注保持在安全区内，正文可滚动且跳转固定', (tester) async {
    tester.view.physicalSize = const Size(320, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            ctx = context;
            return const Scaffold();
          },
        ),
      ),
    );
    for (final point in const [
      Offset(0, 0),
      Offset(320, 0),
      Offset(0, 360),
      Offset(320, 360),
    ]) {
      final result = showFootnoteBubble(
        ctx,
        point,
        '很长的脚注。' * 100,
        ReadingTheme.night,
      );
      await tester.pumpAndSettle();
      final bubble = find.byKey(const ValueKey('footnote-bubble'));
      final rect = tester.getRect(bubble);
      expect(rect.left, greaterThanOrEqualTo(10));
      expect(rect.right, lessThanOrEqualTo(310));
      expect(rect.top, greaterThanOrEqualTo(10));
      expect(rect.bottom, lessThanOrEqualTo(350));
      expect(
        tester.widget<Material>(bubble).color,
        ReadingTheme.night.chromeSurface,
      );
      final button = tester.getCenter(find.text('跳转'));
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -80),
      );
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
        greaterThan(0),
      );
      expect(tester.getCenter(find.text('跳转')), button);
      await tester.tap(find.text('跳转'));
      await tester.pumpAndSettle();
      expect(await result, isTrue);
    }
  });
}
