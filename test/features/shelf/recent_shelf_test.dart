/// 竖排书架组件单测：布局不溢出 + 交互回调。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/transitions/book_open_transition.dart';
import 'package:qy_reader/core/widgets/pressable_scale.dart';
import 'package:qy_reader/features/shelf/shelf_controller.dart';
import 'package:qy_reader/features/shelf/shelf_prefs.dart';
import 'package:qy_reader/features/shelf/widgets/book_spine.dart';
import 'package:qy_reader/features/shelf/widgets/shelf_flow.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/features/shelf/widgets/recent_shelf.dart';

Book _book(String id, String title) => Book(
  id: id,
  title: title,
  format: BookFormat.epub,
  filePath: '/tmp/$id.epub',
  fileSha256: id,
  fileSize: 1,
  addedAt: 0,
  updatedAt: 0,
  lastOpenedAt: 1,
  hlc: '0000000000000-00000-aaaaaaaa',
  deviceId: 'aaaaaaaa',
);

ShelfItem _item(String id, String title) =>
    ShelfItem(book: _book(id, title), percent: 0.35);

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SafeArea(child: child)),
);

void main() {
  testWidgets('同名书按字数区分厚度，最近在读预估宽度与实际布局一致', (tester) async {
    final items = [
      for (final words in [0, 30000, 120000, 260000, 500000])
        ShelfItem(
          book: _book('$words', '选集').copyWith(wordCount: words),
          percent: .1,
        ),
    ];
    await tester.pumpWidget(
      _host(
        Row(
          children: [
            for (final recent in [false, true])
              for (final item in items)
                BookSpine(
                  book: item.book,
                  recent: recent,
                  onTap: () {},
                  onLongPress: () {},
                ),
          ],
        ),
      ),
    );
    final spines = find.byType(BookSpine);
    double width(int i) => tester.getSize(spines.at(i)).width;
    expect([for (var i = 1; i < items.length; i++) width(i)], [22, 26, 30, 34]);
    for (var i = 0; i < items.length; i++) {
      expect(width(i + items.length), recentShelfSpineWidth(items[i]));
    }
  });

  testWidgets('整排厚书不溢出，隐藏书名时保留读屏与多选', (tester) async {
    final cells = [
      for (var i = 0; i < 10; i++)
        ShelfBookCell(
          ShelfItem(
            book: _book('$i', '长篇第$i卷').copyWith(wordCount: 500000),
            percent: .1,
          ),
        ),
    ];
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 334,
          child: CustomScrollView(
            slivers: [
              ShelfFlow(
                cells: cells,
                mode: ShelfViewMode.spine,
                columns: 3,
                showSpineTitle: false,
                selectionMode: true,
                selectedBookIds: const {'0'},
                onOpenBook: (_) {},
                onManageBook: (_) {},
                onOpenCategory: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(SpineTitle), findsNothing);
    expect(find.bySemanticsLabel('长篇第0卷'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
    final spines = find.byType(PressableScale);
    for (var i = 1; i < 9; i++) {
      expect(
        tester.getTopRight(spines.at(i - 1)).dx,
        lessThan(tester.getTopLeft(spines.at(i)).dx),
      );
    }
    expect(
      tester.getTopLeft(spines.at(9)).dy,
      greaterThan(tester.getBottomLeft(spines.first).dy),
    );
  });

  testWidgets('两个入口共用封面解码，缺图和损坏图片保留书名与渐变', (tester) async {
    const path = 'android/app/src/main/res/mipmap-mdpi/ic_launcher.png';
    final book = _book('a', '封面').copyWith(coverPath: path);
    final provider = ResizeImage(FileImage(File(path)), height: 360);
    await tester.pumpWidget(_host(const SizedBox()));
    await tester.runAsync(() async {
      await precacheImage(provider, tester.element(find.byType(Scaffold)));
    });
    await tester.pumpWidget(
      _host(
        Row(
          children: [
            for (final recent in [true, false])
              BookSpine(
                book: book,
                recent: recent,
                onTap: () {},
                onLongPress: () {},
              ),
            BookSpine(book: _book('b', '无图'), onTap: () {}, onLongPress: () {}),
            BookSpine(
              book: _book('c', '坏图').copyWith(coverPath: 'pubspec.yaml'),
              onTap: () {},
              onLongPress: () {},
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    for (final image in tester.widgetList<Image>(find.byType(Image)).take(2)) {
      final resized = image.image as ResizeImage;
      expect(resized.imageProvider, provider.imageProvider);
      expect(resized.height, 360);
      expect(image.fit, BoxFit.cover);
    }
    expect(
      tester
          .widgetList<RawImage>(find.byType(RawImage))
          .where((image) => image.image != null),
      hasLength(2),
    );
    expect(find.bySemanticsLabel('无图'), findsOneWidget);
    expect(find.bySemanticsLabel('坏图'), findsOneWidget);
    for (final id in ['b', 'c']) {
      expect(
        BookCoverRegistry.spotOf(BookLaunchKind.shelfSpine, id)?.gradient,
        isNotNull,
      );
    }
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 390.0, 1024.0]) {
    testWidgets('书脊整架 ${width}dp 亮暗主题、长标题、分组和选择', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(tester.view.reset);
      final title = '长书名👩‍👩‍👧‍👧' * 100;
      final item = _item('a', title);
      String? action;
      for (final dark in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 800),
                textScaler: const TextScaler.linear(1.6),
              ),
              child: Scaffold(
                body: CustomScrollView(
                  slivers: [
                    ShelfFlow(
                      cells: [
                        ShelfCategoryCell(title: '分组', books: [item]),
                        ShelfBookCell(item),
                        ShelfBookCell(_item('b', 'long english title ' * 100)),
                        for (var i = 0; i < 25; i++)
                          ShelfBookCell(_item('b$i', '书$i')),
                      ],
                      mode: ShelfViewMode.spine,
                      columns: 3,
                      onOpenBook: (i) => action = 'open-${i.book.id}',
                      onManageBook: (i) => action = 'manage-${i.book.id}',
                      onOpenCategory: (name) => action = name,
                      onManageCategory: (name) => action = 'manage-$name',
                      selectionMode: dark,
                      selectedBookIds: const {'a'},
                      onToggleSelect: (i) => action = 'select-${i.book.id}',
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.bySemanticsLabel(title), findsOneWidget);
        final a = find.byKey(const ValueKey('book-a'));
        final group = find.byKey(const ValueKey('category-分组'));
        expect(tester.getCenter(group).dx, lessThan(tester.getCenter(a).dx));
        await tester.tap(group);
        expect(action, '分组');
        await tester.longPress(group);
        expect(action, 'manage-分组');
        await tester.tap(a);
        expect(action, dark ? 'select-a' : 'open-a');
        await tester.longPress(a);
        expect(action, dark ? 'select-a' : 'manage-a');
        if (dark) expect(find.byIcon(Icons.check), findsOneWidget);
      }
    });
  }

  testWidgets('万本书架按行惰性构建，滚动后同书两个转场位置独立', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final items = [for (var i = 0; i < 10000; i++) _item('$i', '书$i')];
    await tester.pumpWidget(
      _host(
        CustomScrollView(
          controller: controller,
          slivers: [
            SliverToBoxAdapter(
              child: RecentShelf(
                items: [items.first],
                onOpen: (_) {},
                onManage: (_) {},
                onHide: () {},
              ),
            ),
            ShelfFlow(
              cells: items.map(ShelfBookCell.new).toList(),
              mode: ShelfViewMode.spine,
              columns: 3,
              onOpenBook: (_) {},
              onManageBook: (_) {},
              onOpenCategory: (_) {},
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    Rect? rect(BookLaunchKind kind) =>
        BookCoverRegistry.spotOf(kind, '0')?.rect;
    final recent = rect(BookLaunchKind.spine)!;
    final full = rect(BookLaunchKind.shelfSpine)!;
    expect(recent.bottom, lessThan(full.top));
    controller.jumpTo(40);
    await tester.pump();
    expect(rect(BookLaunchKind.shelfSpine)!.top, closeTo(full.top - 40, .01));
    expect(rect(BookLaunchKind.spine)!.top, closeTo(recent.top - 40, .01));
    expect(
      find.byType(BookSpine, skipOffstage: false).evaluate().length,
      lessThan(150),
    );
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('book-9999')), findsOneWidget);
    expect(
      find.byType(BookSpine, skipOffstage: false).evaluate().length,
      lessThan(150),
    );
    expect(rect(BookLaunchKind.shelfSpine), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('中英文/超长书名都能立起来，不溢出', (tester) async {
    final items = [
      _item('a', '最重要的事，只有一件'),
      _item('b', 'A Very Long English Book Title That Should Rotate'),
      _item('c', '一个特别特别特别特别特别特别长的中文书名用来测试截断'),
      _item('d', '海子诗选'),
    ];
    await tester.pumpWidget(
      _host(
        RecentShelf(
          items: items,
          onOpen: (_) {},
          onManage: (_) {},
          onHide: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('最近在读'), findsOneWidget);
    expect(find.text('4 本'), findsOneWidget);
    expect(find.byType(PressableScale), findsWidgets);
  });

  testWidgets('大字号下长书名不会越过书架，读屏保留完整书名', (tester) async {
    const title = '一间只属于自己的房间';
    await tester.pumpWidget(
      _host(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
          child: RecentShelf(
            items: [_item('a', title)],
            onOpen: (_) {},
            onManage: (_) {},
            onHide: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel(title), findsOneWidget);
  });

  testWidgets('点书脊打开对应书籍，长按进入管理', (tester) async {
    Book? opened;
    Book? managed;
    final items = [_item('a', '第一本'), _item('b', '第二本')];
    await tester.pumpWidget(
      _host(
        RecentShelf(
          items: items,
          onOpen: (book) => opened = book,
          onManage: (book) => managed = book,
          onHide: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(PressableScale).last);
    expect(opened?.id, 'b');

    await tester.longPress(find.byType(PressableScale).first);
    expect(managed?.id, 'a');
  });

  testWidgets('书少时整排居中，不会贴着左边', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final items = [_item('a', '第一本'), _item('b', '第二本')];
    await tester.pumpWidget(
      _host(
        RecentShelf(
          items: items,
          onOpen: (_) {},
          onManage: (_) {},
          onHide: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    final spines = find.byType(PressableScale);
    expect(spines, findsNWidgets(2));
    final left = tester.getRect(spines.first).left;
    final right = tester.getRect(spines.last).right;
    expect((left + right) / 2, closeTo(195, 1));
    expect(left, greaterThan(20), reason: '居中后左侧应留出空白');
    expect(right, lessThan(370), reason: '居中后右侧应留出空白');
  });

  testWidgets('收起按钮与恢复入口都回调', (tester) async {
    var hidden = 0;
    await tester.pumpWidget(
      _host(
        RecentShelf(
          items: [for (var i = 0; i < 6; i++) _item('b$i', '书$i')],
          onOpen: (_) {},
          onManage: (_) {},
          onHide: () => hidden++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('隐藏最近在读'));
    expect(hidden, 1);

    var shown = 0;
    await tester.pumpWidget(
      _host(CollapsedRecentShelf(count: 6, onShow: () => shown++)),
    );
    await tester.pumpAndSettle();
    expect(find.text('最近在读 · 6 本'), findsOneWidget);
    await tester.tap(find.text('最近在读 · 6 本'));
    expect(shown, 1);
  });

  testWidgets('书脊列表滚动时不重建可视行内已有书脊，原地修改选中集可刷新选中态', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final items = [for (var i = 0; i < 60; i++) _item('b$i', '书$i')];
    final selectedIds = <String>{};
    var selectionMode = false;

    late StateSetter rebuildHost;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            rebuildHost = setState;
            return SizedBox(
              width: 390,
              height: 500,
              child: CustomScrollView(
                controller: controller,
                slivers: [
                  ShelfFlow(
                    cells: items.map(ShelfBookCell.new).toList(),
                    mode: ShelfViewMode.spine,
                    columns: 3,
                    selectionMode: selectionMode,
                    selectedBookIds: selectedIds,
                    onToggleSelect: (item) => rebuildHost(() {
                      if (!selectedIds.add(item.book.id)) {
                        selectedIds.remove(item.book.id);
                      }
                    }),
                    onOpenBook: (_) {},
                    onManageBook: (_) {},
                    onOpenCategory: (_) {},
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();

    final firstElement = tester.element(find.byKey(const ValueKey('book-b0')));
    final firstWidget = tester.widget(find.byKey(const ValueKey('book-b0')));
    // 连续小步滚动，已构建的第一行书脊不应重新执行 itemBuilder 或重建 Element。
    for (var offset = 20.0; offset <= 100.0; offset += 20.0) {
      controller.jumpTo(offset);
      await tester.pump();
      expect(
        tester.element(find.byKey(const ValueKey('book-b0'))),
        same(firstElement),
      );
      expect(
        tester.widget(find.byKey(const ValueKey('book-b0'))),
        same(firstWidget),
      );
    }

    // 原地修改 selectedIds 后触发刷新，多选角标仍应及时同步。
    controller.jumpTo(0);
    await tester.pump();
    rebuildHost(() => selectionMode = true);
    await tester.pump();
    expect(find.byIcon(Icons.check), findsNothing);

    await tester.tap(find.byKey(const ValueKey('book-b0')));
    await tester.pump();
    expect(find.byIcon(Icons.check), findsOneWidget);
  });
}
