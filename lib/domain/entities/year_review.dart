/// 年度阅读回顾实体（纯数据，页面 / 图表用）。
library;

import 'reading_stats.dart';

/// 某一年（1/1–12/31）的阅读汇总。
class YearReviewStats {
  const YearReviewStats({
    required this.year,
    required this.durationMs,
    required this.charsRead,
    required this.sessions,
    required this.activeDays,
    required this.longestDayMs,
    required this.longestDay,
    required this.longestStreak,
    required this.finishedBooks,
    required this.addedBooks,
    required this.monthly,
    required this.hours,
    required this.days,
    required this.books,
  });

  /// 回顾年份。
  final int year;

  /// 全年阅读总时长（ms）。
  final int durationMs;

  /// 全年阅读字数。
  final int charsRead;

  /// 全年阅读会话数。
  final int sessions;

  /// 有阅读记录的天数（当日时长 > 0）。
  final int activeDays;

  /// 最长单日时长（ms）。
  final int longestDayMs;

  /// 最长单日日期（yyyy-MM-dd）；无数据为 null。
  final String? longestDay;

  /// 年内最长连续阅读天数。
  final int longestStreak;

  /// 今年标记读完的书（按 finishedAt，缺失退回 updatedAt）。
  final int finishedBooks;

  /// 今年新增入库的书（不含已删除）。
  final int addedBooks;

  /// 月度桶（1–12 月，按本地日聚合行直接归月）。
  final List<StatsBucket> monthly;

  /// 小时桶（00–23，会话按时段分摊）。
  final List<StatsBucket> hours;

  /// 全年每日数据（1/1–12/31 旧→新，缺失日补 0）。
  final List<DailyReadingStat> days;

  /// 按书籍聚合的全年阅读数据（时长降序）。
  final List<BookReadingStat> books;

  /// 是否有数据。
  bool get hasData => durationMs > 0 || sessions > 0;

  /// 阅读时段高峰（小时 0–23）；无数据返回 null。
  int? get peakHour {
    var best = -1;
    var bestMs = 0;
    for (var i = 0; i < hours.length; i++) {
      if (hours[i].durationMs > bestMs) {
        bestMs = hours[i].durationMs;
        best = i;
      }
    }
    return best < 0 ? null : best;
  }

  /// 阅读高峰月份（1–12）；无数据返回 null。
  int? get peakMonth {
    var best = -1;
    var bestMs = 0;
    for (var i = 0; i < monthly.length; i++) {
      if (monthly[i].durationMs > bestMs) {
        bestMs = monthly[i].durationMs;
        best = i;
      }
    }
    return best < 0 ? null : best + 1;
  }
}
