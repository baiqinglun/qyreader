/// 年度回顾展示整理（纯函数）单测：周网格排布、色阶、高峰文案。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/domain/entities/reading_stats.dart';
import 'package:qy_reader/features/stats/year_review_data.dart';

DailyReadingStat _day(String day, int minutes) => DailyReadingStat(
      day: day,
      durationMs: minutes * 60000,
      charsRead: 0,
      sessions: minutes > 0 ? 1 : 0,
    );

void main() {
  group('yearHeatmapWeeks', () {
    test('2026 年（1/1 周四）：前补 3 格、53 周、跨年补位', () {
      final first = DateTime(2026, 1, 1);
      expect(first.weekday, DateTime.thursday);
      final days = [
        _day('2026-01-01', 10),
        _day('2026-12-31', 30),
      ];
      final weeks = yearHeatmapWeeks(days);

      expect(weeks, hasLength(53));
      for (final w in weeks) {
        expect(w.days, hasLength(7));
        expect(w.days.first.date.weekday, DateTime.monday);
      }
      // 首周：前 3 格是 2025 年补位，后 4 格（周四–周日）属于 2026
      final firstWeek = weeks.first.days;
      expect(firstWeek.take(3).every((c) => !c.inYear), isTrue);
      expect(firstWeek.skip(3).every((c) => c.inYear), isTrue);
      expect(firstWeek[3].date, DateTime(2026, 1, 1));
      expect(firstWeek[3].minutes, 10);
      // 末周：4 格属于 2026，后 3 格补位到 2027
      final lastWeek = weeks.last.days;
      expect(lastWeek.take(4).every((c) => c.inYear), isTrue);
      expect(lastWeek.skip(4).every((c) => !c.inYear), isTrue);
      expect(lastWeek[3].date, DateTime(2026, 12, 31));
      expect(lastWeek[3].minutes, 30);
      // 补位格时长恒为 0
      expect(
        weeks
            .expand((w) => w.days)
            .where((c) => !c.inYear)
            .every((c) => c.minutes == 0),
        isTrue,
      );
    });

    test('1/1 恰为周一：无前补位', () {
      // 2029-01-01 是周一
      expect(DateTime(2029, 1, 1).weekday, DateTime.monday);
      final weeks = yearHeatmapWeeks([_day('2029-01-01', 5)]);
      expect(weeks.first.days.first.date, DateTime(2029, 1, 1));
      expect(weeks.first.days.first.inYear, isTrue);
    });

    test('空数据返回空列表', () {
      expect(yearHeatmapWeeks(const []), isEmpty);
    });
  });

  group('yearHeatmapMonthLabels', () {
    test('每月 1–7 日所在周标注月份，一个月只标一次', () {
      final weeks = yearHeatmapWeeks([_day('2026-01-01', 1)]);
      final labels = yearHeatmapMonthLabels(weeks);
      expect(labels.first, '1月'); // 首周含 1 月 1 日 → 标 1月
      expect(labels, contains('1月'));
      expect(labels.where((l) => l == '1月'), hasLength(1));
      expect(labels.where((l) => l == '6月'), hasLength(1));
      expect(labels.where((l) => l == '12月'), hasLength(1));
      // 补位格（上一年尾 / 下一年头）不参与标注
      expect(labels.every((l) => l == null || !l.contains('2025')), isTrue);
    });
  });

  group('heatmapLevel', () {
    test('阈值边界', () {
      expect(heatmapLevel(0), 0);
      expect(heatmapLevel(1), 1);
      expect(heatmapLevel(14), 1);
      expect(heatmapLevel(15), 2);
      expect(heatmapLevel(29), 2);
      expect(heatmapLevel(30), 3);
      expect(heatmapLevel(59), 3);
      expect(heatmapLevel(60), 4);
      expect(heatmapLevel(120), 4);
    });
  });

  group('peakHourLabel', () {
    StatsBucket bucket(String label, int minutes) => StatsBucket(
          label: label,
          durationMs: minutes * 60000,
          charsRead: 0,
        );

    test('高峰时段文案', () {
      final hours = [
        for (var h = 0; h < 24; h++) bucket(h.toString(), 0),
      ];
      expect(peakHourLabel(hours), isNull);
      hours[21] = bucket('21', 40);
      hours[8] = bucket('8', 10);
      expect(peakHourLabel(hours), '21:00–22:00');
    });

    test('23 点高峰回绕到次日 0 点', () {
      final hours = [
        for (var h = 0; h < 24; h++) bucket(h.toString(), 0),
      ];
      hours[23] = bucket('23', 5);
      expect(peakHourLabel(hours), '23:00–00:00');
    });
  });

  group('yearReviewMonthDay', () {
    test('yyyy-MM-dd → M月d日', () {
      expect(yearReviewMonthDay('2026-03-08'), '3月8日');
      expect(yearReviewMonthDay('2026-11-02'), '11月2日');
      expect(yearReviewMonthDay('bad'), 'bad');
    });
  });
}
