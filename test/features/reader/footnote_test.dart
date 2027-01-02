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
  for (final (cross, precise) in [(false, false), (true, false), (true, true)]) {
    testWidgets('${cross ? "跨章" : "同章"}跳转、返回中间页与留在此处（精排 $precise）', (tester) async {
      tester.view.physicalSize = const Size(360, 560);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey<NativeReaderViewState>();
      final prefix = precise ? '他说：“《春天》。”她笑了。开头 FlutterReader ' : '';
      final text = '${"甲乙丙丁" * 180}$prefix①${"戊己庚辛" * 200}注释内容';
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
              settings: ReadingSettings(
                preciseTypesetting: precise,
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
        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .pixels,
        greaterThan(0),
      );
      expect(tester.getCenter(find.text('跳转')), button);
      await tester.tap(find.text('跳转'));
      await tester.pumpAndSettle();
      expect(await result, isTrue);
    }
  });

  test('脚注热区扩大至最小 32x32，且相邻脚注按最近距离命中不吞掉第二个', () {
    const fn1 = NativeMark(
      id: 'footnote-0-1',
      chapterIndex: 0,
      start: 1,
      end: 2,
      color: Colors.blue,
      underline: true,
    );
    const fn2 = NativeMark(
      id: 'footnote-0-2',
      chapterIndex: 0,
      start: 2,
      end: 3,
      color: Colors.blue,
      underline: true,
    );
    const rect1 = Rect.fromLTWH(100, 100, 10, 12); // center (105, 106)
    const rect2 = Rect.fromLTWH(112, 100, 10, 12); // center (117, 106)
    final candidates = [
      (mark: fn1, rect: rect1, isFootnote: true),
      (mark: fn2, rect: rect2, isFootnote: true),
    ];

    // 偏离单个脚注字框 10px 仍可命中（原 inflate(2) 会漏判）
    expect(
      pickInteractiveMarkHit(const Offset(105, 91), [candidates.first]),
      same(fn1),
    );
    // 相邻两脚注热区重叠时，点靠近第二个应命中 fn2 而不是首个 fn1
    expect(
      pickInteractiveMarkHit(const Offset(115, 106), candidates),
      same(fn2),
    );
    expect(
      pickInteractiveMarkHit(const Offset(104, 106), candidates),
      same(fn1),
    );
    // 明显超出最小热区外不误命中
    expect(
      pickInteractiveMarkHit(const Offset(105, 50), [candidates.first]),
      isNull,
    );
  });

  testWidgets('脚注气泡支持可选复制、复制按钮与锚点尖角', (tester) async {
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
    final result = showFootnoteBubble(
      ctx,
      const Offset(180, 420),
      '这是一段可复制的注释',
      ReadingTheme.paper,
    );
    await tester.pumpAndSettle();

    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.byKey(const ValueKey('footnote-bubble-pointer')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('footnote-copy')));
    await tester.pump();
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(await result, isFalse);
  });
}
