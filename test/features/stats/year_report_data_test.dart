/// 年度报告纯函数单测：阅读人格、趣味换算、页序列裁剪。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/domain/entities/reading_stats.dart';
import 'package:qy_reader/domain/entities/year_review.dart';
import 'package:qy_reader/features/stats/year_report_data.dart';

StatsBucket _bucket(int hour, int minutes) => StatsBucket(
      label: hour.toString(),
      durationMs: minutes * 60000,
      charsRead: 0,
    );

List<StatsBucket> _hours(Map<int, int> byHour) => [
      for (var h = 0; h < 24; h++) _bucket(h, byHour[h] ?? 0),
    ];

YearReviewStats _stats({
  Map<int, int> hoursByHour = const {},
  List<StatsBucket>? monthly,
  List<BookReadingStat>? books,
  int finishedBooks = 0,
  int addedBooks = 0,
  int durationMs = 0,
  int activeDays = 0,
  int longestStreak = 0,
}) {
  final hours = _hours(hoursByHour);
  return YearReviewStats(
    year: 2026,
    durationMs: durationMs,
    charsRead: 0,
    sessions: 0,
    activeDays: activeDays,
    longestDayMs: 0,
    longestDay: null,
    longestStreak: longestStreak,
    finishedBooks: finishedBooks,
    addedBooks: addedBooks,
    monthly: monthly ??
        [
          for (var m = 1; m <= 12; m++)
            StatsBucket(label: '$m月', durationMs: 0, charsRead: 0),
        ],
    hours: hours,
    days: const [],
    books: books ?? const [],
  );
}

void main() {
  group('yearPersona', () {
    test('空数据 / 均衡 → 随缘读者', () {
      expect(yearPersona(_hours({})).label, '随缘读者');
      final balanced = _stats(
        hoursByHour: {for (var h = 0; h < 24; h++) h: 10},
      );
      expect(yearPersona(balanced.hours).label, '随缘读者');
    });

    test('深夜占比 ≥ 35% → 夜航读者', () {
      final stats = _stats(
        hoursByHour: {23: 40, 0: 30, 15: 30}, // 夜 70 / 总 100
      );
      final persona = yearPersona(stats.hours);
      expect(persona.label, '夜航读者');
      expect(persona.desc, '深夜的书页，只属于你');
    });

    test('清晨占比 ≥ 35% → 晨光读者', () {
      final stats = _stats(
        hoursByHour: {6: 40, 7: 20, 15: 40}, // 晨 60 / 总 100
      );
      expect(yearPersona(stats.hours).label, '晨光读者');
    });

    test('黄昏 / 午后各 50% → 取最大且达标的一组', () {
      final stats = _stats(
        hoursByHour: {19: 50, 14: 50}, // 黄昏 50 / 午后 50，各 50%
      );
      // 并列取排序后第一（夜/晨/午后/黄昏按时长排序，并列时午后在前）
      expect(yearPersona(stats.hours).label, '日间读者');
    });
  });

  group('durationEquiv', () {
    test('阈值换算', () {
      expect(durationEquiv(0), isNull);
      expect(durationEquiv(10 * 60000), isNull);
      expect(durationEquiv(25 * 60000), '≈ 1 杯咖啡的时间');
      expect(durationEquiv(50 * 60000), '≈ 2 杯咖啡的时间');
      expect(durationEquiv(120 * 60000), '≈ 1 部电影的时间');
      expect(durationEquiv(250 * 60000), '≈ 2 部电影的时间');
    });
  });

  group('reportDuration', () {
    test('分钟 / 小时文案', () {
      expect(reportDuration(0), '0 分钟');
      expect(reportDuration(59 * 60000), '59 分钟');
      expect(reportDuration(90 * 60000), '1.5 小时');
      expect(reportDuration(6 * 3600000), '6 小时');
      expect(reportDuration(100 * 60000), '1.7 小时');
    });
  });

  group('buildYearReportSlides', () {
    test('空数据：封面 + 空态页', () {
      final slides = buildYearReportSlides(_stats());
      expect(slides, hasLength(2));
      expect(slides[0].kind, YearReportKind.cover);
      expect(slides[1].kind, YearReportKind.empty);
      expect(slides[1].bigValue, '这一年还没有阅读记录');
    });

    test('完整数据：全部页按序生成', () {
      final stats = _stats(
        hoursByHour: {23: 40, 15: 60},
        monthly: [
          for (var m = 1; m <= 12; m++)
            StatsBucket(label: '$m月', durationMs: m == 5 ? 300000 : 0, charsRead: 0),
        ],
        books: [
          const BookReadingStat(
            bookId: 'b1',
            title: '三体',
            durationMs: 300 * 60000,
            charsRead: 80000,
            sessions: 20,
            exists: true,
          ),
        ],
        finishedBooks: 12,
        addedBooks: 30,
        durationMs: 10 * 3600000,
        activeDays: 120,
        longestStreak: 7,
      );
      final kinds = buildYearReportSlides(stats).map((s) => s.kind).toList();
      expect(kinds, [
        YearReportKind.cover,
        YearReportKind.hours,
        YearReportKind.persona,
        YearReportKind.rhythm,
        YearReportKind.peakMonth,
        YearReportKind.topBook,
        YearReportKind.books,
        YearReportKind.outro,
      ]);
      final slides = buildYearReportSlides(stats);
      expect(slides[1].bigValue, '10 小时'); // reportDuration 整数小时
      expect(slides[4].bigValue, '5 月'); // 高峰月
      expect(slides[5].bookTitle, '三体');
      expect(slides[6].bigValue, '12 本');
    });

    test('没有书 / 没有读完与新增时对应页自动跳过', () {
      final stats = _stats(
        hoursByHour: {23: 40},
        durationMs: 60 * 60000,
        activeDays: 3,
        longestStreak: 2,
      );
      final kinds = buildYearReportSlides(stats).map((s) => s.kind).toList();
      expect(kinds, containsAll([YearReportKind.hours, YearReportKind.persona]));
      expect(kinds, isNot(contains(YearReportKind.topBook)));
      expect(kinds, isNot(contains(YearReportKind.books)));
      expect(kinds.last, YearReportKind.outro);
    });
  });
}
