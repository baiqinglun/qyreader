/// 阅读统计仓储实现：reading_sessions 明细 + daily_stats 物化聚合（可重算）。
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../core/db/app_database.dart';
import '../../core/hlc.dart';
import '../../core/stats_revision.dart';
import '../../domain/entities/reading_stats.dart';
import '../../domain/entities/year_review.dart';
import '../../domain/repositories/stats_repository.dart';
import '../sync/goal_sync.dart';

/// 生产实现。
class StatsRepositoryImpl implements StatsRepository {
  /// 构造。
  StatsRepositoryImpl({
    required AppDatabase db,
    required this.deviceId,
    required HlcClock hlcClock,
  }) : _db = db,
       _hlcClock = hlcClock;

  final AppDatabase _db;

  /// 本机设备 id（会话明细带写入设备，便于统计多设备合并后的总量）。
  final String deviceId;

  /// 混合逻辑时钟（会话 op 的同步时间戳）。
  final HlcClock _hlcClock;

  static const String _kGoalKey = 'stats.dailyGoalMinutes';
  static const Uuid _uuid = Uuid();

  @override
  Future<void> recordSession({
    required String bookId,
    required int startedAt,
    required int endedAt,
    required int charsRead,
    int? countedDurationMs,
  }) async {
    if (endedAt <= startedAt) return;
    // 计入统计的时长：单页封顶后的合计（v2.47.1）；不传 = 全额
    var durationMs = countedDurationMs ?? endedAt - startedAt;
    if (durationMs < 0) durationMs = 0;
    // 极短会话（<10s）视为误触，不记录
    if (durationMs < 10000) return;
    final chars = charsRead < 0 ? 0 : charsRead;
    final id = _uuid.v4();
    final hlc = _hlcClock.tick();
    await _db.transaction(() async {
      await _db.insertSessionWithStats(
        ReadingSessionRow(
          id: id,
          bookId: bookId,
          startedAt: startedAt,
          endedAt: endedAt,
          durationMs: durationMs,
          charsRead: chars,
          deviceId: deviceId,
        ),
      );
      // 会话也是同步单元：op 与会话同事务落库，其他设备按 id 合并后
      // 重算 daily_stats（合并逻辑见 sync_repository_impl._mergeSession）。
      // opId 固定派生自会话 id：历史会话补传（sync.sessionsBackfilled）
      // 用同一规则，天然去重。
      await _db
          .into(_db.syncOps)
          .insert(
            SyncOpsCompanion.insert(
              opId: 'ses-$id',
              entity: 'session',
              entityId: bookId,
              op: 'upsert',
              payload: jsonEncode(<String, dynamic>{
                'id': id,
                'bookId': bookId,
                'startedAt': startedAt,
                'endedAt': endedAt,
                'durationMs': durationMs,
                'charsRead': chars,
                'deviceId': deviceId,
                'hlc': hlc.encode(),
              }),
              hlc: hlc.encode(),
              createdAt: endedAt,
            ),
          );
    });
    // 会话落库：通知可见的首页/统计页重拉（返回首页数字马上跟上）
    bumpStatsRevision();
  }

  @override
  Future<ReadingStats> overview({int recentDayCount = 14}) async {
    final now = DateTime.now();
    final today = _dayOf(now);

    final totalsRows = await (_db.select(
      _db.dailyStats,
    )..where((r) => r.bookId.equals(''))).get();
    var totalMs = 0;
    var totalChars = 0;
    var todayMs = 0;
    var todayChars = 0;
    final activeDays = <String>{};
    for (final r in totalsRows) {
      totalMs += r.durationMs;
      totalChars += r.charsRead;
      if (r.durationMs > 0) activeDays.add(r.day);
      if (r.day == today) {
        todayMs = r.durationMs;
        todayChars = r.charsRead;
      }
    }

    // 最近 N 天（旧→新，缺失补 0）
    final byDay = {for (final r in totalsRows) r.day: r};
    final recent = <DailyReadingStat>[];
    for (var i = recentDayCount - 1; i >= 0; i--) {
      final d = now.subtract(Duration(days: i));
      final key = _dayOf(d);
      final row = byDay[key];
      recent.add(
        DailyReadingStat(
          day: key,
          durationMs: row?.durationMs ?? 0,
          charsRead: row?.charsRead ?? 0,
          sessions: row?.sessions ?? 0,
        ),
      );
    }

    final goal = await dailyGoalMinutes();
    return ReadingStats(
      todayDurationMs: todayMs,
      todayChars: todayChars,
      totalDurationMs: totalMs,
      totalChars: totalChars,
      totalDays: activeDays.length,
      streakDays: _streak(activeDays, now),
      recentDays: recent,
      dailyGoalMinutes: goal,
    );
  }

  /// 连续天数：从今天（或昨天，今天未读时）向前数连续有记录的日期。
  int _streak(Set<String> days, DateTime now) {
    if (days.isEmpty) return 0;
    var cursor = DateTime(now.year, now.month, now.day);
    if (!days.contains(_dayOf(cursor))) {
      cursor = cursor.subtract(const Duration(days: 1));
      if (!days.contains(_dayOf(cursor))) return 0;
    }
    var streak = 0;
    while (days.contains(_dayOf(cursor))) {
      streak++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return streak;
  }

  @override
  Future<PeriodReadingStats> periodStats(
    StatsPeriod period,
    DateTime anchor,
  ) async {
    final (start, end) = _rangeOf(period, anchor);
    final startMs = start.millisecondsSinceEpoch;
    final endMs = end.millisecondsSinceEpoch;

    final rows =
        await (_db.select(_db.readingSessions)..where(
              (r) =>
                  r.startedAt.isSmallerThanValue(endMs) &
                  r.endedAt.isBiggerThanValue(startMs),
            ))
            .get();
    final bookRows = await _db.select(_db.books).get();
    final titles = {for (final b in bookRows) b.id: b.title};

    final buckets = _newBuckets(period, start);
    final byBook = <String, _BookAcc>{};
    var totalMs = 0;
    var totalChars = 0;
    var totalSessions = 0;

    for (final s in rows) {
      final a = s.startedAt < startMs ? startMs : s.startedAt;
      final b = s.endedAt > endMs ? endMs : s.endedAt;
      if (b <= a) continue;
      final part = s.allocation(a, b);
      totalMs += part.durationMs;
      totalChars += part.charsRead;
      totalSessions++;

      final acc = byBook.putIfAbsent(s.bookId, _BookAcc.new);
      acc.durationMs += part.durationMs;
      acc.charsRead += part.charsRead;
      acc.sessions++;

      _distributeToBuckets(period, buckets, a, b, s);
    }

    final books =
        byBook.entries
            .map(
              (e) => BookReadingStat(
                bookId: e.key,
                title: titles[e.key] ?? '已删除书籍',
                durationMs: e.value.durationMs,
                charsRead: e.value.charsRead,
                sessions: e.value.sessions,
                exists: titles.containsKey(e.key),
              ),
            )
            .toList()
          ..sort((a, b) => b.durationMs.compareTo(a.durationMs));

    return PeriodReadingStats(
      period: period,
      start: start,
      end: end,
      durationMs: totalMs,
      charsRead: totalChars,
      sessions: totalSessions,
      buckets: [
        for (final b in buckets)
          StatsBucket(
            label: b.label,
            durationMs: b.durationMs,
            charsRead: b.charsRead,
          ),
      ],
      books: books,
    );
  }

  /// 计算周期起止（本地时区，左闭右开）。
  (DateTime, DateTime) _rangeOf(StatsPeriod period, DateTime anchor) {
    final d = DateTime(anchor.year, anchor.month, anchor.day);
    switch (period) {
      case StatsPeriod.day:
        return (d, DateTime(d.year, d.month, d.day + 1));
      case StatsPeriod.week:
        final monday = DateTime(d.year, d.month, d.day - d.weekday + 1);
        return (monday, DateTime(monday.year, monday.month, monday.day + 7));
      case StatsPeriod.month:
        return (DateTime(d.year, d.month, 1), DateTime(d.year, d.month + 1, 1));
      case StatsPeriod.year:
        return (DateTime(d.year, 1, 1), DateTime(d.year + 1, 1, 1));
    }
  }

  /// 初始化周期内的时间桶。
  List<_BucketAcc> _newBuckets(StatsPeriod period, DateTime start) {
    switch (period) {
      case StatsPeriod.day:
        return [
          for (var h = 0; h < 24; h++) _BucketAcc(h.toString().padLeft(2, '0')),
        ];
      case StatsPeriod.week:
        const labels = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
        return [for (final l in labels) _BucketAcc(l)];
      case StatsPeriod.month:
        final days = DateTime(start.year, start.month + 1, 0).day;
        return [for (var d = 1; d <= days; d++) _BucketAcc('$d')];
      case StatsPeriod.year:
        return [for (var m = 1; m <= 12; m++) _BucketAcc('$m月')];
    }
  }

  /// 把一段会话语义按时段拆进桶（跨小时/跨天/跨月都按重叠比例分）。
  void _distributeToBuckets(
    StatsPeriod period,
    List<_BucketAcc> buckets,
    int startMs,
    int endMs,
    ReadingSessionRow session,
  ) {
    final totalMs = endMs - startMs;
    if (totalMs <= 0) return;
    var cursor = startMs;
    while (cursor < endMs) {
      final dt = DateTime.fromMillisecondsSinceEpoch(cursor);
      final boundary = _nextBoundary(period, dt).millisecondsSinceEpoch;
      final segEnd = boundary < endMs ? boundary : endMs;
      final segMs = segEnd - cursor;
      if (segMs > 0) {
        final index = _bucketIndex(period, dt);
        if (index >= 0 && index < buckets.length) {
          final part = session.allocation(cursor, segEnd);
          buckets[index].durationMs += part.durationMs;
          buckets[index].charsRead += part.charsRead;
        }
      }
      cursor = segEnd;
    }
  }

  /// 下一个桶边界（本地时间）。
  DateTime _nextBoundary(StatsPeriod period, DateTime t) {
    switch (period) {
      case StatsPeriod.day:
        return DateTime(t.year, t.month, t.day, t.hour + 1);
      case StatsPeriod.week:
      case StatsPeriod.month:
        return DateTime(t.year, t.month, t.day + 1);
      case StatsPeriod.year:
        return DateTime(t.year, t.month + 1, 1);
    }
  }

  /// 当前时刻落在哪个桶。
  int _bucketIndex(StatsPeriod period, DateTime t) {
    switch (period) {
      case StatsPeriod.day:
        return t.hour;
      case StatsPeriod.week:
        return t.weekday - 1;
      case StatsPeriod.month:
        return t.day - 1;
      case StatsPeriod.year:
        return t.month - 1;
    }
  }

  @override
  Future<YearReviewStats> yearReview(int year) async {
    final start = DateTime(year, 1, 1);
    final end = DateTime(year + 1, 1, 1);
    final startMs = start.millisecondsSinceEpoch;
    final endMs = end.millisecondsSinceEpoch;
    final startDay = _dayOf(start);
    final endDay = _dayOf(end);

    // 全年按日聚合（含全书合计行与单书行，一次查完再分）。
    final dailyRows =
        await (_db.select(_db.dailyStats)
              ..where((r) => r.day.isBiggerOrEqualValue(startDay))
              ..where((r) => r.day.isSmallerThanValue(endDay)))
            .get();
    final byDay = <String, DailyStatRow>{};
    final perBook = <String, _BookAcc>{};
    for (final r in dailyRows) {
      if (r.bookId.isEmpty) {
        byDay[r.day] = r;
        continue;
      }
      final acc = perBook.putIfAbsent(r.bookId, _BookAcc.new);
      acc.durationMs += r.durationMs;
      acc.charsRead += r.charsRead;
      acc.sessions += r.sessions;
    }

    // 合计与月度桶、最长单日。
    var durationMs = 0;
    var charsRead = 0;
    var sessions = 0;
    var activeDays = 0;
    var longestMs = 0;
    String? longestDay;
    final monthlyAcc = [
      for (var m = 1; m <= 12; m++) _BucketAcc('$m月'),
    ];
    for (final r in byDay.values) {
      durationMs += r.durationMs;
      charsRead += r.charsRead;
      sessions += r.sessions;
      if (r.durationMs > 0) {
        activeDays++;
        if (r.durationMs > longestMs) {
          longestMs = r.durationMs;
          longestDay = r.day;
        }
      }
      final month = int.tryParse(r.day.substring(5, 7));
      if (month != null && month >= 1 && month <= 12) {
        monthlyAcc[month - 1].durationMs += r.durationMs;
        monthlyAcc[month - 1].charsRead += r.charsRead;
      }
    }

    // 全年每日（缺失补 0）+ 年内最长连续天数。
    final days = <DailyReadingStat>[];
    var longestStreak = 0;
    var run = 0;
    for (var d = DateTime(year, 1, 1);
        d.isBefore(end);
        d = d.add(const Duration(days: 1))) {
      final key = _dayOf(d);
      final row = byDay[key];
      if ((row?.durationMs ?? 0) > 0) {
        run++;
        if (run > longestStreak) longestStreak = run;
      } else {
        run = 0;
      }
      days.add(
        DailyReadingStat(
          day: key,
          durationMs: row?.durationMs ?? 0,
          charsRead: row?.charsRead ?? 0,
          sessions: row?.sessions ?? 0,
        ),
      );
    }

    // 书籍表：标题映射 + 今年读完 / 新增计数（已删除的不算）。
    final bookRows = await _db.select(_db.books).get();
    final titles = <String, String>{};
    var finishedBooks = 0;
    var addedBooks = 0;
    for (final b in bookRows) {
      if (b.deletedAt != null) continue;
      titles[b.id] = b.title;
      if (b.addedAt >= startMs && b.addedAt < endMs) addedBooks++;
      final isFinished = b.isFinished || b.readStatus == 'finished';
      if (isFinished) {
        final at = b.finishedAt ?? b.updatedAt;
        if (at >= startMs && at < endMs) finishedBooks++;
      }
    }

    // 会话按时段分摊到 24 小时桶（跨小时会话按重叠拆分）。
    final sessionRows =
        await (_db.select(_db.readingSessions)
              ..where(
                (r) =>
                    r.startedAt.isSmallerThanValue(endMs) &
                    r.endedAt.isBiggerThanValue(startMs),
              ))
            .get();
    final hourAcc = List<_BucketAcc>.generate(
      24,
      (h) => _BucketAcc(h.toString().padLeft(2, '0')),
    );
    for (final s in sessionRows) {
      final a = s.startedAt < startMs ? startMs : s.startedAt;
      final b = s.endedAt > endMs ? endMs : s.endedAt;
      var cursor = a;
      while (cursor < b) {
        final dt = DateTime.fromMillisecondsSinceEpoch(cursor);
        final boundary =
            DateTime(dt.year, dt.month, dt.day, dt.hour + 1)
                .millisecondsSinceEpoch;
        final segEnd = boundary < b ? boundary : b;
        if (segEnd > cursor) {
          final part = s.allocation(cursor, segEnd);
          hourAcc[dt.hour].durationMs += part.durationMs;
          hourAcc[dt.hour].charsRead += part.charsRead;
        }
        cursor = segEnd;
      }
    }

    final books =
        perBook.entries
            .map(
              (e) => BookReadingStat(
                bookId: e.key,
                title: titles[e.key] ?? '已删除书籍',
                durationMs: e.value.durationMs,
                charsRead: e.value.charsRead,
                sessions: e.value.sessions,
                exists: titles.containsKey(e.key),
              ),
            )
            .toList()
          ..sort((a, b) => b.durationMs.compareTo(a.durationMs));

    return YearReviewStats(
      year: year,
      durationMs: durationMs,
      charsRead: charsRead,
      sessions: sessions,
      activeDays: activeDays,
      longestDayMs: longestMs,
      longestDay: longestDay,
      longestStreak: longestStreak,
      finishedBooks: finishedBooks,
      addedBooks: addedBooks,
      monthly: [
        for (final b in monthlyAcc)
          StatsBucket(
            label: b.label,
            durationMs: b.durationMs,
            charsRead: b.charsRead,
          ),
      ],
      hours: [
        for (final b in hourAcc)
          StatsBucket(
            label: b.label,
            durationMs: b.durationMs,
            charsRead: b.charsRead,
          ),
      ],
      days: days,
      books: books,
    );
  }

  @override
  Future<int> dailyGoalMinutes() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kGoalKey) ?? 30;
  }

  @override
  Future<void> setDailyGoalMinutes(int minutes) async {
    final prefs = await SharedPreferences.getInstance();
    await GoalSync.save(prefs, _kGoalKey, minutes.clamp(0, 600));
  }

  @override
  Future<int> bookTotalDurationMs(String bookId) async {
    final rows = await (_db.select(
      _db.dailyStats,
    )..where((r) => r.bookId.equals(bookId))).get();
    var total = 0;
    for (final r in rows) {
      total += r.durationMs;
    }
    return total;
  }

  @override
  Future<List<BookReadingTotal>> bookTotals() async {
    final rows = await _db.select(_db.dailyStats).get();
    final totals = <String, ({int durationMs, int charsRead})>{};
    for (final r in rows) {
      if (r.bookId.isEmpty) continue; // 空 id 是全书合计行
      final current = totals[r.bookId];
      totals[r.bookId] = (
        durationMs: (current?.durationMs ?? 0) + r.durationMs,
        charsRead: (current?.charsRead ?? 0) + r.charsRead,
      );
    }
    final out = [
      for (final e in totals.entries)
        BookReadingTotal(
          bookId: e.key,
          durationMs: e.value.durationMs,
          charsRead: e.value.charsRead,
        ),
    ]..sort((a, b) => b.durationMs.compareTo(a.durationMs));
    return out;
  }

  @override
  Future<Map<String, int>> bookDailyDurations(
    String bookId, {
    int days = 14,
  }) async {
    final sinceDay = _dayOf(DateTime.now().subtract(Duration(days: days - 1)));
    final rows =
        await (_db.select(_db.dailyStats)
              ..where((r) => r.bookId.equals(bookId))
              ..where((r) => r.day.isBiggerOrEqualValue(sinceDay)))
            .get();
    return {for (final r in rows) r.day: r.durationMs};
  }

  @override
  Future<void> rebuildDailyStats() async {
    await _db.rebuildSessionStatistics();
    bumpStatsRevision();
  }

  /// 本地日期 yyyy-MM-dd（按本地时区，与 daily_stats 语义一致）。
  static String _dayOf(DateTime t) =>
      '${t.year}-${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';
}

/// 单书累加器。
class _BookAcc {
  int durationMs = 0;
  int charsRead = 0;
  int sessions = 0;
}

/// 时间桶累加器（先累计再转不可变实体）。
class _BucketAcc {
  _BucketAcc(this.label);

  final String label;
  int durationMs = 0;
  int charsRead = 0;
}
