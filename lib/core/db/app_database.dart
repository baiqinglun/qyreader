/// 应用数据库（drift）。SQLite 是唯一真相：所有写先落本地，
/// 同事务追加 sync_ops，由后台同步器复制到对象存储。
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'daos/annotation_dao.dart';
import 'daos/book_dao.dart';
import 'daos/progress_dao.dart';
import 'tables.dart';

part 'app_database.g.dart';
part 'session_statistics.dart';

/// 主数据库类。
@DriftDatabase(
  tables: [
    Books,
    Chapters,
    ReadingProgress,
    Annotations,
    Bookmarks,
    ReadingSessions,
    DailyStats,
    SyncOps,
    SyncState,
  ],
  daos: [BookDao, ProgressDao, AnnotationDao, BookmarkDao],
)
class AppDatabase extends _$AppDatabase {
  /// 注入 QueryExecutor（生产用 [openAppDatabase]，测试用 NativeDatabase.memory）。
  AppDatabase(super.e);

  @override
  int get schemaVersion => 10;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createBookFts();
      await _createAiUndo();
    },
    onUpgrade: (m, from, to) async {
      // 迁移纪律：每个版本单独处理，永不删表重建。
      if (from < 8) await _createAiUndo();
      if (from < 2) {
        // v2：book_fts 增加 href 列（检索命中跳转需要章 href）。
        // book_fts 是派生数据（可由书籍文件重建），直接重建安全。
        await customStatement('DROP TABLE IF EXISTS book_fts');
        await _createBookFts();
      }
      if (from < 3) {
        // v3：书籍个人化信息（评分/书评/标签/书架置顶）。
        await m.addColumn(books, books.rating);
        await m.addColumn(books, books.review);
        await m.addColumn(books, books.tags);
        await m.addColumn(books, books.pinnedAt);
      }
      if (from < 4) {
        // v4：书籍分类（单值，书架按分类筛选）。
        await m.addColumn(books, books.category);
      }
      if (from < 5) {
        // v5：阅读状态（未读 / 在读 / 已读 / 弃读）。
        await m.addColumn(books, books.readStatus);
      }
      if (from < 7) {
        await m.addColumn(books, books.isFavorite);
      }
      if (from < 6) {
        // v6：读完时间（微信读书 finishTime）。
        await m.addColumn(books, books.finishedAt);
      }
      if (from < 9) {
        // v9：精排改为按书记忆（原来是全局排版设置、会随主题快照切换）。
        // 旧行默认关；旧的全局开关由启动时的一次性补种搬过来（见
        // BookRepositoryImpl.seedLegacyPreciseTypesetting）。
        await m.addColumn(books, books.preciseTypesetting);
      }
      if (from < 10) await rebuildSessionStatistics();
    },
  );

  Future<void> _createAiUndo() => customStatement(
    'CREATE TABLE IF NOT EXISTS ai_category_undo (book_id TEXT PRIMARY KEY, title TEXT NOT NULL, previous TEXT, applied TEXT NOT NULL)',
  );

  /// 创建 FTS5 全文索引虚拟表。
  Future<void> _createBookFts() async {
    // 中文必须 trigram（unicode61 分词对中文无效）。
    // drift 表模型无法声明虚拟表 tokenizer，用原生 SQL。
    await customStatement(
      'CREATE VIRTUAL TABLE IF NOT EXISTS book_fts USING fts5('
      'book_id UNINDEXED, chapter_idx UNINDEXED, href UNINDEXED, title, body, '
      "tokenize = 'trigram')",
    );
  }
}

/// 用应用支持目录打开生产数据库（后台线程执行 IO）。
AppDatabase openAppDatabase() {
  return AppDatabase(
    LazyDatabase(() async {
      final dir = await getApplicationSupportDirectory();
      final file = File(p.join(dir.path, 'qy_reader.sqlite3'));
      return NativeDatabase.createInBackground(file);
    }),
  );
}
