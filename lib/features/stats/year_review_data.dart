/// 年度阅读回顾的展示整理（纯函数，页面与测试共用）。
library;

import '../../domain/entities/reading_stats.dart';

/// 热力图格子（跨年补位格子 `inYear` 为 false）。
class YearHeatmapCell {
  const YearHeatmapCell({
    required this.date,
    required this.minutes,
    required this.inYear,
  });

  /// 格子日期（本地）。
  final DateTime date;

  /// 当日阅读分钟数（补位格子恒为 0）。
  final int minutes;

  /// 是否属于回顾年份（false = 上一年 / 下一年补位）。
  final bool inYear;
}

/// 一整周的格子（周一 → 周日）。
class YearHeatmapWeek {
  const YearHeatmapWeek({required this.days});

  /// 本周 7 个格子。
  final List<YearHeatmapCell> days;
}

/// 把全年每日数据排成「周一开头」的周网格（含上一年尾 / 下一年头补位）。
///
/// [days] 为全年每日数据（缺失日允许缺行，函数内按日期查时长）。
List<YearHeatmapWeek> yearHeatmapWeeks(List<DailyReadingStat> days) {
  if (days.isEmpty) return const [];
  final msOf = {for (final d in days) d.day: d.durationMs};
  final year = DateTime.parse(days.first.day).year;
  final first = DateTime(year, 1, 1);
  final end = DateTime(year + 1, 1, 1);

  final weeks = <List<YearHeatmapCell>>[];
  var current = <YearHeatmapCell>[];
  // 上一年尾补位（1 月 1 日不是周一时的前面几天）。
  for (var i = first.weekday - 1; i > 0; i--) {
    current.add(
      YearHeatmapCell(date: first.subtract(Duration(days: i)), minutes: 0, inYear: false),
    );
  }
  for (var d = first;
      d.isBefore(end);
      d = d.add(const Duration(days: 1))) {
    current.add(
      YearHeatmapCell(
        date: d,
        minutes: (msOf[_dayKey(d)] ?? 0) ~/ 60000,
        inYear: true,
      ),
    );
    if (current.length == 7) {
      weeks.add(current);
      current = <YearHeatmapCell>[];
    }
  }
  // 下一年头补位，凑满最后一周。
  if (current.isNotEmpty) {
    final last = current.last.date;
    for (var i = 1; current.length < 7; i++) {
      current.add(
        YearHeatmapCell(date: last.add(Duration(days: i)), minutes: 0, inYear: false),
      );
    }
    weeks.add(current);
  }
  return [for (final w in weeks) YearHeatmapWeek(days: w)];
}

/// 每一列（周）上方的月份标签；该周不含某月 1–7 日时为 null。
List<String?> yearHeatmapMonthLabels(List<YearHeatmapWeek> weeks) {
  final out = List<String?>.filled(weeks.length, null);
  final seen = <int>{};
  for (var w = 0; w < weeks.length; w++) {
    for (final c in weeks[w].days) {
      if (!c.inYear) continue;
      if (c.date.day <= 7 && seen.add(c.date.month)) {
        out[w] = '${c.date.month}月';
        break;
      }
    }
  }
  return out;
}

/// 热力图色阶：0 无阅读；1 <15 分钟；2 <30 分钟；3 <60 分钟；4 ≥60 分钟。
int heatmapLevel(int minutes) {
  if (minutes <= 0) return 0;
  if (minutes < 15) return 1;
  if (minutes < 30) return 2;
  if (minutes < 60) return 3;
  return 4;
}

/// 时段高峰文案（`21:00–22:00`）；全空返回 null。
String? peakHourLabel(List<StatsBucket> hours) {
  var best = -1;
  var bestMs = 0;
  for (var i = 0; i < hours.length; i++) {
    if (hours[i].durationMs > bestMs) {
      bestMs = hours[i].durationMs;
      best = i;
    }
  }
  if (best < 0) return null;
  String fmt(int h) => '${h.toString().padLeft(2, '0')}:00';
  final next = (best + 1) % 24;
  return '${fmt(best)}–${fmt(next)}';
}

/// `yyyy-MM-dd` → `M月d日`。
String yearReviewMonthDay(String day) {
  final t = DateTime.tryParse(day);
  if (t == null) return day;
  return '${t.month}月${t.day}日';
}

String _dayKey(DateTime t) =>
    '${t.year}-${t.month.toString().padLeft(2, '0')}-'
    '${t.day.toString().padLeft(2, '0')}';
