/// 年度阅读回顾仓储单测：全年聚合、月度 / 时段桶、连续天数、读完与新增。
library;

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:qy_reader/core/db/app_database.dart';
import 'package:qy_reader/core/hlc.dart';
import 'package:qy_reader/data/repositories/stats_repository_impl.dart';

/// 今天正午：与其它统计测试一致，避免午夜跨日影响。
DateTime _todayNoon() {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day, 12);
}

void main() {
  late AppDatabase db;
  late StatsRepositoryImpl repo;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    repo = StatsRepositoryImpl(
      db: db,
      deviceId: 'testdev1',
      hlcClock: HlcClock(deviceId: 'testdev1'),
    );
  });

  tearDown(() async => db.close());

  Future<void> addSession(
    String bookId,
    DateTime start,
    int minutes,
    int chars,
  ) => repo.recordSession(
    bookId: bookId,
    startedAt: start.millisecondsSinceEpoch,
    endedAt: start.add(Duration(minutes: minutes)).millisecondsSinceEpoch,
    charsRead: chars,
  );

  Future<void> addBook({
    required String id,
    required String title,
    required int addedAt,
    int? finishedAt,
    bool finished = false,
    String readStatus = 'unread',
    int? deletedAt,
  }) {
    return db.into(db.books).insert(
          BooksCompanion.insert(
            id: id,
            title: title,
            format: 'epub',
            filePath: '/tmp/$id.epub',
            fileSha256: 'sha-$id',
            fileSize: 100,
            addedAt: addedAt,
            updatedAt: addedAt,
            hlc: '0000000000000-00000-$id',
            deviceId: 'dev-$id',
            finishedAt: Value(finishedAt),
            isFinished: Value(finished),
            readStatus: Value(readStatus),
            deletedAt: Value(deletedAt),
          ),
        );
  }

  test('空年份：全 0 + 全年每日补齐', () async {
    final data = await repo.yearReview(2026);
    expect(data.year, 2026);
    expect(data.hasData, isFalse);
    expect(data.durationMs, 0);
    expect(data.charsRead, 0);
    expect(data.sessions, 0);
    expect(data.activeDays, 0);
    expect(data.longestDayMs, 0);
    expect(data.longestDay, isNull);
    expect(data.longestStreak, 0);
    expect(data.finishedBooks, 0);
    expect(data.addedBooks, 0);
    expect(data.monthly, hasLength(12));
    expect(data.hours, hasLength(24));
    expect(data.days, hasLength(365)); // 2026 非闰年
    expect(data.days.first.day, '2026-01-01');
    expect(data.days.last.day, '2026-12-31');
    expect(data.books, isEmpty);
    expect(data.peakHour, isNull);
    expect(data.peakMonth, isNull);
  });

  test('月度桶 / 会话数 / 活跃天数按日聚合行归集', () async {
    await addSession('b1', DateTime(2026, 1, 15, 10), 20, 200);
    await addSession('b2', DateTime(2026, 1, 20, 14), 10, 100);
    await addSession('b1', DateTime(2026, 3, 2, 9), 5, 50);

    final data = await repo.yearReview(2026);
    expect(data.hasData, isTrue);
    expect(data.durationMs, 35 * 60000);
    expect(data.charsRead, 350);
    expect(data.sessions, 3);
    expect(data.activeDays, 3); // 1/15、1/20、3/2 三个不同的日子
    expect(data.monthly[0].minutes, 30);
    expect(data.monthly[2].minutes, 5);
    expect(data.monthly[1].minutes, 0);
    expect(data.days[14].minutes, 20);
    expect(data.days[19].minutes, 10); // 1 月 20 日 = day-of-year 20
    expect(data.days[60].minutes, 5);
  });

  test('时段桶：会话按时段分摊，跨小时按重叠拆分', () async {
    await addSession('b1', DateTime(2026, 6, 10, 22, 45), 30, 100);
    final data = await repo.yearReview(2026);
    expect(data.hours[22].minutes, 15);
    expect(data.hours[23].minutes, 15);
    expect(data.peakHour, 22); // 并列时取先出现的小时
    expect(data.peakMonth, 6);
  });

  test('最长单日与年内最长连续天数', () async {
    await addSession('b1', DateTime(2026, 1, 5, 9), 30, 300);
    await addSession('b1', DateTime(2026, 1, 6, 9), 15, 150);
    await addSession('b2', DateTime(2026, 2, 10, 9), 60, 600);

    final data = await repo.yearReview(2026);
    expect(data.longestStreak, 2); // 1/5–1/6 连续
    expect(data.longestDay, '2026-02-10');
    expect(data.longestDayMs, 60 * 60000);
  });

  test('按书聚合：时长降序 + 已删除书给占位标题', () async {
    final ms = _todayNoon().millisecondsSinceEpoch;
    await addBook(
      id: 'b2',
      title: '长书',
      addedAt: ms,
      finished: true,
      readStatus: 'finished',
      finishedAt: ms,
    );
    await addBook(id: 'b1', title: '短书', addedAt: ms);
    await addBook(
      id: 'gone',
      title: '删掉的书',
      addedAt: ms,
      deletedAt: ms,
    );
    await addSession('b2', DateTime(2026, 4, 1, 10), 40, 400);
    await addSession('b1', DateTime(2026, 4, 2, 10), 10, 100);
    await addSession('gone', DateTime(2026, 4, 3, 10), 5, 50);

    final data = await repo.yearReview(2026);
    expect(data.books, hasLength(3));
    expect(data.books[0].title, '长书');
    expect(data.books[0].durationMs, 40 * 60000);
    expect(data.books[0].exists, isTrue);
    expect(data.books[2].title, '已删除书籍');
    expect(data.books[2].exists, isFalse);
    expect(data.finishedBooks, 1);
    expect(data.addedBooks, 2); // 已删除的不计
  });

  test('读完书：finishedAt 缺失时退回 updatedAt 判年', () async {
    await addBook(
      id: 'f1',
      title: '今年读完',
      addedAt: DateTime(2025, 1, 1).millisecondsSinceEpoch,
      finished: true,
      readStatus: 'finished',
      finishedAt: DateTime(2026, 5, 1).millisecondsSinceEpoch,
    );
    await addBook(
      id: 'f2',
      title: '往年读完',
      addedAt: DateTime(2025, 1, 1).millisecondsSinceEpoch,
      finished: true,
      readStatus: 'finished',
      finishedAt: DateTime(2025, 5, 1).millisecondsSinceEpoch,
    );
    await addBook(
      id: 'f3',
      title: '无 finishedAt 落今年',
      addedAt: DateTime(2025, 1, 1).millisecondsSinceEpoch,
      finished: true,
      readStatus: 'finished',
    );
    // f1 有 finishedAt 在 2026；f3 无 finishedAt 用 updatedAt（= addedAt，
    // 2025 年）不计；f2 在 2025 年不计
    final data = await repo.yearReview(2026);
    expect(data.finishedBooks, 1);
  });

  test('闰年：全年每日 366 天', () async {
    final data = await repo.yearReview(2028);
    expect(data.days, hasLength(366));
    expect(data.days.last.day, '2028-12-31');
  });
}
