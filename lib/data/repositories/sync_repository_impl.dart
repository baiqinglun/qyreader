/// 同步引擎：纯「一本书一个文件」分片合并式多设备同步。
///
/// 云端结构：
/// - `shards/<bookId>.json`：每本书唯一的数据文件（书目、目录、进度、标注、
///   书签、阅读会话），不再产生零散的 `ops/*.json` 小文件；
/// - `spaces/<spaceId>/tombstones.json`：单文件记录已删除书籍的墓碑；
/// - `spaces/<spaceId>/books/<sha256>.epub` & `covers/<bookId>.jpg`：按需下载的书源与封面；
/// - `spaces/<spaceId>/fonts|backgrounds|music|themes|goals`：资源与设置同步。
///
/// 合并规则（见 [BookShard.merge]）：
/// - book：按 HLC LWW；同时间戳但 sha 变化时自动修复书源；
/// - progress：locator/percent LWW；furthestPercent 取 max 永不回退；
/// - annotation / bookmark：按行 id 逐条 HLC LWW（含软删墓碑）；
/// - reading_sessions：按会话 id 并集去重，并同步更新 daily_stats。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/db/app_database.dart';
import '../../core/hlc.dart';
import '../../core/stats_revision.dart';
import '../../domain/repositories/sync_repository.dart';
import '../../domain/sync/object_store.dart';
import '../../domain/sync/sync_status.dart';
import '../sync/audio_sync.dart';
import '../sync/background_sync.dart';
import '../sync/book_shard.dart';
import '../sync/font_sync.dart';
import '../sync/goal_sync.dart';
import '../sync/s3_object_store.dart' show describeStoreError;
import '../sync/theme_sync.dart';

/// 同步引擎实现（纯分片合并模式）。
class SyncRepositoryImpl implements SyncRepository {
  /// 构造。
  SyncRepositoryImpl({
    required AppDatabase db,
    required ObjectStore store,
    required String spaceId,
    required String deviceId,
    required Directory libraryDir,
    required HlcClock hlcClock,
  }) : _db = db,
       _store = store,
       _spaceId = spaceId,
       _deviceId = deviceId,
       _libraryDir = libraryDir;

  final AppDatabase _db;
  final ObjectStore _store;
  final String _spaceId;
  final String _deviceId;
  final Directory _libraryDir;

  static const String _kLastSyncAt = 'sync.lastAt';
  static const String _kLastError = 'sync.lastError';

  /// 历史会话补传置位（旧版本升级前的会话没有 sync_ops，首次同步补传其分片一次）。
  static const String _kSessionsBackfilled = 'sync.sessionsBackfilled';

  /// 并发拉取云端对象的批量大小。
  static const int _kPullConcurrency = 12;

  /// 并发上传分片的批量大小。
  static const int _kPushConcurrency = 8;

  /// 上次拉取分片的时间（服务端修改时间水位线）。
  static const String _kLastShardPullAt = 'sync.lastShardPullAt';
  static const String _kContentRepair = 'sync.contentRepairV1';

  /// 水位线回看窗口：兜底设备/服务端时钟偏差。
  static const int _pullLookbackMs = 10 * 60 * 1000;

  String get _tombstonesKey => 'spaces/$_spaceId/tombstones.json';
  String get _booksPrefix => 'spaces/$_spaceId/books/';
  String get _coversPrefix => 'spaces/$_spaceId/covers/';

  /// 分片位置：`<配置前缀>/shards/<bookId>.json`。
  String get _shardsPrefix => 'shards/';

  @override
  Future<List<String>> pendingShardBooks() async {
    try {
      final rows = await _db
          .customSelect(
            'SELECT entity, entity_id, payload FROM sync_ops '
            'WHERE uploaded_at IS NULL',
          )
          .get();
      return _bookIdsOf(rows).toList()..sort();
    } catch (_) {
      return const [];
    }
  }

  /// sync_ops 行 -> 涉及的书 id。
  Set<String> _bookIdsOf(List<QueryRow> rows) {
    final ids = <String>{};
    for (final r in rows) {
      final entity = r.data['entity'] as String? ?? '';
      if (entity == 'book') {
        final id = r.data['entity_id'] as String?;
        if (id != null && id.isNotEmpty) ids.add(id);
        continue;
      }
      try {
        final payload = jsonDecode(r.data['payload'] as String? ?? '{}');
        final id = payload is Map ? payload['bookId'] as String? : null;
        if (id != null && id.isNotEmpty) ids.add(id);
      } catch (_) {}
    }
    return ids;
  }

  /// 单条待上传 op 涉及的书 id（含 session，确保阅读会话也随该书分片同步）。
  String? _bookIdOfOp(SyncOpRow op) {
    if (op.entity == 'book' || op.entity == 'session') {
      if (op.entityId.isNotEmpty) return op.entityId;
    }
    try {
      final payload = jsonDecode(op.payload);
      if (payload is Map) {
        final id = payload['bookId'] as String?;
        if (id != null && id.isNotEmpty) return id;
      }
    } catch (_) {}
    return null;
  }

  @override
  Future<SyncStatus> status() async {
    final pending = await _pendingOps();
    final lastRaw = await _stateOf(_kLastSyncAt);
    final error = await _stateOf(_kLastError);
    return SyncStatus(
      pendingOps: pending.length,
      lastSyncAt: lastRaw == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(int.tryParse(lastRaw) ?? 0),
      lastError: error,
      deviceId: _deviceId,
      spaceId: _spaceId,
    );
  }

  /// 同步进行中标记（防重入：手动同步与自动同步撞车时后到的直接跳过）。
  bool _syncing = false;

  @override
  Future<SyncResult> syncNow({
    void Function(SyncProgress progress)? onProgress,
  }) async {
    if (_syncing) return const SyncResult();
    _syncing = true;
    try {
      return await _syncNowInner(onProgress: onProgress);
    } finally {
      _syncing = false;
    }
  }

  Future<SyncResult> _syncNowInner({
    void Function(SyncProgress progress)? onProgress,
  }) async {
    try {
      await _ensureDirs();
      final pendingOps = await _pendingOps();
      final dirtyBookIds = <String>{};
      final bookBlobIds = <String>{};
      final localDeletes = <String, _BookTombstone>{};

      for (final op in pendingOps) {
        if (op.entity == 'book' && op.op == 'delete') {
          String? sha;
          int deletedAt = op.createdAt;
          try {
            final payload = jsonDecode(op.payload);
            if (payload is Map) {
              sha = payload['fileSha256'] as String?;
              deletedAt = (payload['deletedAt'] as num?)?.toInt() ?? deletedAt;
            }
          } catch (_) {}
          if (op.entityId.isNotEmpty) {
            localDeletes[op.entityId] = _BookTombstone(
              deletedAt: deletedAt,
              hlc: op.hlc,
              fileSha256: sha,
            );
          }
          continue;
        }
        final bookId = _bookIdOfOp(op);
        if (bookId != null) {
          dirtyBookIds.add(bookId);
          if (op.entity == 'book') bookBlobIds.add(bookId);
        }
      }

      // 旧版本升级前记录的会话可能没有 sync_ops：首次同步把相关书纳入待传分片。
      final legacyBooks = await _collectLegacySessionBooks();
      dirtyBookIds.addAll(legacyBooks);

      final total = dirtyBookIds.length + localDeletes.length;
      onProgress?.call(SyncProgress('正在准备同步', 0, total));

      // 1) 同步删除墓碑清单（spaces/<spaceId>/tombstones.json，仅 1 个小文件）
      final tombstoneRes = await _syncTombstones(localDeletes);
      if (tombstoneRes.readError != null) {
        final message = '读取云端删除清单失败：${tombstoneRes.readError}';
        await _setState(_kLastError, message);
        return SyncResult(
          failed: pendingOps.length,
          error: message,
        );
      }

      // 2) 拉取并合并云端分片（增量 + 12 路并发；本地有改动的书先拉再合再传，避免覆盖）
      final pullRes = await _pullShards(
        tombstones: tombstoneRes.tombstones,
        forceMergeBooks: dirtyBookIds,
        onProgress: onProgress,
      );
      if (pullRes.listError != null) {
        final message = '读取云端分片列表失败：${pullRes.listError}';
        await _setState(_kLastError, message);
        return SyncResult(
          pulled: pullRes.pulled,
          applied: pullRes.applied + tombstoneRes.deletedLocal,
          skipped: pullRes.skipped,
          failed: pendingOps.length,
          error: message,
        );
      }

      // 拉取失败的书禁止上传覆盖，避免用本地旧数据冲掉云端新数据。
      final blockedBooks = pullRes.failedBooks.keys.toSet();

      // 3) 上传本次有改动的书籍分片（先保底传书源 blob，再 8 路并发传 shards/<id>.json）
      final liveDirtyBooks = dirtyBookIds
          .where((id) => !localDeletes.containsKey(id) && !blockedBooks.contains(id))
          .toSet();
      if (bookBlobIds.isNotEmpty) {
        final liveBlobs = bookBlobIds
            .where(
              (id) => !localDeletes.containsKey(id) && !blockedBooks.contains(id),
            )
            .toList(growable: false);
        for (var i = 0; i < liveBlobs.length; i += _kPushConcurrency) {
          final chunk = liveBlobs.sublist(
            i,
            i + _kPushConcurrency > liveBlobs.length
                ? liveBlobs.length
                : i + _kPushConcurrency,
          );
          await Future.wait(
            chunk.map((id) async {
              try {
                await _uploadBookBlob(id);
              } catch (_) {
                // 书源 blob 上传失败不阻断分片上传，后续 _backupLocalBlobs 会补传并报错。
              }
            }),
          );
        }
      }
      final uploadRes = await _uploadShards(
        liveDirtyBooks,
        onProgress: onProgress,
      );

      // 按书独立确认上传结果：仅把真正上传成功的 op 标为已同步，失败/阻断项保留待传。
      final failedBooks = <String, String>{
        ...pullRes.failedBooks,
        ...uploadRes.failed,
      };
      final uploadedBookIds = uploadRes.succeeded;
      final missingBookIds = <String>{};
      for (final id in liveDirtyBooks) {
        if (!uploadedBookIds.contains(id) && !failedBooks.containsKey(id)) {
          if (await _db.bookDao.getById(id) == null) {
            missingBookIds.add(id);
          }
        }
      }

      var pushedOpsCount = 0;
      if (pendingOps.isNotEmpty) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        await _db.transaction(() async {
          for (final op in pendingOps) {
            var shouldMark = false;
            if (op.entity == 'book' && op.op == 'delete') {
              shouldMark = tombstoneRes.saved && tombstoneRes.writeError == null;
            } else {
              final bookId = _bookIdOfOp(op);
              if (bookId == null) {
                shouldMark = true;
              } else if (localDeletes.containsKey(bookId)) {
                shouldMark = tombstoneRes.saved && tombstoneRes.writeError == null;
              } else if (failedBooks.containsKey(bookId)) {
                shouldMark = false;
              } else if (uploadedBookIds.contains(bookId) ||
                  missingBookIds.contains(bookId)) {
                shouldMark = true;
              }
            }
            if (!shouldMark) continue;
            await (_db.update(_db.syncOps)..where((r) => r.seq.equals(op.seq)))
                .write(SyncOpsCompanion(uploadedAt: Value(nowMs)));
            pushedOpsCount++;
          }
        });
      }
      final allLegacyUploaded = legacyBooks.every(
        (id) =>
            localDeletes.containsKey(id) ||
            uploadedBookIds.contains(id) ||
            missingBookIds.contains(id),
      );
      if (legacyBooks.isNotEmpty && allLegacyUploaded) {
        await _setState(_kSessionsBackfilled, '1');
      }

      // 4) 路径归一化 & 封面补拉（列举一次 covers/，消除无效 404，12 路并发）
      await _normalizeCloudBookPaths();
      Set<String>? cloudCovers;
      try {
        cloudCovers = (await _store.list(_coversPrefix)).toSet();
      } catch (_) {
        cloudCovers = null;
      }
      await _restoreLocalCovers(
        existingCovers: cloudCovers,
        onProgress: onProgress,
      );

      // 5) 补齐云端缺失的书源与封面（含换桶/此前上传失败的情况）
      onProgress?.call(SyncProgress('正在补齐本地文件', total, total));
      final files = await _backupLocalBlobs(
        existingCovers: cloudCovers,
        onProgress: onProgress,
      );

      // 6) 资源与阅读目标并行同步（字体 / 背景+主题 / 音频 / 阅读目标）
      onProgress?.call(SyncProgress('正在同步资源与设置', total, total));
      final prefs = await SharedPreferences.getInstance();
      late FontSyncResult fonts;
      late BackgroundSyncResult backgrounds;
      late AudioSyncResult audios;
      late ThemeSyncResult themes;
      await Future.wait<void>([
        () async {
          fonts = await _syncFonts(onProgress: onProgress);
        }(),
        () async {
          backgrounds = await _syncBackgrounds(onProgress: onProgress);
          themes = await _syncThemes();
        }(),
        () async {
          audios = await _syncAudios(onProgress: onProgress);
        }(),
        () async {
          await GoalSync(
            store: _store,
            spaceId: _spaceId,
            deviceId: _deviceId,
            prefs: prefs,
          ).run();
        }(),
      ]);

      final syncIssue =
          uploadRes.error ??
          (blockedBooks.isNotEmpty ? pullRes.failedBooks.values.first : null) ??
          tombstoneRes.writeError;
      final failedCount =
          failedBooks.length +
          (tombstoneRes.writeError != null && localDeletes.isNotEmpty
              ? localDeletes.length
              : 0);

      if (syncIssue == null) {
        await _setState(_kLastSyncAt, '${DateTime.now().millisecondsSinceEpoch}');
        await _setState(_kLastError, '');
      } else {
        await _setState(_kLastError, syncIssue);
      }

      final legacyUploadedCount = legacyBooks
          .where((id) => uploadedBookIds.contains(id))
          .length;
      final pushedCount =
          pushedOpsCount + (pendingOps.isEmpty ? legacyUploadedCount : 0);
      return SyncResult(
        pushed: pushedCount,
        failed: failedCount,
        pulled: pullRes.pulled,
        applied: pullRes.applied + tombstoneRes.deletedLocal,
        skipped: pullRes.skipped,
        dbBytes: uploadRes.bytes,
        dbError: syncIssue,
        backedUpFiles: files.files,
        backedUpBytes: files.bytes,
        backupError: files.error,
        fontsSynced: fonts.uploaded + fonts.downloaded,
        backgroundsSynced: backgrounds.uploaded + backgrounds.downloaded,
        audiosSynced: audios.uploaded + audios.downloaded,
        themesSynced: themes.uploaded + themes.downloaded,
      );
    } catch (e) {
      final message = describeStoreError(e);
      await _setState(_kLastError, message);
      return SyncResult(error: message);
    }
  }

  /// 旧版本遗留会话（无 sync_ops）对应的书籍 id，首次同步补传一次。
  Future<Set<String>> _collectLegacySessionBooks() async {
    if (await _stateOf(_kSessionsBackfilled) == '1') return const <String>{};
    final rows = await _db
        .customSelect(
          'SELECT DISTINCT book_id FROM reading_sessions WHERE device_id = ?',
          variables: [Variable.withString(_deviceId)],
        )
        .get();
    final ids = <String>{
      for (final r in rows)
        if (r.data['book_id'] is String &&
            (r.data['book_id'] as String).isNotEmpty)
          r.data['book_id'] as String,
    };
    if (ids.isEmpty) {
      await _setState(_kSessionsBackfilled, '1');
    }
    return ids;
  }

  // ---- 删除墓碑同步（单文件 tombstones.json） ----

  Future<
    ({
      Map<String, _BookTombstone> tombstones,
      int deletedLocal,
      bool saved,
      String? readError,
      String? writeError,
    })
  >
  _syncTombstones(Map<String, _BookTombstone> localDeletes) async {
    final merged = <String, _BookTombstone>{};
    try {
      final raw = await _store.get(_tombstonesKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(utf8.decode(raw));
        if (decoded is! Map || decoded['books'] is! Map) {
          return (
            tombstones: merged,
            deletedLocal: 0,
            saved: false,
            readError: '删除清单格式异常',
            writeError: null,
          );
        }
        final books = decoded['books'] as Map;
        for (final entry in books.entries) {
          final id = entry.key;
          final val = entry.value;
          if (id is! String || id.isEmpty || val is! Map) continue;
          merged[id] = _BookTombstone(
            deletedAt: (val['deletedAt'] as num?)?.toInt() ?? 0,
            hlc: val['hlc'] as String? ?? '',
            fileSha256: val['fileSha256'] as String?,
          );
        }
      }
    } catch (e) {
      // 区分「对象不存在（raw == null）」与「读取失败/数据损坏」：
      // 读取失败时禁止覆盖远端删除清单，避免抹掉其他设备的删除记录。
      return (
        tombstones: merged,
        deletedLocal: 0,
        saved: false,
        readError: describeStoreError(e),
        writeError: null,
      );
    }

    var cloudDirty = false;
    for (final entry in localDeletes.entries) {
      final existing = merged[entry.key];
      if (existing == null || _isNewer(entry.value.hlc, existing.hlc)) {
        merged[entry.key] = entry.value;
        cloudDirty = true;
      }
      // 清理云端书源、封面和分片
      await deleteCloudBook(entry.key, fileSha256: entry.value.fileSha256);
    }

    // 应用远端墓碑：若本地还存在该书且墓碑 HLC 更新，则移除本地书籍与关联数据。
    var deletedLocal = 0;
    for (final entry in merged.entries) {
      final bookId = entry.key;
      final tomb = entry.value;
      final local = await _db.bookDao.getById(bookId);
      if (local == null || !_isNewer(tomb.hlc, local.hlc)) continue;
      await _deleteLocalBook(local);
      deletedLocal++;
    }

    var saved = true;
    String? writeError;
    if (cloudDirty) {
      try {
        final encoded = jsonEncode(<String, dynamic>{
          'v': 1,
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
          'books': {
            for (final e in merged.entries)
              e.key: <String, dynamic>{
                'deletedAt': e.value.deletedAt,
                'hlc': e.value.hlc,
                if (e.value.fileSha256 != null &&
                    e.value.fileSha256!.isNotEmpty)
                  'fileSha256': e.value.fileSha256,
              },
          },
        });
        await _store.put(_tombstonesKey, utf8.encode(encoded));
      } catch (e) {
        saved = false;
        writeError = describeStoreError(e);
      }
    }

    return (
      tombstones: merged,
      deletedLocal: deletedLocal,
      saved: saved,
      readError: null,
      writeError: writeError,
    );
  }

  Future<void> _deleteLocalBook(BookRow local) async {
    await _db.transaction(() async {
      await (_db.delete(
        _db.readingProgress,
      )..where((t) => t.bookId.equals(local.id))).go();
      await _db.deleteBookSessions(local.id);
      await (_db.delete(
        _db.chapters,
      )..where((t) => t.bookId.equals(local.id))).go();
      await (_db.delete(
        _db.annotations,
      )..where((t) => t.bookId.equals(local.id))).go();
      await (_db.delete(
        _db.bookmarks,
      )..where((t) => t.bookId.equals(local.id))).go();
      await (_db.delete(_db.books)..where((t) => t.id.equals(local.id))).go();
      try {
        await _db.customStatement('DELETE FROM book_fts WHERE book_id = ?', [
          local.id,
        ]);
      } catch (_) {}
    });
    try {
      final f = File(local.filePath);
      if (await f.exists()) await f.delete();
    } catch (_) {}
    try {
      final c = local.coverPath;
      if (c != null && c.isNotEmpty) {
        final f = File(c);
        if (await f.exists()) await f.delete();
      }
    } catch (_) {}
    bumpStatsRevision();
  }

  // ---- 分片拉取与合并（每本书唯一文件） ----

  String? _bookIdFromShardKey(String key) {
    final name = key.split('/').last;
    if (!name.endsWith('.json')) return null;
    return name.substring(0, name.length - '.json'.length);
  }

  Future<
    ({
      int pulled,
      int applied,
      int skipped,
      Map<String, String> failedBooks,
      String? listError,
    })
  >
  _pullShards({
    required Map<String, _BookTombstone> tombstones,
    required Set<String> forceMergeBooks,
    void Function(SyncProgress progress)? onProgress,
  }) async {
    var pulled = 0;
    var applied = 0;
    var skipped = 0;
    var sessionsAdded = false;
    final failedBooks = <String, String>{};
    List<({String key, int modifiedAtMs})> entries;
    try {
      entries = await _store.listDetailed(_shardsPrefix);
    } catch (e) {
      return (
        pulled: 0,
        applied: 0,
        skipped: 0,
        failedBooks: failedBooks,
        listError: describeStoreError(e),
      );
    }
    try {
      final watermarkRaw = await _stateOf(_kLastShardPullAt);
      final watermark = int.tryParse(watermarkRaw ?? '') ?? 0;
      final repairing = await _stateOf(_kContentRepair) != '1';
      final cutoff = watermark - _pullLookbackMs;

      final candidates = <({String key, int modifiedAtMs})>[];
      for (final entry in entries) {
        final bookId = _bookIdFromShardKey(entry.key);
        if (bookId == null || bookId.isEmpty) continue;
        final mustPull =
            repairing ||
            forceMergeBooks.contains(bookId) ||
            entry.modifiedAtMs == 0 ||
            entry.modifiedAtMs > cutoff;
        if (!mustPull) {
          skipped++;
          continue;
        }
        candidates.add(entry);
      }

      var maxSeen = watermark;
      var repairComplete = true;
      final coverQueue = <String>[];

      for (var i = 0; i < candidates.length; i += _kPullConcurrency) {
        final chunk = candidates.sublist(
          i,
          i + _kPullConcurrency > candidates.length
              ? candidates.length
              : i + _kPullConcurrency,
        );
        final downloaded = await Future.wait(
          chunk.map((entry) async {
            try {
              final bytes = await _store.get(entry.key);
              return (entry: entry, bytes: bytes, error: null as String?);
            } catch (e) {
              return (
                entry: entry,
                bytes: null as List<int>?,
                error: describeStoreError(e),
              );
            }
          }),
        );
        for (final item in downloaded) {
          final entry = item.entry;
          final bytes = item.bytes;
          final bookId = _bookIdFromShardKey(entry.key);
          if (item.error != null) {
            repairComplete = false;
            if (bookId != null && bookId.isNotEmpty) {
              failedBooks[bookId] = item.error!;
            }
            continue;
          }
          if (bytes == null) {
            repairComplete = false;
            continue;
          }
          pulled++;
          if (entry.modifiedAtMs > maxSeen) maxSeen = entry.modifiedAtMs;
          final shard = BookShard.decode(bytes);
          if (shard == null) {
            repairComplete = false;
            if (bookId != null && bookId.isNotEmpty) {
              failedBooks[bookId] = '分片数据损坏';
            }
            continue;
          }
          final id = shard['bookId'] as String?;
          if (id == null || id.isEmpty) continue;

          // 若该书已被更新的墓碑删除，跳过残留分片，避免已删书籍复活。
          final tomb = tombstones[id];
          if (tomb != null) {
            final booksRaw = shard['books'];
            final shardHlc =
                (booksRaw is List &&
                    booksRaw.isNotEmpty &&
                    booksRaw.first is Map)
                ? (booksRaw.first as Map)['hlc'] as String? ?? ''
                : '';
            if (!_isNewer(shardHlc, tomb.hlc)) {
              skipped++;
              continue;
            }
          }

          // 若本地已有旧书源文件，先记住旧路径以便内容替换时清理旧缓存。
          final beforeRow = await _db
              .customSelect(
                'SELECT file_path, file_sha256 FROM books WHERE id = ?',
                variables: [Variable.withString(id)],
              )
              .getSingleOrNull();
          final oldPath = beforeRow?.data['file_path'] as String?;
          final oldSha = beforeRow?.data['file_sha256'] as String? ?? '';

          final res = await BookShard.merge(_db, shard);
          if (res.sessionsAdded) sessionsAdded = true;
          if (res.changed) {
            applied++;
            onProgress?.call(
              SyncProgress(
                '正在同步《${await _bookTitle(id)}》的阅读数据',
                applied,
                candidates.length,
              ),
            );
            if (res.contentChanged && !res.isNewBook) {
              await _resetLocalFileOnContentChange(id, oldPath, oldSha);
            }
            if (res.isNewBook) {
              coverQueue.add(id);
            }
          } else {
            skipped++;
          }
        }
      }

      // 新书封面 12 路并发拉取
      for (var i = 0; i < coverQueue.length; i += _kPullConcurrency) {
        final chunk = coverQueue.sublist(
          i,
          i + _kPullConcurrency > coverQueue.length
              ? coverQueue.length
              : i + _kPullConcurrency,
        );
        await Future.wait(chunk.map(_ensureCoverForBook));
      }

      if (sessionsAdded) bumpStatsRevision();
      if (maxSeen > watermark && failedBooks.isEmpty) {
        await _setState(_kLastShardPullAt, '$maxSeen');
      }
      if (repairing && repairComplete && failedBooks.isEmpty) {
        await _setState(_kContentRepair, '1');
      }
    } catch (e) {
      return (
        pulled: pulled,
        applied: applied,
        skipped: skipped,
        failedBooks: failedBooks,
        listError: describeStoreError(e),
      );
    }
    return (
      pulled: pulled,
      applied: applied,
      skipped: skipped,
      failedBooks: failedBooks,
      listError: null,
    );
  }

  /// 覆盖导入导致 `file_sha256` 变化时，清掉旧书源路径并指向新计划路径，
  /// 下次打开时按需下载新版书源。
  Future<void> _resetLocalFileOnContentChange(
    String bookId,
    String? oldPath,
    String oldSha,
  ) async {
    final row = await _db.bookDao.getById(bookId);
    if (row == null || row.fileSha256 == oldSha) return;
    final planned = _plannedBookPath(
      bookId,
      RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(row.fileSha256)
          ? row.fileSha256
          : null,
    );
    if (row.filePath != planned) {
      await (_db.update(_db.books)..where((b) => b.id.equals(bookId))).write(
        BooksCompanion(filePath: Value(planned)),
      );
    }
    if (oldPath != null && oldPath.isNotEmpty && oldPath != planned) {
      try {
        final oldFile = File(oldPath);
        if (await oldFile.exists()) await oldFile.delete();
      } catch (_) {}
    }
    // 书源哈希变更后清理旧全文索引，下次检索时按新书源重建。
    try {
      await _db.customStatement('DELETE FROM book_fts WHERE book_id = ?', [
        bookId,
      ]);
    } catch (_) {}
  }

  // ---- 分片上传（每本书唯一文件，8 路并发） ----

  Future<
    ({
      Set<String> succeeded,
      Map<String, String> failed,
      int bytes,
      String? error,
    })
  >
  _uploadShards(
    Set<String> touched, {
    void Function(SyncProgress progress)? onProgress,
  }) async {
    final succeeded = <String>{};
    final failed = <String, String>{};
    if (touched.isEmpty) {
      return (succeeded: succeeded, failed: failed, bytes: 0, error: null);
    }
    final list = touched.toList(growable: false);
    var bytes = 0;
    var done = 0;
    String? firstError;
    for (var i = 0; i < list.length; i += _kPushConcurrency) {
      final chunk = list.sublist(
        i,
        i + _kPushConcurrency > list.length
            ? list.length
            : i + _kPushConcurrency,
      );
      await Future.wait(
        chunk.map((id) async {
          try {
            if (await _db.bookDao.getById(id) == null) return;
            final shard = await BookShard.export(_db, id);
            final data = BookShard.encode(shard);
            await _store.put('$_shardsPrefix$id.json', data);
            bytes += data.length;
            done++;
            succeeded.add(id);
            onProgress?.call(
              SyncProgress(
                '正在上传《${await _bookTitle(id)}》的阅读数据',
                done,
                list.length,
              ),
            );
          } catch (e) {
            final message = describeStoreError(e);
            failed[id] = message;
            firstError ??= message;
          }
        }),
      );
    }
    return (
      succeeded: succeeded,
      failed: failed,
      bytes: bytes,
      error: firstError,
    );
  }

  // ---- 书源与封面 Blob ----

  /// 书源文件的桶 key（内容寻址；扩展名固定 .epub 仅为历史惯例）。
  String _bookBlobKey(String fileSha256) => '$_booksPrefix$fileSha256.epub';

  /// 封面的桶 key（按书 id；导入时写一次，之后不变）。
  String _coverBlobKey(String bookId) => '$_coversPrefix$bookId.jpg';

  /// 上传书源文件（按 sha256 内容寻址）。
  Future<void> _uploadBookBlob(String bookId) async {
    final row = await _db.bookDao.getById(bookId);
    if (row == null || row.deletedAt != null) return;
    final blobKey = _bookBlobKey(row.fileSha256);
    if (await _store.exists(blobKey)) return;
    final file = File(row.filePath);
    if (!await file.exists()) return;
    await _store.put(blobKey, await file.readAsBytes());
  }

  @override
  Future<bool> isBookBackedUp(String bookId) async {
    final row = await _db.bookDao.getById(bookId);
    if (row == null) return false;
    return _store.exists(_bookBlobKey(row.fileSha256));
  }

  @override
  Future<bool> uploadBookBlobNow(String bookId) async {
    await _uploadBookBlob(bookId);
    return isBookBackedUp(bookId);
  }

  static final RegExp _sha256Hex = RegExp(r'^[0-9a-fA-F]{64}$');

  bool _isValidSha256(String sha) => _sha256Hex.hasMatch(sha);

  bool _matchesIntegrity(
    List<int> bytes, {
    required String expectedSha,
    required int expectedSize,
  }) {
    if (bytes.isEmpty) return false;
    if (expectedSize > 0 && bytes.length != expectedSize) return false;
    if (_isValidSha256(expectedSha)) {
      final actual = sha256.convert(bytes).toString().toLowerCase();
      if (actual != expectedSha.toLowerCase()) return false;
    }
    return true;
  }

  Future<void> _writeAtomicVerified(File target, List<int> bytes) async {
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.tmp');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      if (await tmp.length() != bytes.length) {
        throw StateError('downloaded file size mismatch');
      }
      await tmp.rename(target.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<bool> _isRemoteBookBackupVerified(BookRow row) async {
    final key = _bookBlobKey(row.fileSha256);
    final localFile = File(row.filePath);
    final localSize = await localFile.exists() ? await localFile.length() : 0;
    final expectedSize = row.fileSize > 0 ? row.fileSize : localSize;
    final Object store = _store;
    if (store is ObjectStatStore) {
      final info = await store.stat(key);
      if (info == null || info.size <= 0) return false;
      if (expectedSize > 0 && info.size != expectedSize) return false;
      if (info.sha256 != null &&
          _isValidSha256(row.fileSha256) &&
          info.sha256!.toLowerCase() != row.fileSha256.toLowerCase()) {
        return false;
      }
      return true;
    }
    final blob = await _store.get(key);
    if (blob == null) return false;
    return _matchesIntegrity(
      blob,
      expectedSha: row.fileSha256,
      expectedSize: expectedSize,
    );
  }

  @override
  Future<bool> clearLocalBookCache(String bookId) async {
    final row = await _db.bookDao.getById(bookId);
    if (row == null) return false;
    // 先确保云端有通过完整性校验的备份；不匹配或读取失败绝不动本地文件。
    try {
      await _uploadBookBlob(bookId);
      if (!await _isRemoteBookBackupVerified(row)) return false;
      final file = File(row.filePath);
      if (await file.exists()) await file.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> deleteCloudBook(String bookId, {String? fileSha256}) async {
    try {
      if (fileSha256 != null && fileSha256.isNotEmpty) {
        await _store.delete(_bookBlobKey(fileSha256));
      }
      await _store.delete(_coverBlobKey(bookId));
      await _store.delete('$_shardsPrefix$bookId.json');
    } catch (_) {
      // 云端删除失败不影响本地删除
    }
  }

  @override
  Future<bool> ensureBookFileLocal(String bookId) async {
    final row = await _db.bookDao.getById(bookId);
    if (row == null) return false;
    final file = File(row.filePath);
    if (await file.exists()) {
      final len = await file.length();
      if (len > 0 && (row.fileSize <= 0 || len == row.fileSize)) {
        return true;
      }
    }
    try {
      final blob = await _store.get(_bookBlobKey(row.fileSha256));
      if (blob == null) return false;
      if (!_matchesIntegrity(
        blob,
        expectedSha: row.fileSha256,
        expectedSize: row.fileSize,
      )) {
        return false;
      }
      await _writeAtomicVerified(file, blob);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _downloadCover(String bookId) async {
    final path = p.join(_libraryDir.path, 'covers', '$bookId.jpg');
    final file = File(path);
    if (await file.exists() && await file.length() > 0) return path;
    try {
      final blob = await _store.get(_coverBlobKey(bookId));
      if (blob == null || blob.isEmpty) return null;
      await _writeAtomicVerified(file, blob);
      return path;
    } catch (_) {
      return null;
    }
  }

  Future<void> _ensureCoverForBook(String bookId) async {
    final row = await _db
        .customSelect(
          'SELECT cover_path FROM books WHERE id = ?',
          variables: [Variable.withString(bookId)],
        )
        .getSingleOrNull();
    if (row == null) return;
    final current = row.data['cover_path'] as String?;
    // 分片拉取后也要保留本机已选的封面。
    if (current != null && current.isNotEmpty && await File(current).exists()) {
      return;
    }
    final local = await _downloadCover(bookId);
    if (local == null || local == current) return;
    await (_db.update(_db.books)..where(
          (b) =>
              b.id.equals(bookId) &
              (current == null
                  ? b.coverPath.isNull()
                  : b.coverPath.equals(current)),
        ))
        .write(BooksCompanion(coverPath: Value(local)));
  }

  Future<void> _restoreLocalCovers({
    Set<String>? existingCovers,
    void Function(SyncProgress progress)? onProgress,
  }) async {
    try {
      final rows = await _db
          .customSelect(
            'SELECT id, title, cover_path FROM books WHERE deleted_at IS NULL',
          )
          .get();
      final missing = <(String id, String title)>[];
      for (final row in rows) {
        final id = row.data['id'] as String? ?? '';
        if (id.isEmpty) continue;
        final current = row.data['cover_path'] as String?;
        if (current != null &&
            current.isNotEmpty &&
            await File(current).exists()) {
          continue;
        }
        if (existingCovers != null &&
            !existingCovers.contains(_coverBlobKey(id))) {
          continue;
        }
        final title = row.data['title'] as String? ?? '';
        missing.add((id, title));
      }
      var done = 0;
      for (var i = 0; i < missing.length; i += _kPullConcurrency) {
        final chunk = missing.sublist(
          i,
          i + _kPullConcurrency > missing.length
              ? missing.length
              : i + _kPullConcurrency,
        );
        await Future.wait(
          chunk.map((item) async {
            await _ensureCoverForBook(item.$1);
            done++;
            onProgress?.call(
              SyncProgress(
                item.$2.isEmpty ? '正在同步封面' : '正在同步《${item.$2}》的封面',
                done,
                missing.length,
              ),
            );
          }),
        );
      }
    } catch (_) {
      // 封面补拉失败不阻塞同步
    }
  }

  Future<({int files, int bytes, String? error})> _backupLocalBlobs({
    Set<String>? existingCovers,
    void Function(SyncProgress progress)? onProgress,
  }) async {
    var files = 0;
    var bytes = 0;
    String? error;
    try {
      final existingBooks = (await _store.list(_booksPrefix)).toSet();
      final covers =
          existingCovers ?? (await _store.list(_coversPrefix)).toSet();
      final rows = await _db
          .customSelect(
            'SELECT id, file_path, file_sha256, cover_path FROM books '
            'WHERE deleted_at IS NULL',
          )
          .get();
      var done = 0;
      for (final row in rows) {
        final id = row.data['id'] as String? ?? '';
        if (id.isEmpty) continue;
        done++;
        final sha = row.data['file_sha256'] as String? ?? '';
        if (sha.isNotEmpty) {
          final key = _bookBlobKey(sha);
          if (!existingBooks.contains(key)) {
            onProgress?.call(
              SyncProgress(
                '正在上传《${await _bookTitle(id)}》的书籍',
                done,
                rows.length,
              ),
            );
            try {
              final data = await _readFileIfExists(
                row.data['file_path'] as String?,
              );
              if (data != null) {
                await _store.put(key, data);
                existingBooks.add(key);
                files++;
                bytes += data.length;
              }
            } catch (e) {
              error ??= describeStoreError(e);
            }
          }
        }
        final coverKey = _coverBlobKey(id);
        if (!covers.contains(coverKey)) {
          onProgress?.call(
            SyncProgress('正在上传《${await _bookTitle(id)}》的封面', done, rows.length),
          );
          try {
            final data = await _readFileIfExists(
              row.data['cover_path'] as String?,
            );
            if (data != null) {
              await _store.put(coverKey, data);
              covers.add(coverKey);
              files++;
              bytes += data.length;
            }
          } catch (e) {
            error ??= describeStoreError(e);
          }
        }
      }
    } catch (e) {
      return (files: files, bytes: bytes, error: describeStoreError(e));
    }
    return (files: files, bytes: bytes, error: error);
  }

  Future<Uint8List?> _readFileIfExists(String? path) async {
    if (path == null || path.isEmpty) return null;
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  String _plannedBookPath(String bookId, [String? sha]) {
    final name = sha != null && sha.isNotEmpty ? '${bookId}_$sha.epub' : '$bookId.epub';
    return p.join(_libraryDir.path, 'books', name);
  }

  /// 归一化云端书籍的本地路径：分片带来的 `file_path` 是别的设备路径，
  /// 本机文件不在时改写为本机计划路径，按需下载才落对地方。
  Future<void> _normalizeCloudBookPaths() async {
    try {
      final rows = await _db
          .customSelect(
            'SELECT id, file_path, file_sha256 FROM books WHERE deleted_at IS NULL',
          )
          .get();
      for (final row in rows) {
        final id = row.data['id'] as String? ?? '';
        if (id.isEmpty) continue;
        final path = row.data['file_path'] as String? ?? '';
        final sha = row.data['file_sha256'] as String? ?? '';
        final planned = _plannedBookPath(
          id,
          RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha) ? sha : null,
        );
        if (path.isEmpty) {
          await (_db.update(_db.books)..where((b) => b.id.equals(id))).write(
            BooksCompanion(filePath: Value(planned)),
          );
          continue;
        }
        final insideLibrary = p.isWithin(_libraryDir.path, path);
        if (insideLibrary && await File(path).exists()) continue;
        if (path == planned) continue;
        await (_db.update(_db.books)..where((b) => b.id.equals(id))).write(
          BooksCompanion(filePath: Value(planned)),
        );
      }
    } catch (_) {}
  }

  // ---- 资源与设置同步 ----

  Future<FontSyncResult> _syncFonts({
    void Function(SyncProgress progress)? onProgress,
  }) async {
    try {
      final support = await getApplicationSupportDirectory();
      final prefs = await SharedPreferences.getInstance();
      final sync = FontSync(
        store: _store,
        spaceId: _spaceId,
        prefs: prefs,
        dir: Directory(p.join(support.path, 'fonts')),
      );
      return await sync.run(onProgress: onProgress);
    } catch (e) {
      return FontSyncResult(error: describeStoreError(e));
    }
  }

  Future<BackgroundSyncResult> _syncBackgrounds({
    void Function(SyncProgress progress)? onProgress,
  }) async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final sync = BackgroundSync(
        store: _store,
        spaceId: _spaceId,
        dir: Directory(p.join(docs.path, 'QYReader', 'backgrounds')),
      );
      return await sync.run(onProgress: onProgress);
    } catch (e) {
      return BackgroundSyncResult(error: describeStoreError(e));
    }
  }

  Future<AudioSyncResult> _syncAudios({
    void Function(SyncProgress progress)? onProgress,
  }) async {
    try {
      final support = await getApplicationSupportDirectory();
      final prefs = await SharedPreferences.getInstance();
      final sync = AudioSync(
        store: _store,
        spaceId: _spaceId,
        prefs: prefs,
        dir: Directory(p.join(support.path, 'music')),
      );
      return await sync.run(onProgress: onProgress);
    } catch (e) {
      return AudioSyncResult(error: describeStoreError(e));
    }
  }

  Future<ThemeSyncResult> _syncThemes() async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final prefs = await SharedPreferences.getInstance();
      final sync = ThemeSync(
        store: _store,
        spaceId: _spaceId,
        prefs: prefs,
        backgroundsDir: Directory(p.join(docs.path, 'QYReader', 'backgrounds')),
      );
      return await sync.run();
    } catch (e) {
      return ThemeSyncResult(error: describeStoreError(e));
    }
  }

  // ---- 内部工具 ----

  Future<List<SyncOpRow>> _pendingOps() =>
      (_db.select(_db.syncOps)
            ..where((r) => r.uploadedAt.isNull())
            ..orderBy([(r) => OrderingTerm.asc(r.seq)]))
          .get();

  final Map<String, String> _titleCache = <String, String>{};

  Future<String> _bookTitle(String id) async {
    if (id.isEmpty) return '';
    final cached = _titleCache[id];
    if (cached != null) return cached;
    String title = '';
    try {
      final row = await _db
          .customSelect(
            'SELECT title FROM books WHERE id = ?',
            variables: [Variable.withString(id)],
          )
          .getSingleOrNull();
      title = row?.data['title'] as String? ?? '';
    } catch (_) {}
    if (title.isEmpty) {
      title = id.length > 6 ? id.substring(0, 6) : id;
    }
    _titleCache[id] = title;
    return title;
  }

  bool _isNewer(String remote, String local) =>
      remote.isNotEmpty && remote.compareTo(local) > 0;

  Future<String?> _stateOf(String key) async {
    final row = await (_db.select(
      _db.syncState,
    )..where((r) => r.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Future<void> _setState(String key, String value) async {
    await _db
        .into(_db.syncState)
        .insertOnConflictUpdate(SyncStateRow(key: key, value: value));
  }

  Future<void> _ensureDirs() async {
    await Directory(p.join(_libraryDir.path, 'books')).create(recursive: true);
  }
}

class _BookTombstone {
  const _BookTombstone({
    required this.deletedAt,
    required this.hlc,
    this.fileSha256,
  });

  final int deletedAt;
  final String hlc;
  final String? fileSha256;
}
