/// 年度报告（故事化翻页）组件回归：封面渲染、翻页、关闭、尾页操作与空态。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:qy_reader/app/providers.dart';
import 'package:qy_reader/app/router.dart';
import 'package:qy_reader/domain/entities/reading_stats.dart';
import 'package:qy_reader/domain/entities/year_review.dart';
import 'package:qy_reader/domain/repositories/stats_repository.dart';
import 'package:qy_reader/features/stats/year_report_page.dart';

class _FakeStatsRepository implements StatsRepository {
  _FakeStatsRepository(this.review);

  YearReviewStats review;

  @override
  Future<YearReviewStats> yearReview(int year) async => review;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

YearReviewStats _richStats(int year) => YearReviewStats(
      year: year,
      durationMs: 10 * 3600000,
      charsRead: 124000,
      sessions: 42,
      activeDays: 120,
      longestDayMs: 90 * 60000,
      longestDay: '$year-03-08',
      longestStreak: 7,
      finishedBooks: 12,
      addedBooks: 30,
      monthly: [
        for (var m = 1; m <= 12; m++)
          StatsBucket(label: '$m月', durationMs: m == 5 ? 300000 : 0, charsRead: 0),
      ],
      hours: [
        for (var h = 0; h < 24; h++)
          StatsBucket(
            label: h.toString(),
            durationMs: h == 23 ? 120000 : 0,
            charsRead: 0,
          ),
      ],
      days: const [],
      books: const [
        BookReadingStat(
          bookId: 'b1',
          title: '三体',
          durationMs: 300 * 60000,
          charsRead: 80000,
          sessions: 20,
          exists: true,
        ),
      ],
    );

Widget _host(_FakeStatsRepository repo) => ProviderScope(
      overrides: [
        statsRepositoryProvider.overrideWith((ref) async => repo),
      ],
      child: const YearReportPage(),
    );

/// 往后翻一页（慢速拖拽 + settle，比 fling 更确定）。
Future<void> _dragNext(WidgetTester tester) async {
  await tester.drag(find.byType(PageView), const Offset(0, -600));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('封面渲染：年份标题 + 上滑提示 + 页码点', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          statsRepositoryProvider.overrideWith(
            (ref) async => _FakeStatsRepository(_richStats(2026)),
          ),
        ],
        child: MaterialApp(home: const YearReportPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('2026 · 我的阅读之年'), findsOneWidget);
    expect(find.text('上滑，翻开你的这一年'), findsOneWidget);
    expect(find.byKey(const ValueKey('year-report-close')), findsOneWidget);
  });

  testWidgets('上滑翻到时长页与人格页', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          statsRepositoryProvider.overrideWith(
            (ref) async => _FakeStatsRepository(_richStats(2026)),
          ),
        ],
        child: MaterialApp(home: const YearReportPage()),
      ),
    );
    await tester.pumpAndSettle();

    await _dragNext(tester);
    expect(find.text('你在书页间停留'), findsOneWidget);
    expect(find.text('10 小时'), findsOneWidget);
    expect(find.text('≈ 5 部电影的时间'), findsOneWidget);

    await _dragNext(tester);
    expect(find.text('夜航读者'), findsOneWidget); // 23 点高峰
  });

  testWidgets('翻到尾页：海报卡 + 保存 / 分享 / 数据明细，明细可跳转', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => _host(_FakeStatsRepository(_richStats(2026))),
        ),
        GoRoute(
          path: kYearReviewPath,
          builder: (_, _) => const Text('YEAR_REVIEW_ROUTE'),
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();

    // 尾页是最后一页：直接连续翻到底（8 页：拖 8 次最后一页会钳住）
    for (var i = 0; i < 8; i++) {
      await _dragNext(tester);
    }
    expect(find.text('2026'), findsOneWidget); // 尾页大字
    expect(find.byKey(const ValueKey('year-report-保存海报')), findsOneWidget);
    expect(find.byKey(const ValueKey('year-report-分享')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('year-report-数据明细')));
    await tester.pumpAndSettle();
    expect(find.text('YEAR_REVIEW_ROUTE'), findsOneWidget);
  });

  testWidgets('空数据：只有封面 + 空态页，没有海报与操作', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          statsRepositoryProvider.overrideWith(
            (ref) async => _FakeStatsRepository(
              YearReviewStats(
                year: 2026,
                durationMs: 0,
                charsRead: 0,
                sessions: 0,
                activeDays: 0,
                longestDayMs: 0,
                longestDay: null,
                longestStreak: 0,
                finishedBooks: 0,
                addedBooks: 0,
                monthly: const [],
                hours: const [],
                days: const [],
                books: const [],
              ),
            ),
          ),
        ],
        child: MaterialApp(home: const YearReportPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('这一年还没有阅读记录'), findsNothing); // 还在封面页
    await _dragNext(tester);
    expect(find.text('这一年还没有阅读记录'), findsOneWidget);
    expect(find.byKey(const ValueKey('year-report-保存海报')), findsNothing);
  });

  testWidgets('关闭按钮退出报告', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => GoRouter.of(context).push(kYearReportPath),
                child: const Text('OPEN'),
              ),
            ),
          ),
        ),
        GoRoute(
          path: kYearReportPath,
          builder: (_, _) => _host(_FakeStatsRepository(_richStats(2026))),
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();

    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
    expect(find.text('2026 · 我的阅读之年'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('year-report-close')));
    await tester.pumpAndSettle();
    expect(find.text('OPEN'), findsOneWidget);
  });
}
