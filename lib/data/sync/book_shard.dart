/// 每本书的数据分片（同步用）：把一本书相关的行导出成单个 JSON 文件，
/// 按书增量拉取、按条目 HLC / 会话 ID 无损合并后再上传。
///
/// 一本书 = 云端一个文件 `shards/<bookId>.json`（包含书目、目录、进度、
/// 标注、书签、阅读会话），不再产生零散的 `ops/*.json` 小文件。
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/db/app_database.dart';

/// 分片格式版本（以后加字段时用来迁移）。
const int kBookShardSchema = 1;

/// 每本书涉及的表 → 取该书的列名。
///
/// `chapters` 也随分片走：书籍按需下载（v2.30.0）后，新设备没有书源文件
/// 也能先看到目录与章节数，不用等首次打开。分片只含章节元数据（标题/href/
/// 偏移），不含正文。
const Map<String, String> _shardTables = {
  'books': 'id',
  'chapters': 'book_id',
  'reading_progress': 'book_id',
  'annotations': 'book_id',
  'bookmarks': 'book_id',
  'reading_sessions': 'book_id',
};

/// 单本书分片合并结果。
class BookShardMergeResult {
  const BookShardMergeResult({
    this.changed = false,
    this.sessionsAdded = false,
    this.contentChanged = false,
    this.isNewBook = false,
  });

  /// 本地数据库是否有任意变更。
  final bool changed;

  /// 是否合入了新的阅读会话（用于通知统计刷新）。
  final bool sessionsAdded;

  /// 书源内容（`file_sha256`）是否发生变化（需刷新本地文件与目录）。
  final bool contentChanged;

  /// 本机此前是否没有这本书。
  final bool isNewBook;
}

/// 导出 / 合并单本书的数据分片。
class BookShard {
  BookShard._();

  /// 导出一本书的全部本地数据（书本身 + 目录 + 进度 + 标注 + 书签 + 会话）。
  static Future<Map<String, dynamic>> export(
    AppDatabase db,
    String bookId,
  ) async {
    final out = <String, dynamic>{
      'schema': kBookShardSchema,
      'bookId': bookId,
    };
    for (final e in _shardTables.entries) {
      try {
        final rows = await db
            .customSelect(
              'SELECT * FROM ${e.key} WHERE ${e.value} = ?',
              variables: [Variable.withString(bookId)],
            )
            .get();
        out[e.key] = [for (final row in rows) row.data];
      } catch (_) {
        // 表不存在（旧库）时跳过
      }
    }
    return out;
  }

  /// 按实体规则把云端分片无损合并到本地数据库（单事务原子提交）：
  /// - `books`：按 HLC LWW；同 `updated_at` 但 `file_sha256` 不同时做内容修复；
  /// - `chapters`：本地无章节或书源变更时更新；
  /// - `reading_progress`：当前进度按 HLC LWW，`furthest_percent` 取 max 永不回退；
  /// - `annotations` / `bookmarks`：按行 `id` 逐条比对 HLC LWW（含软删墓碑）；
  /// - `reading_sessions`：按会话 `id` 并集去重，新会话自动写入 `daily_stats`。
  static Future<BookShardMergeResult> merge(
    AppDatabase db,
    Map<String, dynamic> shard,
  ) async {
    final bookId = shard['bookId'] as String?;
    if (bookId == null || bookId.isEmpty) {
      return const BookShardMergeResult();
    }

    var changed = false;
    var sessionsAdded = false;
    var contentChanged = false;
    var isNewBook = false;

    await db.transaction(() async {
      // 1) books
      final remoteBooks = _rowsOf(shard['books']);
      if (remoteBooks.isNotEmpty) {
        final remote = Map<String, dynamic>.from(remoteBooks.first);
        final localBook = await db
            .customSelect(
              'SELECT hlc, updated_at, file_sha256, file_path, cover_path '
              'FROM books WHERE id = ?',
              variables: [Variable.withString(bookId)],
            )
            .getSingleOrNull();
        if (localBook == null) {
          // 远端路径属于别的设备，新书落本机时清空，由同步器按本机目录补齐/按需下载。
          remote['file_path'] = '';
          remote['cover_path'] = null;
          await _upsertRow(db, 'books', remote);
          changed = true;
          contentChanged = true;
          isNewBook = true;
        } else {
          final localHlc = localBook.data['hlc'] as String? ?? '';
          final remoteHlc = remote['hlc'] as String? ?? '';
          final localSha = localBook.data['file_sha256'] as String? ?? '';
          final remoteSha = remote['file_sha256'] as String? ?? '';
          final localUpdated = localBook.data['updated_at'] as int? ?? 0;
          final remoteUpdated = (remote['updated_at'] as num?)?.toInt() ?? 0;

          if (_isNewer(remoteHlc, localHlc)) {
            // 封面独立于书源，远端绝对路径不属于本设备。
            remote['cover_path'] = localBook.data['cover_path'];
            if (remoteSha == localSha) {
              // 书源未变：保留本机已存在的路径，避免跨设备路径来回抖动
              final localPath = localBook.data['file_path'] as String?;
              if (localPath != null && localPath.isNotEmpty) {
                remote['file_path'] = localPath;
              }
            } else {
              contentChanged = true;
            }
            await _upsertRow(db, 'books', remote);
            changed = true;
          } else if (remoteUpdated == localUpdated &&
              remoteSha.isNotEmpty &&
              remoteSha != localSha) {
            // 同时间戳但书源 sha 不一致（旧版本覆盖导入修复）
            await db.customStatement(
              'UPDATE books SET file_sha256 = ?, file_size = ?, '
              'chapter_count = ?, word_count = ? WHERE id = ?',
              [
                remoteSha,
                (remote['file_size'] as num?)?.toInt() ?? 0,
                (remote['chapter_count'] as num?)?.toInt() ?? 0,
                (remote['word_count'] as num?)?.toInt() ?? 0,
                bookId,
              ],
            );
            contentChanged = true;
            changed = true;
          }
        }
      }

      // 2) chapters（新书 / 书源更换 / 本机尚无目录行时补齐）
      final remoteChapters = _rowsOf(shard['chapters']);
      if (remoteChapters.isNotEmpty) {
        final chapterCountRow = await db
            .customSelect(
              'SELECT COUNT(*) AS n FROM chapters WHERE book_id = ?',
              variables: [Variable.withString(bookId)],
            )
            .getSingleOrNull();
        final localChapterCount = chapterCountRow?.data['n'] as int? ?? 0;
        if (contentChanged || localChapterCount == 0) {
          await db.customStatement(
            'DELETE FROM chapters WHERE book_id = ?',
            [bookId],
          );
          for (final row in remoteChapters) {
            await _upsertRow(db, 'chapters', row);
          }
          changed = true;
        }
      }

      // 书源哈希/内容更新时清理旧全文索引，确保检索仅命中新版本。
      if (contentChanged) {
        try {
          await db.customStatement('DELETE FROM book_fts WHERE book_id = ?', [
            bookId,
          ]);
        } catch (_) {
          // 旧库没有 FTS 表时忽略
        }
      }

      // 3) reading_progress（LWW + furthest_percent 取 max）
      final remoteProgress = _rowsOf(shard['reading_progress']);
      if (remoteProgress.isNotEmpty) {
        final remote = Map<String, dynamic>.from(remoteProgress.first);
        final localRow = await db
            .customSelect(
              'SELECT hlc, furthest_percent FROM reading_progress WHERE book_id = ?',
              variables: [Variable.withString(bookId)],
            )
            .getSingleOrNull();
        final remoteFurthest =
            (remote['furthest_percent'] as num?)?.toDouble() ?? 0.0;
        if (localRow == null) {
          await _upsertRow(db, 'reading_progress', remote);
          changed = true;
        } else {
          final localHlc = localRow.data['hlc'] as String? ?? '';
          final remoteHlc = remote['hlc'] as String? ?? '';
          final localFurthest =
              (localRow.data['furthest_percent'] as num?)?.toDouble() ?? 0.0;
          final mergedFurthest = math.max(localFurthest, remoteFurthest);
          if (_isNewer(remoteHlc, localHlc)) {
            remote['furthest_percent'] = mergedFurthest;
            await _upsertRow(db, 'reading_progress', remote);
            changed = true;
          } else if (mergedFurthest > localFurthest) {
            await db.customStatement(
              'UPDATE reading_progress SET furthest_percent = ? WHERE book_id = ?',
              [mergedFurthest, bookId],
            );
            changed = true;
          }
        }
      }

      // 4) annotations（逐条按 id + HLC LWW，含 deleted_at 墓碑）
      final remoteAnns = _rowsOf(shard['annotations']);
      if (remoteAnns.isNotEmpty) {
        final localRows = await db
            .customSelect(
              'SELECT id, hlc FROM annotations WHERE book_id = ?',
              variables: [Variable.withString(bookId)],
            )
            .get();
        final localHlcById = {
          for (final r in localRows)
            if (r.data['id'] is String)
              r.data['id'] as String: r.data['hlc'] as String? ?? '',
        };
        for (final row in remoteAnns) {
          final id = row['id'] as String? ?? '';
          if (id.isEmpty) continue;
          final localHlc = localHlcById[id];
          final remoteHlc = row['hlc'] as String? ?? '';
          if (localHlc == null || _isNewer(remoteHlc, localHlc)) {
            await _upsertRow(db, 'annotations', row);
            localHlcById[id] = remoteHlc;
            changed = true;
          }
        }
      }

      // 5) bookmarks（逐条按 id + HLC LWW）
      final remoteBookmarks = _rowsOf(shard['bookmarks']);
      if (remoteBookmarks.isNotEmpty) {
        final localRows = await db
            .customSelect(
              'SELECT id, hlc FROM bookmarks WHERE book_id = ?',
              variables: [Variable.withString(bookId)],
            )
            .get();
        final localHlcById = {
          for (final r in localRows)
            if (r.data['id'] is String)
              r.data['id'] as String: r.data['hlc'] as String? ?? '',
        };
        for (final row in remoteBookmarks) {
          final id = row['id'] as String? ?? '';
          if (id.isEmpty) continue;
          final localHlc = localHlcById[id];
          final remoteHlc = row['hlc'] as String? ?? '';
          if (localHlc == null || _isNewer(remoteHlc, localHlc)) {
            await _upsertRow(db, 'bookmarks', row);
            localHlcById[id] = remoteHlc;
            changed = true;
          }
        }
      }

      // 6) reading_sessions（按会话 id 并集去重，并同步更新 daily_stats）
      final remoteSessions = _rowsOf(shard['reading_sessions']);
      if (remoteSessions.isNotEmpty) {
        final localRows = await db
            .customSelect(
              'SELECT id FROM reading_sessions WHERE book_id = ?',
              variables: [Variable.withString(bookId)],
            )
            .get();
        final existingIds = {
          for (final r in localRows)
            if (r.data['id'] is String) r.data['id'] as String,
        };
        for (final row in remoteSessions) {
          final sid = row['id'] as String? ?? '';
          final startedAt = (row['started_at'] as num?)?.toInt() ?? 0;
          final endedAt = (row['ended_at'] as num?)?.toInt() ?? 0;
          final durationMs = (row['duration_ms'] as num?)?.toInt() ?? 0;
          final charsRead = (row['chars_read'] as num?)?.toInt() ?? 0;
          final devId = row['device_id'] as String? ?? '';
          if (sid.isEmpty ||
              existingIds.contains(sid) ||
              durationMs <= 0 ||
              startedAt <= 0 ||
              endedAt <= startedAt) {
            continue;
          }
          await db.insertSessionWithStats(
            ReadingSessionRow(
              id: sid,
              bookId: bookId,
              startedAt: startedAt,
              endedAt: endedAt,
              durationMs: durationMs,
              charsRead: charsRead < 0 ? 0 : charsRead,
              deviceId: devId,
            ),
          );
          existingIds.add(sid);
          sessionsAdded = true;
          changed = true;
        }
      }
    });

    return BookShardMergeResult(
      changed: changed,
      sessionsAdded: sessionsAdded,
      contentChanged: contentChanged,
      isNewBook: isNewBook,
    );
  }

  /// 应用一个分片（整本覆盖该书的行；分片里没有的表不动）。
  static Future<void> apply(
    AppDatabase db,
    Map<String, dynamic> shard,
  ) async {
    final bookId = shard['bookId'] as String?;
    if (bookId == null || bookId.isEmpty) return;
    for (final e in _shardTables.entries) {
      final rows = _rowsOf(shard[e.key]);
      if (shard[e.key] is! List) continue;
      try {
        await db.customStatement(
          'DELETE FROM ${e.key} WHERE ${e.value} = ?',
          [bookId],
        );
        for (final row in rows) {
          await _upsertRow(db, e.key, row);
        }
      } catch (_) {
        // 单表失败不影响其他表
      }
    }
  }

  /// 只应用分片里的章节表（目录元数据）。
  static Future<void> applyChapters(
    AppDatabase db,
    Map<String, dynamic> shard,
  ) async {
    final bookId = shard['bookId'] as String?;
    final rows = _rowsOf(shard['chapters']);
    if (bookId == null || bookId.isEmpty || rows.isEmpty) return;
    try {
      await db.customStatement(
        'DELETE FROM chapters WHERE book_id = ?',
        [bookId],
      );
      for (final row in rows) {
        await _upsertRow(db, 'chapters', row);
      }
    } catch (_) {
      // 单表失败不影响其他数据
    }
  }

  /// 分片字节（上传前的编码）。
  static Uint8List encode(Map<String, dynamic> shard) =>
      Uint8List.fromList(utf8.encode(jsonEncode(shard)));

  /// 解码对象存储里的分片；坏数据返回 null。
  static Map<String, dynamic>? decode(List<int> bytes) {
    try {
      return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  static List<Map<String, dynamic>> _rowsOf(Object? raw) {
    if (raw is! List) return const <Map<String, dynamic>>[];
    return [
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static Future<void> _upsertRow(
    AppDatabase db,
    String table,
    Map<String, dynamic> row,
  ) async {
    if (row.isEmpty) return;
    final cols = row.keys.toList();
    final sql = 'INSERT OR REPLACE INTO $table '
        '(${cols.join(',')}) VALUES '
        '(${List.filled(cols.length, '?').join(',')})';
    await db.customStatement(sql, [for (final c in cols) row[c]]);
  }

  static bool _isNewer(String remote, String local) =>
      remote.isNotEmpty && remote.compareTo(local) > 0;
}
