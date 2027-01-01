/// 书架筛选弹层：统一样式筛选胶囊、重置、应用与窄屏适配。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/core/widgets/app_sheet.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/features/shelf/shelf_filter.dart';
import 'package:qy_reader/features/shelf/widgets/shelf_filter_sheet.dart';

Future<void> _open(
  WidgetTester tester, {
  ShelfFilter initial = const ShelfFilter(),
  List<String> tags = const ['心理学', '哲学'],
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () =>
                showShelfFilterSheet(context, initial: initial, tags: tags),
            child: const Text('打开筛选'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开筛选'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('筛选条件选择、重置与应用', (tester) async {
    ShelfFilter? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showShelfFilterSheet(
                  context,
                  initial: const ShelfFilter(minRating: 3),
                  tags: const ['心理学', '哲学'],
                );
              },
              child: const Text('打开筛选'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开筛选'));
    await tester.pumpAndSettle();

    expect(find.text('筛选'), findsOneWidget);
    expect(find.byType(AppFilterChip), findsNWidgets(12));
    expect(
      tester
          .widget<AppFilterChip>(
            find.byKey(const ValueKey('shelf-filter-rating-3')),
          )
          .selected,
      isTrue,
    );

    await tester.tap(find.byKey(const ValueKey('shelf-filter-rating-4')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('shelf-filter-status-reading')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('shelf-filter-tag-心理学')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('shelf-filter-reset')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AppFilterChip>(
            find.byKey(const ValueKey('shelf-filter-rating-0')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<AppFilterChip>(
            find.byKey(const ValueKey('shelf-filter-tag-心理学')),
          )
          .selected,
      isFalse,
    );

    await tester.tap(find.byKey(const ValueKey('shelf-filter-rating-4')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('shelf-filter-status-reading')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('shelf-filter-tag-心理学')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('shelf-filter-apply')));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.minRating, 4);
    expect(result!.statuses, {BookReadStatus.reading});
    expect(result!.tags, {'心理学'});
  });

  testWidgets('取消返回 null，无标签有空态提示', (tester) async {
    ShelfFilter? result = const ShelfFilter(minRating: 5);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showShelfFilterSheet(
                  context,
                  initial: const ShelfFilter(minRating: 5),
                  tags: const [],
                );
              },
              child: const Text('打开筛选'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开筛选'));
    await tester.pumpAndSettle();
    expect(find.text('还没有标签，可以在编辑书籍时添加'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });

  testWidgets('窄屏大字号下筛选面板不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await _open(
      tester,
      initial: const ShelfFilter(
        minRating: 4,
        tags: {'心理学'},
        statuses: {BookReadStatus.finished},
      ),
      tags: const ['心理学', '哲学', '非常非常非常非常长的标签名称'],
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('shelf-filter-apply')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('shelf-filter-apply')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
