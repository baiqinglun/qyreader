import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/features/reader/native/native_chapter_source.dart';
import 'package:qy_reader/features/reader/native/native_reader_view.dart';
import 'package:qy_reader/features/reader/reader_settings.dart';
import 'package:qy_reader/features/reader/widgets/toc_drawer.dart';

final _chapters = List.generate(
  1000,
  (i) => BookChapter(
    idx: i,
    title: '章节 $i',
    href: 'part${i ~/ 4}.xhtml',
    level: i % 3,
  ),
);

Widget _drawer({
  required int? index,
  String? href,
  bool open = true,
  List<BookChapter>? chapters,
  ValueChanged<BookChapter>? onChapter,
  ReadingTheme theme = ReadingTheme.paper,
}) => TocDrawer(
  open: open,
  theme: theme,
  chapters: chapters ?? _chapters,
  currentChapterIndex: index,
  currentHref: href,
  bookmarks: const [],
  annotations: const [],
  onDismiss: () {},
  onChapter: onChapter ?? (_) {},
  onGotoLocator: (_) {},
  onGotoAnnotation: (_) {},
  onDeleteBookmark: (_) {},
  onDeleteAnnotation: (_) {},
  onEditNote: (_) {},
  onExport: () {},
);

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SizedBox.expand(child: child)),
);
final _list = find.byKey(const ValueKey('toc-chapters'));
Finder _row(int i) => find.byKey(ValueKey('toc-chapter-$i'));

void _expectCurrent(WidgetTester tester, int index, {bool centered = true}) {
  final row = _row(index);
  expect(row.hitTestable(), findsOneWidget);
  expect(tester.widget<Semantics>(row).properties.selected, isTrue);
  final selected = find.descendant(
    of: _list,
    matching: find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.selected == true,
    ),
  );
  expect(selected, findsOneWidget);
  if (centered) {
    expect(tester.getCenter(row).dy, closeTo(tester.getCenter(_list).dy, 1));
  }
}

void main() {
  testWidgets('长目录首帧定位当前章，共用同一文件的相邻标题不高亮，点击按章跳转', (tester) async {
    BookChapter? tapped;
    await tester.pumpWidget(
      _host(
        _drawer(
          index: 807,
          href: 'part201.xhtml',
          onChapter: (chapter) => tapped = chapter,
        ),
      ),
    );
    _expectCurrent(tester, 807);
    expect(
      tester.widget<Text>(find.text('章节 807')).style!.color,
      ReadingTheme.paper.accent,
    );
    expect(
      tester.widget<Text>(find.text('章节 806')).style!.color,
      ReadingTheme.paper.chromeForeground,
    );
    expect(find.text('章节 0'), findsNothing);
    expect(tapped, isNull);
    await tester.tap(_row(806));
    expect(tapped, _chapters[806]);
  });

  testWidgets('手动滚动不会被普通重建拉回，关闭重开后重新定位', (tester) async {
    await tester.pumpWidget(_host(_drawer(index: 615)));
    await tester.pumpAndSettle();
    _expectCurrent(tester, 615);
    await tester.drag(_list, const Offset(0, -180));
    await tester.pumpAndSettle();
    final pixels = tester.widget<ListView>(_list).controller!.offset;
    await tester.pumpWidget(_host(_drawer(index: 615)));
    expect(tester.widget<ListView>(_list).controller!.offset, pixels);
    await tester.pumpWidget(_host(_drawer(index: 615, open: false)));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_host(_drawer(index: 615)));
    await tester.pumpAndSettle();
    _expectCurrent(tester, 615);
    await tester.pumpWidget(_host(_drawer(index: 900)));
    await tester.pumpAndSettle();
    _expectCurrent(tester, 900);
  });

  testWidgets('首尾边界、短目录、空目录和旧版路径回退', (tester) async {
    for (final i in [0, 999]) {
      await tester.pumpWidget(_host(_drawer(index: i)));
      await tester.pumpAndSettle();
      _expectCurrent(tester, i, centered: false);
      final list = tester.getRect(_list);
      final row = tester.getRect(_row(i));
      expect(row.top, greaterThanOrEqualTo(list.top));
      expect(row.bottom, lessThanOrEqualTo(list.bottom));
    }
    await tester.pumpWidget(_host(_drawer(index: 3, href: 'part75.xhtml')));
    await tester.pumpAndSettle();
    _expectCurrent(tester, 300);
    await tester.pumpWidget(
      _host(_drawer(index: 1, chapters: _chapters.take(2).toList())),
    );
    _expectCurrent(tester, 1, centered: false);
    await tester.pumpWidget(_host(_drawer(index: null, chapters: const [])));
    expect(find.text('本书没有目录信息'), findsOneWidget);
  });

  test('目录抽屉宽度在手机与宽屏间合理收敛', () {
    expect(tocDrawerWidth(360), closeTo(295.2, 0.1));
    expect(tocDrawerWidth(800), closeTo(336.0, 0.1));
    expect(tocDrawerWidth(1440), 380.0);
  });

  testWidgets('书签空态文案指向顶栏书签图标', (tester) async {
    await tester.pumpWidget(_host(_drawer(index: 0)));
    await tester.tap(find.text('书签'));
    await tester.pumpAndSettle();
    expect(find.text('点顶栏书签图标标记本页'), findsOneWidget);
  });

  testWidgets('目录支持搜索过滤、正倒序切换与一键定位当前章', (tester) async {
    await tester.pumpWidget(_host(_drawer(index: 807)));
    await tester.pumpAndSettle();
    _expectCurrent(tester, 807);

    // 搜索过滤
    await tester.enterText(
      find.byKey(const ValueKey('toc-search-input')),
      '章节 123',
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: _list, matching: find.text('章节 123')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _list, matching: find.text('章节 807')),
      findsNothing,
    );

    // 一键定位清空过滤并回到当前章
    await tester.tap(find.byKey(const ValueKey('toc-locate-current')));
    await tester.pumpAndSettle();
    _expectCurrent(tester, 807);

    // 倒序切换后依然可定位到当前章
    await tester.tap(find.byKey(const ValueKey('toc-sort-toggle')));
    await tester.pumpAndSettle();
    _expectCurrent(tester, 807);
  });

  testWidgets('宽屏下可固定目录为左侧常驻栏', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var toggled = 0;
    await tester.pumpWidget(
      _host(
        TocDrawer(
          open: false,
          pinned: true,
          onTogglePin: () => toggled++,
          theme: ReadingTheme.paper,
          chapters: _chapters,
          currentChapterIndex: 10,
          currentHref: 'part2.xhtml',
          bookmarks: const [],
          annotations: const [],
          onDismiss: () {},
          onChapter: (_) {},
          onGotoLocator: (_) {},
          onGotoAnnotation: (_) {},
          onDeleteBookmark: (_) {},
          onDeleteAnnotation: (_) {},
          onEditNote: (_) {},
          onExport: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('toc-docked')), findsOneWidget);
    expect(find.byKey(const ValueKey('toc-pin-toggle')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('toc-pin-toggle')));
    expect(toggled, 1);
  });

  testWidgets('窄屏夜间模式放大字号后仍居中，只高亮当前标题', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(1.6),
          ),
          child: _drawer(index: 510, theme: ReadingTheme.night),
        ),
      ),
    );
    await tester.pumpAndSettle();
    _expectCurrent(tester, 510);
    expect(
      tester.widget<Text>(find.text('章节 510')).style!.color,
      ReadingTheme.night.accent,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('原生阅读跨章后打开目录，跳过空章节也能定位到共享路径下的正确标题', (tester) async {
    final native = [
      for (var i = 0; i < 3; i++)
        NativeChapter.fromCompact(
          idx: i,
          tocIndex: i + 1,
          title: '章节 ${i + 1}',
          href: 'part0.xhtml',
          text: '章节正文',
          paragraphStarts: const [],
          paragraphLevels: const [],
          paragraphCentered: const [],
        ),
    ];
    final key = GlobalKey<NativeReaderViewState>();
    final reader = NativeReaderView(
      key: key,
      chapters: native,
      settings: const ReadingSettings(),
      theme: ReadingTheme.paper,
      padding: const EdgeInsets.all(16),
      initialChapterIndex: 0,
      initialOffset: 0,
      onPosition: (_) {},
      onCenterTap: () {},
    );
    Widget build(bool open) {
      final chapter = native[key.currentState?.currentChapter ?? 0];
      return _host(
        Stack(
          fit: StackFit.expand,
          children: [
            reader,
            _drawer(
              index: chapter.tocIndex,
              href: chapter.href,
              open: open,
              onChapter: (entry) => key.currentState!.jumpToChapter(
                nativeChapterForToc(native, entry)!.idx,
              ),
            ),
          ],
        ),
      );
    }

    await tester.pumpWidget(build(false));
    await tester.pumpAndSettle();
    key.currentState!.nextPage();
    await tester.pumpAndSettle();
    await tester.pumpWidget(build(true));
    await tester.pumpAndSettle();
    _expectCurrent(tester, 2, centered: false);
    await tester.tap(_row(3));
    await tester.pumpAndSettle();
    expect(key.currentState!.currentChapter, 2);
  });
}
