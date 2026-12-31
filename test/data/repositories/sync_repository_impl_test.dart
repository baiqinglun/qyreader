/// 同步引擎单测：两个独立库共享一个本地桶，验证推送/拉取/合并/幂等。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:qy_reader/core/db/app_database.dart';
import 'package:qy_reader/core/hlc.dart';
import 'package:qy_reader/data/repositories/annotation_repository_impl.dart';
import 'package:qy_reader/data/repositories/book_repository_impl.dart';
import 'package:qy_reader/data/repositories/progress_repository_impl.dart';
import 'package:qy_reader/data/repositories/stats_repository_impl.dart';
import 'package:qy_reader/data/repositories/sync_repository_impl.dart';
import 'package:qy_reader/data/sync/local_object_store.dart';
import 'package:qy_reader/domain/entities/annotation.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/domain/sync/object_store.dart';

import '../../data/parsers/epub_parser_test.dart' show buildEpub;

/// 可注入 GET/PUT 故障的对象存储包装器（测试用）。
class _FaultyObjectStore implements ObjectStore {
  _FaultyObjectStore(this.inner);

  final LocalObjectStore inner;
  final Set<String> failGetKeys = <String>{};
  final Set<String> failPutKeys = <String>{};
  final List<String> putKeys = <String>[];
  Object errorToThrow = TimeoutException('simulated network timeout');

  @override
  Future<void> put(String key, List<int> bytes) async {
    putKeys.add(key);
    if (failPutKeys.contains(key)) throw errorToThrow;
    return inner.put(key, bytes);
  }

  @override
  Future<List<int>?> get(String key) async {
    if (failGetKeys.contains(key)) throw errorToThrow;
    return inner.get(key);
  }

  @override
  Future<bool> exists(String key) => inner.exists(key);

  @override
  Future<List<String>> list(String prefix) => inner.list(prefix);

  @override
  Future<List<({String key, int modifiedAtMs})>> listDetailed(String prefix) =>
      inner.listDetailed(prefix);

  @override
  Future<void> delete(String key) => inner.delete(key);
}

/// 单台设备的测试夹具（库 + 仓储）。
class _Device {
  _Device(this.deviceId, this.db, this.libraryDir, this.store);

  final String deviceId;
  final AppDatabase db;
  final Directory libraryDir;
  final LocalObjectStore store;

  late final HlcClock clock = HlcClock(deviceId: deviceId);
  late final BookRepositoryImpl books = BookRepositoryImpl(
    db: db,
    hlcClock: clock,
    deviceId: deviceId,
    libraryDir: libraryDir,
  );
  late final ProgressRepositoryImpl progress = ProgressRepositoryImpl(
    db: db,
    hlcClock: clock,
    deviceId: deviceId,
  );
  late final AnnotationRepositoryImpl annotations = AnnotationRepositoryImpl(
    db: db,
    hlcClock: clock,
    deviceId: deviceId,
  );
  late final StatsRepositoryImpl stats = StatsRepositoryImpl(
    db: db,
    deviceId: deviceId,
    hlcClock: clock,
  );
  late final SyncRepositoryImpl sync = SyncRepositoryImpl(
    db: db,
    store: store,
    spaceId: 'test-space',
    deviceId: deviceId,
    libraryDir: libraryDir,
    hlcClock: clock,
  );

  Future<Book> importBook(String sourcePath) async {
    final r = await books.importFromFile(sourcePath);
    return r.when(ok: (b) => b, failure: (e) => throw StateError('导入失败: $e'));
  }
}

void main() {
  late Directory tempRoot;
  late Directory bucketDir;
  late _Device a;
  late _Device b;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempRoot = await Directory.systemTemp.createTemp('qy_sync_test');
    bucketDir = Directory('${tempRoot.path}/bucket');
    await bucketDir.create(recursive: true);
    // 两台设备共享同一个「桶」目录（模拟同一 S3 空间）
    a = _Device(
      'deviceA1',
      AppDatabase(NativeDatabase.memory()),
      Directory('${tempRoot.path}/libA'),
      LocalObjectStore(bucketDir),
    );
    b = _Device(
      'deviceB2',
      AppDatabase(NativeDatabase.memory()),
      Directory('${tempRoot.path}/libB'),
      LocalObjectStore(bucketDir),
    );
    await a.libraryDir.create(recursive: true);
    await b.libraryDir.create(recursive: true);
  });

  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await tempRoot.delete(recursive: true);
  });

  Future<String> writeEpub(String name) async {
    final f = File('${tempRoot.path}/$name');
    await f.writeAsBytes(buildEpub());
    return f.path;
  }

  test('收藏状态同步到新设备，取消收藏也同步', () async {
    final src = await writeEpub('favorite.epub');
    final book = await a.importBook(src);
    await a.books.setFavorite(book.id, true);
    expect((await a.sync.syncNow()).ok, isTrue);
    expect((await b.sync.syncNow()).ok, isTrue);
    expect((await b.books.getById(book.id))!.isFavorite, isTrue);
    await a.books.setFavorite(book.id, false);
    expect((await a.sync.syncNow()).ok, isTrue);
    expect((await b.sync.syncNow()).ok, isTrue);
    expect((await b.books.getById(book.id))!.isFavorite, isFalse);
  });

  test('覆盖导入同步新书源，并修复已合并旧书源的设备', () async {
    final original = File('${tempRoot.path}/old.txt');
    final replacement = File('${tempRoot.path}/new.txt');
    await original.writeAsString('旧占位正文');
    await replacement.writeAsString('新正文内容' * 300);
    final book = await a.importBook(original.path);
    await a.sync.syncNow();
    await b.sync.syncNow();
    expect(await b.sync.ensureBookFileLocal(book.id), isTrue);
    final old = (await b.books.getById(book.id))!;
    final result = await a.books.replaceBookContent(book.id, replacement.path);
    final updated = result.when(
      ok: (value) => value,
      failure: (e) => throw StateError('$e'),
    );
    await a.sync.syncNow();
    await b.sync.syncNow();
    var received = (await b.books.getById(book.id))!;
    expect(received.fileSha256, updated.fileSha256);
    expect(received.fileSize, updated.fileSize);
    expect(await b.sync.ensureBookFileLocal(book.id), isTrue);
    expect(
      await File(received.filePath).readAsString(),
      await replacement.readAsString(),
    );

    // 模拟旧版本已经处理了更新操作，却保留旧书源字段。
    await (b.db.update(
      b.db.books,
    )..where((row) => row.id.equals(book.id))).write(
      BooksCompanion(
        fileSha256: Value(old.fileSha256),
        fileSize: Value(old.fileSize),
        filePath: Value(old.filePath),
      ),
    );
    await b.db.customStatement(
      "DELETE FROM sync_state WHERE key = 'sync.contentRepairV1'",
    );
    await b.sync.syncNow();
    received = (await b.books.getById(book.id))!;
    expect(received.fileSha256, updated.fileSha256);
    expect(received.fileSize, updated.fileSize);
    expect(await b.sync.ensureBookFileLocal(book.id), isTrue);
    expect(
      await File(received.filePath).readAsString(),
      await replacement.readAsString(),
    );
  });

  test('书籍 + 进度 + 标注 + 书签全链路同步到另一台设备', () async {
    final src = await writeEpub('book.epub');
    final book = await a.importBook(src);
    await a.progress.saveProgress(
      bookId: book.id,
      locator: '{"v":1,"cfi":"epubcfi(/6/2!/4/2/1:0)","percent":0.2}',
      percent: 0.2,
    );
    final ann = await a.annotations.addHighlight(
      bookId: book.id,
      cfiRange: 'epubcfi(/6/2!/4/2,/1:0,/1:20)',
      color: AnnotationColor.green,
      quotedText: '山川湖海',
    );
    await a.annotations.setNote(ann.id, '好句');
    await a.annotations.addBookmark(
      bookId: book.id,
      locatorJson: '{"v":1,"cfi":"epubcfi(/6/2!/4:0)"}',
    );

    // A 推送
    final pushA = await a.sync.syncNow();
    expect(pushA.ok, isTrue, reason: pushA.error);
    // book + progress + annotation(add) + annotation(setNote) + bookmark
    expect(pushA.pushed, 5);
    // 书源文件已进桶
    final blobs = await bucketDir
        .list(recursive: true)
        .where((e) => e.path.endsWith('.epub'))
        .toList();
    expect(blobs, hasLength(1));
    // 封面也会进桶（按书 id），不依赖书源文件的 sha256
    expect(
      await a.store.get('spaces/test-space/covers/${book.id}.jpg'),
      isNotNull,
    );

    // B 拉取：纯按书分片合并，1 本书只拉 1 个分片文件
    final pullB = await b.sync.syncNow();
    expect(pullB.ok, isTrue, reason: pullB.error);
    expect(pullB.applied, 1);
    expect(
      Directory('${bucketDir.path}/spaces/test-space/ops').existsSync(),
      isFalse,
    );

    // B 上数据齐全：书籍行 + 封面 + 章节（元数据随分片），但**书源文件按需下载**
    // —— 同步不把书源文件一口气拉下来（v2.30.0）。
    final bBook = await b.books.getById(book.id);
    expect(bBook, isNotNull);
    expect(bBook!.title, book.title);
    expect(await File(bBook.filePath).exists(), isFalse);
    expect(bBook.coverPath, isNotNull);
    expect(await File(bBook.coverPath!).exists(), isTrue);
    expect(
      (await b.books.getChapters(book.id)).length,
      (await a.books.getChapters(book.id)).length,
    );

    // 首次打开（按需）才下载书源文件
    expect(await b.sync.ensureBookFileLocal(book.id), isTrue);
    final withFile = await b.books.getById(book.id);
    expect(await File(withFile!.filePath).exists(), isTrue);

    final bProgress = await b.progress.getProgress(book.id);
    expect(bProgress!.percent, closeTo(0.2, 1e-9));

    final bAnns = await b.annotations.listForBook(book.id);
    expect(bAnns, hasLength(1));
    expect(bAnns.single.quotedText, '山川湖海');
    expect(bAnns.single.note, '好句');
    expect(bAnns.single.color, AnnotationColor.green);

    expect(await b.annotations.listBookmarks(book.id), hasLength(1));
  });

  test('阅读时长（会话）同步到另一台设备：明细合并 + 当日聚合重算', () async {
    final src = await writeEpub('book.epub');
    final book = await a.importBook(src);
    final now = DateTime.now();
    final noon = DateTime(now.year, now.month, now.day, 12);
    await a.stats.recordSession(
      bookId: book.id,
      startedAt: noon.millisecondsSinceEpoch,
      endedAt: noon.add(const Duration(minutes: 12)).millisecondsSinceEpoch,
      charsRead: 1500,
    );

    // A 推送：book + session
    final pushA = await a.sync.syncNow();
    expect(pushA.ok, isTrue, reason: pushA.error);
    expect(pushA.pushed, 2);

    // B 拉取：1 本书只拉 1 个分片文件（含书目与会话）
    final pullB = await b.sync.syncNow();
    expect(pullB.ok, isTrue, reason: pullB.error);
    expect(pullB.applied, 1);

    // B 上会话明细已合并，设备归属保留
    final bSessions = await b.db.select(b.db.readingSessions).get();
    expect(bSessions, hasLength(1));
    expect(bSessions.single.deviceId, a.deviceId);
    expect(bSessions.single.durationMs, 12 * 60 * 1000);

    // B 的当日聚合已重算：单书 + 全书合计
    final day =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final daily = await (b.db.select(
      b.db.dailyStats,
    )..where((r) => r.day.equals(day))).get();
    expect(daily, hasLength(2));
    final perBook = daily.firstWhere((r) => r.bookId == book.id);
    expect(perBook.durationMs, 12 * 60 * 1000);
    final total = daily.firstWhere((r) => r.bookId == '');
    expect(total.durationMs, 12 * 60 * 1000);
    expect(total.sessions, 1);

    // 幂等：B 再同步一遍不重复计数
    await b.sync.syncNow();
    final again = await (b.db.select(
      b.db.dailyStats,
    )..where((r) => r.day.equals(day))).get();
    expect(again.firstWhere((r) => r.bookId == '').durationMs, 12 * 60 * 1000);
    expect(again.firstWhere((r) => r.bookId == '').sessions, 1);
  });

  test('旧分片里的未知会话可合入，重复同步不重复计时', () async {
    final book = await a.importBook(await writeEpub('missed-session.epub'));
    await a.sync.syncNow();
    await b.sync.syncNow();
    final now = DateTime.now().millisecondsSinceEpoch;
    await a.stats.recordSession(
      bookId: book.id,
      startedAt: now - 60000,
      endedAt: now,
      charsRead: 100,
    );
    await a.sync.syncNow();
    expect((await b.sync.syncNow()).ok, isTrue);
    expect(await b.db.select(b.db.readingSessions).get(), hasLength(1));
    expect((await b.stats.overview()).totalDurationMs, 60000);
    await b.sync.syncNow();
    expect((await b.stats.overview()).totalDurationMs, 60000);
  });

  test('两台设备各读一段：合并后当日合计是两段之和', () async {
    final src = await writeEpub('book.epub');
    final book = await a.importBook(src);
    final now = DateTime.now();
    DateTime noonAt(int minute) =>
        DateTime(now.year, now.month, now.day, 12, minute);
    await a.stats.recordSession(
      bookId: book.id,
      startedAt: noonAt(0).millisecondsSinceEpoch,
      endedAt: noonAt(12).millisecondsSinceEpoch,
      charsRead: 1500,
    );
    await a.sync.syncNow();
    await b.sync.syncNow();

    // B 在自己的设备上读了一段，推回 A
    await b.stats.recordSession(
      bookId: book.id,
      startedAt: noonAt(30).millisecondsSinceEpoch,
      endedAt: noonAt(40).millisecondsSinceEpoch,
      charsRead: 900,
    );
    final pushB = await b.sync.syncNow();
    expect(pushB.ok, isTrue, reason: pushB.error);
    expect(pushB.pushed, 1); // 只有 B 自己的会话 op

    await a.sync.syncNow();
    final aDaily = await a.db.select(a.db.dailyStats).get();
    final aTotal = aDaily.firstWhere((r) => r.bookId == '');
    expect(aTotal.durationMs, 22 * 60 * 1000);
    expect(aTotal.sessions, 2);
    final aPerBook = aDaily.firstWhere((r) => r.bookId == book.id);
    expect(aPerBook.durationMs, 22 * 60 * 1000);

    // B 本地也一样：本地会话 + 拉回的会话
    final bTotal = (await b.db.select(b.db.dailyStats).get()).firstWhere(
      (r) => r.bookId == '',
    );
    expect(bTotal.durationMs, 22 * 60 * 1000);
  });

  test('升级补传：旧版本记录的历史会话首次同步时补传到另一台设备', () async {
    final src = await writeEpub('book.epub');
    final book = await a.importBook(src);
    // 模拟旧版本数据：直接插会话行（没有 session op）
    final now = DateTime.now();
    final noon = DateTime(now.year, now.month, now.day, 12);
    await a.db
        .into(a.db.readingSessions)
        .insert(
          ReadingSessionsCompanion.insert(
            id: 'legacy-1',
            bookId: book.id,
            startedAt: noon.millisecondsSinceEpoch,
            endedAt: noon
                .add(const Duration(minutes: 10))
                .millisecondsSinceEpoch,
            durationMs: 10 * 60 * 1000,
            charsRead: const Value(700),
            deviceId: a.deviceId,
          ),
        );

    // A 首次同步：通过分片把历史会话一起上传
    final pushA = await a.sync.syncNow();
    expect(pushA.ok, isTrue, reason: pushA.error);
    expect(pushA.pushed, greaterThanOrEqualTo(1));

    final pullB = await b.sync.syncNow();
    expect(pullB.ok, isTrue, reason: pullB.error);
    final bSessions = await b.db.select(b.db.readingSessions).get();
    expect(bSessions, hasLength(1));
    expect(bSessions.single.id, 'legacy-1');
    final day =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final bDaily = await (b.db.select(
      b.db.dailyStats,
    )..where((r) => r.day.equals(day))).get();
    expect(bDaily.firstWhere((r) => r.bookId == '').durationMs, 10 * 60 * 1000);

    // 置位后不再补传：A 已无待传 op
    final pushA2 = await a.sync.syncNow();
    expect(pushA2.pushed, 0);
  });

  test('幂等：重复同步不再产生新增/重复数据', () async {
    final src = await writeEpub('book.epub');
    final book = await a.importBook(src);
    await a.sync.syncNow();
    await b.sync.syncNow();

    // 双端再同步两轮
    final again1 = await b.sync.syncNow();
    final again2 = await a.sync.syncNow();
    expect(again1.applied, 0);
    expect(again1.skipped, greaterThanOrEqualTo(1));
    expect(again2.applied, 0);

    expect(await b.books.getById(book.id), isNotNull);
    final all = await a.db.select(a.db.books).get();
    expect(all, hasLength(1));
  });

  test('本地有书源与封面、云端缺失时同步会补齐上传', () async {
    final src = await writeEpub('backup.epub');
    final book = await a.importBook(src);
    expect(await a.sync.syncNow().then((r) => r.ok), isTrue);

    final bookKey = 'spaces/test-space/books/${book.fileSha256}.epub';
    final coverKey = 'spaces/test-space/covers/${book.id}.jpg';
    expect(await a.store.get(bookKey), isNotNull);
    expect(await a.store.get(coverKey), isNotNull);

    // 模拟云端备份文件丢失（本地书与封面仍在）
    await a.store.delete(bookKey);
    await a.store.delete(coverKey);

    // 没有新的 sync_ops：全靠本地文件补齐扫描发现缺失。
    final second = await a.sync.syncNow();
    expect(second.ok, isTrue, reason: second.error);
    expect(second.backedUpFiles, 2);
    expect(second.backedUpBytes, greaterThan(0));
    expect(await a.store.get(bookKey), isNotNull);
    expect(await a.store.get(coverKey), isNotNull);

    // 云端已齐全：重复同步不再上传
    final third = await a.sync.syncNow();
    expect(third.backedUpFiles, 0);
  });

  test('远端元数据变化后仍保留本地替换封面', () async {
    final book = await a.importBook(await writeEpub('local-cover.epub'));
    await a.sync.syncNow();
    await b.sync.syncNow();
    final local = (await b.books.getById(book.id))!;
    await b.books.replaceCover(local, [1, 2, 3]);
    final path = (await b.books.getById(book.id))!.coverPath!;
    await a.books.updateBookMeta(book.id, title: '远端书名');
    await a.sync.syncNow();
    expect((await b.sync.syncNow()).ok, isTrue);
    final merged = (await b.books.getById(book.id))!;
    expect(merged.title, '远端书名');
    expect(merged.coverPath, path);
    expect(await File(path).readAsBytes(), [1, 2, 3]);
  });

  test('本地封面文件丢失时，同步会从云端补回', () async {
    final src = await writeEpub('cover.epub');
    final book = await a.importBook(src);
    await a.sync.syncNow();
    await b.sync.syncNow();

    final before = await b.books.getById(book.id);
    expect(before!.coverPath, isNotNull);
    final cover = File(before.coverPath!);
    expect(await cover.exists(), isTrue);
    await cover.delete();

    final result = await b.sync.syncNow();
    expect(result.ok, isTrue, reason: result.error);
    final after = await b.books.getById(book.id);
    expect(after!.coverPath, isNotNull);
    expect(await File(after.coverPath!).exists(), isTrue);
  });

  test('进度冲突：当前进度 LWW，最远进度取 max 永不回退', () async {
    final src = await writeEpub('book.epub');
    final book = await a.importBook(src);
    await a.sync.syncNow();
    await b.sync.syncNow();

    // A 读到 0.8（最远 0.8）
    await a.progress.saveProgress(
      bookId: book.id,
      locator: '{"v":1,"cfi":"epubcfi(/6/2!/4/2,/1:800)"}',
      percent: 0.8,
    );
    await a.sync.syncNow();

    // B 只读到 0.3（更晚的 HLC）
    await b.progress.saveProgress(
      bookId: book.id,
      locator: '{"v":1,"cfi":"epubcfi(/6/2!/4/2,/1:300)"}',
      percent: 0.3,
    );
    await b.sync.syncNow(); // B 拉 A（0.8 更早？A 先写，HLC 更早）

    // A 拉 B：当前进度应变为 B 的 0.3（LWW），但最远仍 0.8
    await a.sync.syncNow();
    final merged = await a.progress.getProgress(book.id);
    expect(merged!.percent, closeTo(0.3, 1e-9));
    expect(merged.furthestPercent, closeTo(0.8, 1e-9));
  });

  test('标注删除墓碑传播：另一设备删除后本设备列表不再显示', () async {
    final src = await writeEpub('book.epub');
    final book = await a.importBook(src);
    final ann = await a.annotations.addHighlight(
      bookId: book.id,
      cfiRange: 'epubcfi(/6/2!/4/2,/1:0,/1:20)',
      color: AnnotationColor.blue,
      quotedText: '日月星辰',
    );
    await a.sync.syncNow();
    await b.sync.syncNow();
    expect(await b.annotations.listForBook(book.id), hasLength(1));

    // B 侧删除并同步
    await b.annotations.remove(ann.id);
    await b.sync.syncNow();
    // A 拉取墓碑
    await a.sync.syncNow();

    expect(await a.annotations.listForBook(book.id), isEmpty);
    final row = await a.db.annotationDao.getById(ann.id);
    expect(row.deletedAt, isNotNull);
  });

  test('标注 LWW：后写覆盖先写（同一条 id 笔记更新）', () async {
    final src = await writeEpub('book.epub');
    final book = await a.importBook(src);
    final ann = await a.annotations.addHighlight(
      bookId: book.id,
      cfiRange: 'epubcfi(/6/2!/4/2,/1:0,/1:20)',
      color: AnnotationColor.yellow,
      quotedText: '天地玄黄',
    );
    await a.sync.syncNow();
    await b.sync.syncNow();

    // B 更新笔记（HLC 更晚），A 也更新颜色（更晚）
    await b.annotations.setNote(ann.id, 'B 的笔记');
    await b.sync.syncNow();
    await a.annotations.setColor(ann.id, AnnotationColor.rose);
    await a.sync.syncNow(); // A 先拉到 B 的笔记（更早），再被自己的 setColor 影响

    // B 拉 A 的最新
    await b.sync.syncNow();
    final onB = (await b.annotations.listForBook(book.id)).single;
    // 颜色以 A 的最新为准；笔记保留 B 的（A 的更新未携带 note 变更语义，
    // 实际以整行 LWW 为准，这里断言最终状态稳定不丢）
    expect(onB.color, AnnotationColor.rose);
  });

  test('status 反映待上传数与上次同步时间', () async {
    final src = await writeEpub('book.epub');
    await a.importBook(src);
    final before = await a.sync.status();
    expect(before.pendingOps, greaterThan(0));
    expect(before.lastSyncAt, isNull);

    await a.sync.syncNow();
    final after = await a.sync.status();
    expect(after.pendingOps, 0);
    expect(after.lastSyncAt, isNotNull);
    expect(after.deviceId, 'deviceA1');
    expect(after.spaceId, 'test-space');
  });

  test('本地存储：put/get/list/delete 与路径安全', () async {
    final store = LocalObjectStore(Directory('${tempRoot.path}/store'));
    await store.put('a/b/c.json', [1, 2, 3]);
    expect(await store.get('a/b/c.json'), [1, 2, 3]);
    expect(await store.exists('a/b/c.json'), isTrue);
    expect(await store.get('a/b/missing.json'), isNull);
    expect(await store.exists('a/b/missing.json'), isFalse);
    expect(await store.list('a/'), ['a/b/c.json']);
    await store.delete('a/b/c.json');
    expect(await store.list('a/'), isEmpty);
    expect(await store.exists('a/b/c.json'), isFalse);
    // 路径穿越被隔离在桶内（'..' 段转义成 %2E%2E，不会写到桶外）
    await store.put('../escape.txt', [9]);
    expect(Directory('${tempRoot.path}/escape.txt').existsSync(), isFalse);
    expect(await store.list(''), contains('%2E%2E/escape.txt'));
    // 转义后的对象仍可按原 key 读回
    expect(await store.get('../escape.txt'), [9]);
  });

  test('Book JSON 往返一致（payload 契约）', () async {
    final src = await writeEpub('book.epub');
    final book = await a.importBook(src);
    final back = bookFromJson(bookToJson(book));
    expect(back.id, book.id);
    expect(back.title, book.title);
    expect(back.fileSha256, book.fileSha256);
  });

  group('书源缓存（清除本地 → 阅读时从同步库拉回）', () {
    test('上传 / 备份查询 / 拉回', () async {
      final src = await writeEpub('book.epub');
      final book = await a.importBook(src);

      // 导入只写 sync_ops，还没推送：备份尚不在桶里
      expect(await a.sync.isBookBackedUp(book.id), isFalse);

      // 清缓存前的「确保备份」：立即上传
      expect(await a.sync.uploadBookBlobNow(book.id), isTrue);
      expect(await a.sync.isBookBackedUp(book.id), isTrue);

      // 删除本地文件 → ensure 拉回 → 文件恢复且可重复调用
      final f = File(book.filePath);
      expect(await f.exists(), isTrue);
      await f.delete();
      expect(await a.sync.ensureBookFileLocal(book.id), isTrue);
      expect(await f.exists(), isTrue);
      expect(await a.sync.ensureBookFileLocal(book.id), isTrue);
    });

    test('未备份且本地缺失：ensure 返回 false 不抛异常', () async {
      final src = await writeEpub('book.epub');
      final book = await a.importBook(src);
      await File(book.filePath).delete();
      expect(await a.sync.isBookBackedUp(book.id), isFalse);
      expect(await a.sync.ensureBookFileLocal(book.id), isFalse);
    });

    test('新设备同步只拉书籍元数据，书源文件按需下载（v2.30.0）', () async {
      final src = await writeEpub('book.epub');
      final book = await a.importBook(src);
      await a.sync.syncNow();
      await b.sync.syncNow();

      // 同步后：书在架子上、有目录，但书源文件没落地
      final pulled = await b.books.getById(book.id);
      expect(pulled, isNotNull);
      expect(await File(pulled!.filePath).exists(), isFalse);
      expect(await b.books.getChapters(book.id), isNotEmpty);

      // 首次打开才下载，并落到本机计划路径
      expect(await b.sync.ensureBookFileLocal(book.id), isTrue);
      final withFile = await b.books.getById(book.id);
      expect(withFile!.filePath, pulled.filePath);
      expect(await File(withFile.filePath).exists(), isTrue);
      expect(
        await File(withFile.filePath).length(),
        (await File(book.filePath).length()),
      );
    });

    test('清除缓存只删本地书源：封面、数据库、云端都保留', () async {
      final src = await writeEpub('cache.epub');
      final book = await a.importBook(src);
      await a.sync.syncNow();

      final file = File(book.filePath);
      final cover = File(book.coverPath!);
      final bookKey = 'spaces/test-space/books/${book.fileSha256}.epub';
      final coverKey = 'spaces/test-space/covers/${book.id}.jpg';
      expect(await file.exists(), isTrue);
      expect(await cover.exists(), isTrue);

      expect(await a.sync.clearLocalBookCache(book.id), isTrue);
      // 书源没了，封面还在
      expect(await file.exists(), isFalse);
      expect(await cover.exists(), isTrue);
      // 数据库记录和云端对象都保留
      expect(await a.books.getById(book.id), isNotNull);
      expect(await a.store.exists(bookKey), isTrue);
      expect(await a.store.exists(coverKey), isTrue);
      // 下次打开自动拉回
      expect(await a.sync.ensureBookFileLocal(book.id), isTrue);
      expect(await file.exists(), isTrue);
    });

    test('没有云端备份时不清除本地文件', () async {
      final src = await writeEpub('nobackup.epub');
      final book = await a.importBook(src);
      // 本地文件先丢了：无法上传备份，清除必须失败且不抛异常。
      await File(book.filePath).delete();
      expect(await a.sync.clearLocalBookCache(book.id), isFalse);
    });

    test('删除书籍时云端书源、封面与分片一起删除', () async {
      final src = await writeEpub('delete.epub');
      final book = await a.importBook(src);
      await a.sync.syncNow();

      final bookKey = 'spaces/test-space/books/${book.fileSha256}.epub';
      final coverKey = 'spaces/test-space/covers/${book.id}.jpg';
      final shardKey = 'shards/${book.id}.json';
      expect(await a.store.exists(bookKey), isTrue);
      expect(await a.store.exists(coverKey), isTrue);
      expect(await a.store.exists(shardKey), isTrue);

      await a.books.deleteBook(book.id, deleteAnnotations: true);
      // 本地文件已删；云端等下次同步推送墓碑时清理
      expect(await a.store.exists(bookKey), isTrue);
      await a.sync.syncNow();
      expect(await a.store.exists(bookKey), isFalse);
      expect(await a.store.exists(coverKey), isFalse);
      expect(await a.store.exists(shardKey), isFalse);

      // 不会因为「补齐本地文件」或空分片被重新传回来
      await a.sync.syncNow();
      expect(await a.store.exists(bookKey), isFalse);
      expect(await a.store.exists(coverKey), isFalse);
      expect(await a.store.exists(shardKey), isFalse);
    });

    test('删除墓碑传播：另一台设备同步后也移除书籍', () async {
      final src = await writeEpub('tombstone.epub');
      final book = await a.importBook(src);
      await a.sync.syncNow();
      await b.sync.syncNow();
      expect(await b.books.getById(book.id), isNotNull);

      await a.books.deleteBook(book.id, deleteAnnotations: true);
      await a.sync.syncNow();

      final pulled = await b.sync.syncNow();
      expect(pulled.ok, isTrue, reason: pulled.error);
      expect(await b.books.getById(book.id), isNull);
    });
  });

  test('增量拉取：水位线之前的旧分片不再重复下载，且不产生 ops/ 目录', () async {
    final src = await writeEpub('incremental.epub');
    final book = await a.importBook(src);
    await a.sync.syncNow();

    // 不再产生零散 ops/ 小文件目录
    final opsDir = Directory('${bucketDir.path}/spaces/test-space/ops');
    expect(opsDir.existsSync(), isFalse);

    // 把桶里分片的文件时间拨回 2 小时前：模拟「这批分片是很久以前同步的」。
    final shardDir = Directory('${bucketDir.path}/shards');
    expect(shardDir.existsSync(), isTrue);
    final oldTime = DateTime.now().subtract(const Duration(hours: 2));
    await for (final entity in shardDir.list()) {
      if (entity is File) await entity.setLastModified(oldTime);
    }

    // B 首次同步：水位线为 0，全量拉取并合并。
    final first = await b.sync.syncNow();
    expect(first.ok, isTrue, reason: first.error);
    expect(first.applied, greaterThanOrEqualTo(1));

    // A 再更新书评，分片修改时间是「现在」。
    await a.books.setPersonalization(book.id, review: '新书评');
    await a.sync.syncNow();

    // B 再次同步：只拉更新了的那一本书分片。
    final second = await b.sync.syncNow();
    expect(second.ok, isTrue, reason: second.error);
    expect(second.applied, 1);
    final pulled = await b.books.getById(book.id);
    expect(pulled!.review, '新书评');
  });

  test('同步进度会报出正在同步的书名（不是只报阶段）', () async {
    final src = await writeEpub('progress.epub');
    final book = await a.importBook(src);
    final labels = <String>[];
    await a.sync.syncNow(onProgress: (p) => labels.add(p.label));
    await b.sync.syncNow(onProgress: (p) => labels.add(p.label));

    expect(labels, isNotEmpty);
    // 至少一条带书名：上传 / 下载 / 备份任一步都要能看出是哪本书。
    expect(labels.any((l) => l.contains(book.title)), isTrue);
    expect(labels.any((l) => l.startsWith('正在')), isTrue);
  });

  test('分片增量：上次同步之后没改过的书不再下载分片', () async {
    final s1 = await writeEpub('shard-a.epub');
    final book1 = await a.importBook(s1);
    // 第二本书内容不同（去掉封面）：否则 sha256 相同会被判重复。
    final s2 = File('${tempRoot.path}/shard-b.epub');
    await s2.writeAsBytes(buildEpub(withCover: false));
    await a.importBook(s2.path);
    await a.sync.syncNow();
    await b.sync.syncNow(); // B 首次全量拉一遍

    // 把云端分片时间拨到 1 小时前：B 的水位线仍在「现在」，这些旧分片应被跳过。
    final shardDir = Directory('${bucketDir.path}/shards');
    final past = DateTime.now().subtract(const Duration(hours: 1));
    await for (final e in shardDir.list()) {
      if (e is File) await e.setLastModified(past);
    }
    b.store.readKeys.clear();
    final idle = await b.sync.syncNow();
    expect(idle.ok, isTrue, reason: idle.error);
    expect(b.store.readKeys.where((k) => k.startsWith('shards/')), isEmpty);

    // A 只读了 book1：同步后 B 只该拉这一本书的分片。
    await a.progress.saveProgress(
      bookId: book1.id,
      locator: '{"v":1,"cfi":"epubcfi(/6/2!/4/2/1:0)","percent":0.3}',
      percent: 0.3,
    );
    await a.sync.syncNow();
    b.store.readKeys.clear();
    final pulled = await b.sync.syncNow();
    expect(pulled.ok, isTrue, reason: pulled.error);
    final shardReads = b.store.readKeys
        .where((k) => k.startsWith('shards/'))
        .toList();
    expect(shardReads, hasLength(1));
    expect(shardReads.single, contains(book1.id));
    expect(pulled.applied, greaterThanOrEqualTo(1));
  });

  test('已知 op 不再重复下载：再次同步不读 ops/', () async {
    final src = await writeEpub('known-ops.epub');
    await a.importBook(src);
    await a.sync.syncNow();
    await b.sync.syncNow();

    b.store.readKeys.clear();
    final again = await b.sync.syncNow();
    expect(again.ok, isTrue, reason: again.error);
    expect(
      b.store.readKeys.where((k) => k.startsWith('spaces/test-space/ops/')),
      isEmpty,
      reason: '已应用过的 op 应按 key 直接跳过，不再下载',
    );
  });

  test('只拉远端改动时，不重新上传对应分片', () async {
    final src = await writeEpub('no-reupload.epub');
    final book = await a.importBook(src);
    await a.sync.syncNow();
    await b.sync.syncNow();

    await a.progress.saveProgress(
      bookId: book.id,
      locator: '{"v":1,"cfi":"epubcfi(/6/2!/4/2/1:0)","percent":0.4}',
      percent: 0.4,
    );
    await a.sync.syncNow();
    b.store.putKeys.clear();
    final pulledB = await b.sync.syncNow();
    expect(pulledB.ok, isTrue, reason: pulledB.error);
    expect(
      b.store.putKeys.where((k) => k.startsWith('shards/')),
      isEmpty,
      reason: 'B 只是拉取，不应把 A 上传的分片再传一遍',
    );
    expect(
      b.store.putKeys.where((k) => k.startsWith('spaces/test-space/ops/')),
      isEmpty,
    );
  });

  group('P0 数据可靠性与同步安全回归', () {
    test('单本分片 PUT 失败：不标已同步、如实报失败，重启重试只补传失败项', () async {
      final s1 = await writeEpub('partial-1.epub');
      final book1 = await a.importBook(s1);
      final s2 = File('${tempRoot.path}/partial-2.epub');
      await s2.writeAsBytes(buildEpub(withCover: false));
      final book2 = await a.importBook(s2.path);

      final faulty = _FaultyObjectStore(a.store);
      faulty.failPutKeys.add('shards/${book2.id}.json');
      final syncA = SyncRepositoryImpl(
        db: a.db,
        store: faulty,
        spaceId: 'test-space',
        deviceId: a.deviceId,
        libraryDir: a.libraryDir,
        hlcClock: a.clock,
      );

      final res = await syncA.syncNow();
      expect(res.failed, 1);
      expect(res.dbError, isNotNull);
      expect(res.pushed, greaterThanOrEqualTo(1));
      expect(await syncA.pendingShardBooks(), [book2.id]);
      expect(await a.store.exists('shards/${book1.id}.json'), isTrue);
      expect(await a.store.exists('shards/${book2.id}.json'), isFalse);

      // 模拟重启后网络恢复：新建 SyncRepositoryImpl，仅补传失败的 book2。
      faulty.failPutKeys.clear();
      faulty.putKeys.clear();
      final restartedSync = SyncRepositoryImpl(
        db: a.db,
        store: faulty,
        spaceId: 'test-space',
        deviceId: a.deviceId,
        libraryDir: a.libraryDir,
        hlcClock: a.clock,
      );
      final retry = await restartedSync.syncNow();
      expect(retry.ok, isTrue, reason: retry.error);
      expect(retry.failed, 0);
      expect(await restartedSync.pendingShardBooks(), isEmpty);
      expect(
        faulty.putKeys.where((k) => k.startsWith('shards/')).toList(),
        ['shards/${book2.id}.json'],
      );
    });

    test('tombstones.json 读取超时时禁止覆盖远端删除清单', () async {
      final s1 = await writeEpub('tomb-remote.epub');
      final book1 = await a.importBook(s1);
      final s2 = File('${tempRoot.path}/tomb-local.epub');
      await s2.writeAsBytes(buildEpub(withCover: false));
      final book2 = await a.importBook(s2.path);
      await a.sync.syncNow();
      await b.sync.syncNow();

      // 远端已有 book1 的删除墓碑。
      await b.books.deleteBook(book1.id, deleteAnnotations: true);
      await b.sync.syncNow();
      final tombKey = 'spaces/test-space/tombstones.json';
      final beforeRaw = await a.store.get(tombKey);
      expect(beforeRaw, isNotNull);

      // A 删除 book2，但读取 tombstones.json 超时（PUT 仍可用）。
      await a.books.deleteBook(book2.id, deleteAnnotations: true);
      final faulty = _FaultyObjectStore(a.store);
      faulty.failGetKeys.add(tombKey);
      final syncA = SyncRepositoryImpl(
        db: a.db,
        store: faulty,
        spaceId: 'test-space',
        deviceId: a.deviceId,
        libraryDir: a.libraryDir,
        hlcClock: a.clock,
      );

      final blocked = await syncA.syncNow();
      expect(blocked.ok, isFalse);
      expect(faulty.putKeys, isNot(contains(tombKey)));
      expect(await a.store.get(tombKey), beforeRaw);
      expect((await syncA.status()).pendingOps, greaterThan(0));

      // 网络恢复后重试：双端墓碑完整合并。
      faulty.failGetKeys.clear();
      final recovered = await syncA.syncNow();
      expect(recovered.ok, isTrue, reason: recovered.error);
      final afterDecoded =
          jsonDecode(utf8.decode((await a.store.get(tombKey))!)) as Map;
      final books = afterDecoded['books'] as Map;
      expect(books.keys, containsAll([book1.id, book2.id]));
    });

    test('分片 GET 超时（PUT 可用）不得用本地旧数据覆盖云端新笔记，恢复后合并双端', () async {
      final src = await writeEpub('shard-timeout.epub');
      final book = await a.importBook(src);
      await a.sync.syncNow();
      await b.sync.syncNow();

      // B 添加远端新划线并上传到云端。
      await b.annotations.addHighlight(
        bookId: book.id,
        cfiRange: 'epubcfi(/6/2!/4/2/1:0)',
        color: AnnotationColor.green,
        quotedText: '云端新笔记',
      );
      await b.sync.syncNow();
      final shardKey = 'shards/${book.id}.json';
      final cloudBefore = await a.store.get(shardKey);
      expect(cloudBefore, isNotNull);

      // A 本地也新增一条划线，但 GET 分片超时（PUT 仍可用）。
      await a.annotations.addHighlight(
        bookId: book.id,
        cfiRange: 'epubcfi(/6/2!/4/4/1:0)',
        color: AnnotationColor.yellow,
        quotedText: '本地新笔记',
      );
      final faulty = _FaultyObjectStore(a.store);
      faulty.failGetKeys.add(shardKey);
      final syncA = SyncRepositoryImpl(
        db: a.db,
        store: faulty,
        spaceId: 'test-space',
        deviceId: a.deviceId,
        libraryDir: a.libraryDir,
        hlcClock: a.clock,
      );

      final blocked = await syncA.syncNow();
      expect(blocked.failed, 1);
      expect(blocked.dbError, isNotNull);
      expect(faulty.putKeys, isNot(contains(shardKey)));
      expect(await a.store.get(shardKey), cloudBefore);
      expect(await syncA.pendingShardBooks(), [book.id]);

      // 恢复后重试：双端划线都保留。
      faulty.failGetKeys.clear();
      final recovered = await syncA.syncNow();
      expect(recovered.ok, isTrue, reason: recovered.error);
      expect(recovered.failed, 0);
      final merged = await a.annotations.listForBook(book.id);
      expect(
        merged.map((e) => e.quotedText),
        containsAll(['云端新笔记', '本地新笔记']),
      );
      await b.sync.syncNow();
      final mergedB = await b.annotations.listForBook(book.id);
      expect(
        mergedB.map((e) => e.quotedText),
        containsAll(['云端新笔记', '本地新笔记']),
      );
    });

    test('删书选择保留笔记：本地笔记可见、同步对端不删笔记、重导同书恢复关联', () async {
      final src = await writeEpub('keep-notes.epub');
      final book = await a.importBook(src);
      await a.annotations.addHighlight(
        bookId: book.id,
        cfiRange: 'epubcfi(/6/2!/4/2/1:0)',
        color: AnnotationColor.blue,
        quotedText: '一定要保留的划线',
      );
      await a.annotations.addBookmark(
        bookId: book.id,
        locatorJson: '{"chapterIndex":0}',
        label: '重要书签',
      );
      await a.sync.syncNow();
      await b.sync.syncNow();

      // A 选择「删除书籍（保留笔记）」。
      await a.books.deleteBook(book.id, deleteAnnotations: false);
      expect(await a.books.watchShelf().first, isEmpty);
      final archivedA = await a.books.watchArchivedForNotes().first;
      expect(archivedA.map((e) => e.book.id), [book.id]);
      expect(
        (await a.annotations.listForBook(book.id)).map((e) => e.quotedText),
        ['一定要保留的划线'],
      );
      expect(
        (await a.annotations.listBookmarks(book.id)).map((e) => e.label),
        ['重要书签'],
      );

      // 同步到对端 B：书从 B 书架消失，但 B 仍保留归档书目与全部笔记/书签，且不写墓碑。
      final push = await a.sync.syncNow();
      expect(push.ok, isTrue, reason: push.error);
      expect(await a.store.exists('spaces/test-space/tombstones.json'), isFalse);
      final pull = await b.sync.syncNow();
      expect(pull.ok, isTrue, reason: pull.error);
      expect(await b.books.watchShelf().first, isEmpty);
      final archivedB = await b.books.watchArchivedForNotes().first;
      expect(archivedB.map((e) => e.book.id), [book.id]);
      expect(
        (await b.annotations.listForBook(book.id)).map((e) => e.quotedText),
        ['一定要保留的划线'],
      );
      expect(
        (await b.annotations.listBookmarks(book.id)).map((e) => e.label),
        ['重要书签'],
      );

      // 重新导入同一本书：复用原 book.id，重新回到书架并自动关联原笔记。
      final reimported = await a.importBook(src);
      expect(reimported.id, book.id);
      expect(reimported.deletedAt, isNull);
      expect(reimported.isArchived, isFalse);
      expect((await a.books.watchShelf().first).map((e) => e.book.id), [book.id]);
      expect(
        (await a.annotations.listForBook(reimported.id)).map((e) => e.quotedText),
        ['一定要保留的划线'],
      );
    });
  });

  group('下载完整性、清缓存校验与换源索引失效', () {
    test('下载截断或损坏对象时不覆盖本地好副本、不留 .tmp 且恢复后可重试', () async {
      final src = File('${tempRoot.path}/integrity.txt');
      final originalContent = '完整正文内容' * 120;
      await src.writeAsString(originalContent);
      final book = await a.importBook(src.path);
      expect((await a.sync.syncNow()).ok, isTrue);

      final blobKey = 'spaces/test-space/books/${book.fileSha256}.epub';
      final goodBytes = (await a.store.get(blobKey))!;
      final localFile = File(book.filePath);

      // 1) 远端对象被截断且本地已有好副本（模拟异常大小触发校验路径）
      await a.store.put(blobKey, goodBytes.sublist(0, 10));
      // 清空本地文件后下载截断对象：应返回 false 且不留下 .tmp 或空文件
      await localFile.delete();
      expect(await a.sync.ensureBookFileLocal(book.id), isFalse);
      expect(await localFile.exists(), isFalse);
      expect(await File('${localFile.path}.tmp').exists(), isFalse);

      // 2) 远端对象同大小但内容损坏（SHA-256 不匹配）：保留本地好副本
      final corrupted = List<int>.from(goodBytes);
      corrupted[0] = (corrupted[0] + 1) & 0xFF;
      await a.store.put(blobKey, corrupted);
      await localFile.writeAsString('truncated');
      expect(await a.sync.ensureBookFileLocal(book.id), isFalse);
      expect(await localFile.readAsString(), 'truncated');
      expect(await File('${localFile.path}.tmp').exists(), isFalse);

      // 3) 远端对象恢复后重新下载：原子替换成功
      await a.store.put(blobKey, goodBytes);
      expect(await a.sync.ensureBookFileLocal(book.id), isTrue);
      expect(await localFile.readAsString(), originalContent);
      expect(await File('${localFile.path}.tmp').exists(), isFalse);
    });

    test('清缓存前校验远端备份大小与摘要，不匹配时保留本地有效副本', () async {
      final src = File('${tempRoot.path}/cache_guard.txt');
      final content = '需要被安全保护的正文' * 80;
      await src.writeAsString(content);
      final book = await a.importBook(src.path);
      expect((await a.sync.syncNow()).ok, isTrue);

      final blobKey = 'spaces/test-space/books/${book.fileSha256}.epub';
      final goodBytes = (await a.store.get(blobKey))!;
      final localFile = File(book.filePath);

      // 远端截断：拒绝删除本地有效副本
      await a.store.put(blobKey, goodBytes.sublist(0, 12));
      expect(await a.sync.clearLocalBookCache(book.id), isFalse);
      expect(await localFile.exists(), isTrue);
      expect(await localFile.readAsString(), content);

      // 远端同大小损坏：拒绝删除本地有效副本
      final corrupted = List<int>.from(goodBytes);
      corrupted[corrupted.length - 1] =
          (corrupted[corrupted.length - 1] ^ 0xFF);
      await a.store.put(blobKey, corrupted);
      expect(await a.sync.clearLocalBookCache(book.id), isFalse);
      expect(await localFile.exists(), isTrue);

      // 恢复正确远端对象后，清缓存成功
      await a.store.put(blobKey, goodBytes);
      expect(await a.sync.clearLocalBookCache(book.id), isTrue);
      expect(await localFile.exists(), isFalse);
    });

    test('远端换源更新书源哈希时自动清理旧全文索引', () async {
      final oldFile = File('${tempRoot.path}/fts_old.txt');
      final newFile = File('${tempRoot.path}/fts_new.txt');
      await oldFile.writeAsString('独有旧关键词内容甲乙丙丁');
      await newFile.writeAsString('独有新关键词内容戊己庚辛');

      final book = await a.importBook(oldFile.path);
      expect((await a.sync.syncNow()).ok, isTrue);
      expect((await b.sync.syncNow()).ok, isTrue);

      // 在设备 B 写入旧版本全文索引
      await b.db.customInsert(
        'INSERT INTO book_fts(book_id, chapter_idx, href, title, body) '
        'VALUES(?, 0, ?, ?, ?)',
        variables: [
          Variable.withString(book.id),
          Variable.withString('plain:0'),
          Variable.withString('旧章'),
          Variable.withString('独有旧关键词内容甲乙丙丁'),
        ],
      );
      final beforeCount = await b.db
          .customSelect(
            'SELECT COUNT(*) AS n FROM book_fts WHERE book_id = ?',
            variables: [Variable.withString(book.id)],
          )
          .getSingle();
      expect(beforeCount.data['n'], 1);

      // 设备 A 覆盖导入新书源并同步到设备 B
      final replaced = await a.books.replaceBookContent(book.id, newFile.path);
      expect(
        replaced.when(ok: (_) => true, failure: (_) => false),
        isTrue,
      );
      expect((await a.sync.syncNow()).ok, isTrue);
      expect((await b.sync.syncNow()).ok, isTrue);

      final afterCount = await b.db
          .customSelect(
            'SELECT COUNT(*) AS n FROM book_fts WHERE book_id = ?',
            variables: [Variable.withString(book.id)],
          )
          .getSingle();
      expect(afterCount.data['n'], 0);
    });
  });
}
