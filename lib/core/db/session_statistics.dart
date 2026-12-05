part of 'app_database.dart';

/// Allocate from cumulative rounded totals so adjacent slices add up exactly.
extension ReadingSessionAllocation on ReadingSessionRow {
  ({int durationMs, int charsRead}) allocation(int from, int to) {
    final span = endedAt - startedAt;
    int cumulative(int amount, int time) {
      if (amount <= 0 || time <= startedAt) return 0;
      if (time >= endedAt) return amount;
      return ((time - startedAt) / span * amount).round();
    }

    return (
      durationMs: cumulative(durationMs, to) - cumulative(durationMs, from),
      charsRead: cumulative(charsRead, to) - cumulative(charsRead, from),
    );
  }

  void _addDailyRows(Batch batch) {
    var cursor = startedAt;
    while (cursor < endedAt) {
      final t = DateTime.fromMillisecondsSinceEpoch(cursor);
      final midnight = DateTime(
        t.year,
        t.month,
        t.day + 1,
      ).millisecondsSinceEpoch;
      final end = endedAt < midnight ? endedAt : midnight;
      final part = allocation(cursor, end);
      final day =
          '${t.year}-${t.month.toString().padLeft(2, '0')}-'
          '${t.day.toString().padLeft(2, '0')}';
      for (final id in {bookId, ''}) {
        batch.customStatement(
          '''
          INSERT INTO daily_stats(day, book_id, duration_ms, chars_read, sessions)
          VALUES (?, ?, ?, ?, 1)
          ON CONFLICT(day, book_id) DO UPDATE SET
            duration_ms = duration_ms + excluded.duration_ms,
            chars_read = chars_read + excluded.chars_read,
            sessions = sessions + 1
        ''',
          [day, id, part.durationMs, part.charsRead],
        );
      }
      cursor = end;
    }
  }
}

extension SessionStatistics on AppDatabase {
  Future<void> insertSessionWithStats(ReadingSessionRow session) => batch((b) {
    b.insert(readingSessions, session);
    session._addDailyRows(b);
  });

  Future<void> rebuildSessionStatistics() => transaction(() async {
    final sessions = await select(readingSessions).get();
    await delete(dailyStats).go();
    await batch((b) {
      for (final session in sessions) {
        session._addDailyRows(b);
      }
    });
  });

  /// Called in the same transaction as the book deletion.
  Future<void> deleteBookSessions(String id) async {
    await (delete(readingSessions)..where((s) => s.bookId.equals(id))).go();
    final rows = await (select(
      dailyStats,
    )..where((s) => s.bookId.equals(id))).get();
    await batch((b) {
      for (final row in rows) {
        b.customStatement(
          '''
          UPDATE daily_stats SET duration_ms = duration_ms - ?,
            chars_read = chars_read - ?, sessions = sessions - ?
          WHERE day = ? AND book_id = ''
        ''',
          [row.durationMs, row.charsRead, row.sessions, row.day],
        );
      }
      b.deleteWhere(
        dailyStats,
        (r) => r.bookId.equals(id) | r.sessions.equals(0),
      );
    });
  }
}
