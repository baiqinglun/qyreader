/// 年度阅读回顾页组件回归：汇总渲染、年份切换、书单排名、入口横幅跳转。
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
import 'package:qy_reader/features/stats/year_review_page.dart';

class _FakeStatsRepository implements StatsRepository {
  _FakeStatsRepository(this.review);

  YearReviewStats review;
  final requestedYears = <int>[];

  @override
  Future<YearReviewStats> yearReview(int year) async {
    requestedYears.add(year);
    return review;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

YearReviewStats _review(int year) => YearReviewStats(
      year: year,
      durationMs: 10 * 3600000 + 30 * 60000,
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
          StatsBucket(
            label: '$m月',
            durationMs: m == 3 ? 300000 : 0,
            charsRead: 0,
          ),
      ],
      hours: [
        for (var h = 0; h < 24; h++)
          StatsBucket(
            label: h.toString(),
            durationMs: h == 21 ? 120000 : 0,
            charsRead: 0,
          ),
      ],
      days: [
        for (var d = DateTime(year, 1, 1);
            d.isBefore(DateTime(year + 1, 1, 1));
            d = d.add(const Duration(days: 1)))
          DailyReadingStat(
            day: '${d.year}-${d.month.toString().padLeft(2, '0')}-'
                '${d.day.toString().padLeft(2, '0')}',
            durationMs: 0,
            charsRead: 0,
            sessions: 0,
          ),
      ],
      books: const [
        BookReadingStat(
          bookId: 'b1',
          title: '三体',
          durationMs: 300 * 60000,
          charsRead: 80000,
          sessions: 20,
          exists: true,
        ),
        BookReadingStat(
          bookId: 'b2',
          title: '已删除书籍',
          durationMs: 60 * 60000,
          charsRead: 20000,
          sessions: 5,
          exists: false,
        ),
      ],
    );

Widget _host(_FakeStatsRepository repo) => ProviderScope(
      overrides: [
        statsRepositoryProvider.overrideWith((ref) async => repo),
      ],
      child: MaterialApp(home: const YearReviewPage()),
    );

void main() {
  testWidgets('渲染汇总：总时长、亮点网格、书单排名与高峰文案', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _FakeStatsRepository(_review(DateTime.now().year));
    await tester.pumpWidget(_host(repo));
    await tester.pumpAndSettle();

    expect(find.text('年度阅读回顾'), findsOneWidget);
    expect(find.text('10 小时 30 分钟'), findsOneWidget); // 全年总时长
    expect(find.text('12.4 万字 · 42 段会话 · 120 天在读'), findsOneWidget);
    expect(find.text('最长连续'), findsOneWidget);
    expect(find.text('7 天'), findsOneWidget);
    expect(find.text('3月8日'), findsOneWidget); // 最长单日日期
    expect(find.text('3月是全年高峰'), findsOneWidget);
    expect(find.text('最常在 21:00–22:00 阅读'), findsOneWidget);
    expect(find.text('三体'), findsOneWidget);
    expect(find.text('已删除书籍'), findsOneWidget);
  });

  testWidgets('年份切换：上一年可点、当前年禁用下一年', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime.now().year;
    final repo = _FakeStatsRepository(_review(now));
    await tester.pumpWidget(_host(repo));
    await tester.pumpAndSettle();

    final next = tester.widget<IconButton>(
      find.byKey(const ValueKey('year-review-next')),
    );
    expect(next.onPressed, isNull); // 当前年不能再往后翻

    await tester.tap(find.byKey(const ValueKey('year-review-prev')));
    await tester.pumpAndSettle();
    expect(find.text('${now - 1} 年'), findsOneWidget);
    expect(repo.requestedYears.last, now - 1);
  });

  testWidgets('空年份：显示空占位卡，不渲染图表与书单', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _FakeStatsRepository(
      YearReviewStats(
        year: 2020,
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
    );
    await tester.pumpWidget(_host(repo));
    await tester.pumpAndSettle();

    expect(find.text('这一年还没有阅读记录，去读几页书吧'), findsOneWidget);
    expect(find.text('月度趋势'), findsNothing);
    expect(find.text('阅读时段'), findsNothing);
    expect(find.text('年度书单'), findsNothing);
  });

  testWidgets('统计页横幅跳转到年度回顾路由', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/host',
      routes: [
        GoRoute(
          path: '/host',
          builder: (_, _) =>
              const Scaffold(body: Center(child: YearReviewBanner())),
        ),
        GoRoute(
          path: kYearReportPath,
          builder: (_, _) => const Text('YEAR_REPORT_ROUTE'),
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();

    expect(find.text('${DateTime.now().year} 年度阅读报告'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('year-review-banner')));
    await tester.pumpAndSettle();
    expect(find.text('YEAR_REPORT_ROUTE'), findsOneWidget);
  });
}
