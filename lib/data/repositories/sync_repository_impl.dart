/// 同步引擎：日志复制式多设备同步（M4，LocalObjectStore 打底）。
///
/// 推送：sync_ops 中未上传的操作 → 对象 `ops/{opId}.json`；书籍操作额外
///       把书源文件传到 `books/{sha256}.epub`（内容寻址，天然去重）。
/// 拉取：列举 ops/ 下全部对象 → opId 已在本地 sync_ops 的跳过（幂等）→
///       按实体规则合并 → 拉到的操作也写入 sync_ops（标记已上传，不再回推）。
///
/// 合并规则（与设计文档一致）：
/// - book：LWW（HLC 字符串比较）更新元数据；本地无此书则从桶拷回书源文件、
///   重新解析章节与检索索引；删除为墓碑 LWW。
/// - progress：locator/percent LWW；furthestPercent 取 max 永不回退。
/// - annotation / bookmark：整行 LWW；删除墓碑参与 LWW。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/db/app_database.dart';
import '../../core/hlc.dart';
import '../../core/stats_revision.dart';
import '../../domain/entities/book.dart';
import '../../domain/repositories/sync_repository.dart';
import '../../domain/sync/object_store.dart';
import '../sync/book_shard.dart';
import '../sync/audio_sync.dart';
import '../sync/background_sync.dart';
import '../sync/font_sync.dart';
import '../sync/goal_sync.dart';
import '../sync/s3_object_store.dart' show describeStoreError;
import '../sync/theme_sync.dart';
import '../../domain/sync/sync_status.dart';

/// 同步引擎实现。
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
       _libraryDir = libraryDir,
       _hlcClock = hlcClock;

  final AppDatabase _db;
  final ObjectStore _store;
  final String _spaceId;
  final String _deviceId;
  final Directory _libraryDir;
  final HlcClock _hlcClock;

  static const String _kLastSyncAt = 'sync.lastAt';
  static const String _kLastError = 'sync.lastError';

  /// 历史会话补传置位（v2.46.0 升级前的会话没有 op，首次同步补齐一次）。
  static const String _kSessionsBackfilled = 'sync.sessionsBackfilled';

  /// 并发拉取云端对象的批量大小（新设备全量拉取时显著减少往返等待）。
  static const int _kPullConcurrency = 12;

  /// 并发推送本地 op 的批量大小。
  static const int _kPushConcurrency = 8;

  /// 上次拉取到的对象修改时间（服务端时间；增量拉取的水位线）。
  static const String _kLastPullAt = 'sync.lastPullAt';

  /// 上次拉取分片的时间（分片也走增量，避免每次把所有书的进度都拉一遍）。
  static const String _kLastShardPullAt = 'sync.lastShardPullAt';
  static const String _kContentRepair = 'sync.contentRepairV1';

  /// 水位线回看窗口：设备/服务端时钟有偏差时，宁可多拉几条也不能漏。
  static const int _pullLookbackMs = 10 * 60 * 1000;

  String get _opsPrefix => 'spaces/$_spaceId/ops/';
  String get _opsSnapshotKey => 'spaces/$_spaceId/ops-snapshot.json.gz';
  String get _booksPrefix => 'spaces/$_spaceId/books/';
  String get _coversPrefix => 'spaces/$_spaceId/covers/';

  /// 分片位置：`<配置前缀>/shards/<bookId>.json`。
  String get _shardsPrefix => 'shards/';

  /// 上传 sqlite3 数据库快照与封面目录（`spaces/<id>/web/`）。
  ///
  /// 用 `VACUUM INTO` 生成一致快照（WAL 里未落盘的内容也包含），
  /// 传完立刻删临时文件。备份失败只跳过，不影响增量同步。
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

  /// 单条待上传 op 涉及的书 id（book op 用 entityId，其它实体读 payload.bookId）。
  String? _bookIdOfOp(SyncOpRow op) {
    // 会话不属于分片数据（进度/笔记/书签），别触发分片重传
    if (op.entity == 'session') return null;
    if (op.entity == 'book') {
      return op.entityId.isEmpty ? null : op.entityId;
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

  Future<({int books, int bytes, String? error})> _uploadShards(
    Set<String> touched, {
    void Function(SyncProgress progress)? onProgress,
  }) async {
    var bytes = 0;
    var done = 0;
    for (final id in touched) {
      done++;
      onProgress?.call(
        SyncProgress(
          '正在上传《${await _bookTitle(id)}》的阅读数据',
          done,
          touched.length,
        ),
      );
      try {
        // 已删除的书（只剩墓碑 op）不再生成空分片，否则刚清掉的云端分片
        // 又会被传回来。
        if (await _db.bookDao.getById(id) == null) continue;
        final shard = await BookShard.export(_db, id);
        final data = BookShard.encode(shard);
        await _store.put('$_shardsPrefix$id.json', data);
        bytes += data.length;
      } catch (_) {
        // 单本失败不影响其他书
      }
    }
    return (books: touched.length, bytes: bytes, error: null);
  }

  /// 补齐本地有、云端没有的书源文件与封面。
  ///
  /// 先列举云端 `books/`、`covers/` 的 key，再逐本比对；文件缺失（本地已清
  /// 缓存）就跳过。书源按 sha256 内容寻址去重，封面按书 id 存放（导入即定，
  /// 不会变）。一次同步最多列举两个前缀，不做逐本 HEAD。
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
        // 书源文件（内容寻址）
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
                files++;
                bytes += data.length;
              }
            } catch (e) {
              error ??= describeStoreError(e);
            }
          }
        }
        // 封面（每本固定 `<id>.jpg`）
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

  /// 读本地文件；路径为空或文件不存在返回 null。
  Future<List<int>?> _readFileIfExists(String? path) async {
    if (path == null || path.isEmpty) return null;
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  /// 拉取云端分片：**增量**——只下载上次拉取之后被改写的分片，且只有云端
  /// 比本地新（`books.updated_at` 更大）才覆盖该书。
  ///
  /// 旧实现每次列举并下载 `shards/` 下所有分片，导致「只读了一本书，其他书
  /// 的进度也一起同步」，同步面板还会逐本刷「正在同步《某书》」（v2.34.0）。
  Future<int> _pullShards({
    void Function(SyncProgress progress)? onProgress,
  }) async {
    var applied = 0;
    try {
      final entries = await _store.listDetailed(_shardsPrefix);
      final watermarkRaw = await _stateOf(_kLastShardPullAt);
      final watermark = int.tryParse(watermarkRaw ?? '') ?? 0;
      final repairing = await _stateOf(_kContentRepair) != '1';
      final cutoff = watermark - _pullLookbackMs;
      final candidates = [
        for (final entry in entries)
          if (entry.key.endsWith('.json') &&
              (repairing ||
                  entry.modifiedAtMs == 0 ||
                  entry.modifiedAtMs > cutoff))
            entry,
      ];
      var maxSeen = watermark;
      var done = 0;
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
          chunk.map((entry) async => (entry, await _store.get(entry.key))),
        );
        for (final (entry, bytes) in downloaded) {
          if (bytes == null) {
            repairComplete = false;
            continue;
          }
          if (entry.modifiedAtMs > maxSeen) maxSeen = entry.modifiedAtMs;
          final shard = BookShard.decode(bytes);
          if (shard == null) {
            repairComplete = false;
            continue;
          }
          final id = shard['bookId'] as String?;
          if (id == null || id.isEmpty) continue;
          final remoteRows = shard['books'];
          final remoteUpdated = remoteRows is List && remoteRows.isNotEmpty
              ? (remoteRows.first is Map
                    ? (remoteRows.first as Map)['updated_at'] as int? ?? 0
                    : 0)
              : 0;
          final local = await _db
              .customSelect(
                'SELECT updated_at, file_sha256 FROM books WHERE id = ?',
                variables: [Variable.withString(id)],
              )
              .getSingleOrNull();
          if (local != null &&
              (local.data['updated_at'] as int? ?? 0) >= remoteUpdated) {
            final bookRow =
                remoteRows is List &&
                    remoteRows.isNotEmpty &&
                    remoteRows.first is Map
                ? Map<String, dynamic>.from(remoteRows.first as Map)
                : null;
            if ((local.data['updated_at'] as int? ?? 0) == remoteUpdated &&
                bookRow != null &&
                await _repairShardContent(
                  id,
                  local.data['file_sha256'] as String? ?? '',
                  bookRow,
                )) {
              await BookShard.applyChapters(_db, shard);
            }
            // 元数据已是最新。按需下载的新设备这里本地没有章节行——
            // 分片里的目录元数据补上，书详情的目录/章数才不是空的。
            final chapterCount = await _db
                .customSelect(
                  'SELECT COUNT(*) AS n FROM chapters WHERE book_id = ?',
                  variables: [Variable.withString(id)],
                )
                .getSingleOrNull();
            if ((chapterCount?.data['n'] as int? ?? 0) == 0) {
              await BookShard.applyChapters(_db, shard);
            }
            continue;
          }
          done++;
          // 只给真正会写入本地的书报进度，别把没变化的书也刷一遍。
          onProgress?.call(
            SyncProgress(
              '正在同步《${await _bookTitle(id)}》的阅读数据',
              done,
              candidates.length,
            ),
          );
          await BookShard.apply(_db, shard);
          coverQueue.add(id);
          applied++;
        }
      }
      // 封面按批次并发下载，避免新设备逐本串行等待。
      for (var i = 0; i < coverQueue.length; i += _kPullConcurrency) {
        final chunk = coverQueue.sublist(
          i,
          i + _kPullConcurrency > coverQueue.length
              ? coverQueue.length
              : i + _kPullConcurrency,
        );
        await Future.wait(chunk.map(_ensureCoverForBook));
      }
      if (maxSeen > watermark) {
        await _setState(_kLastShardPullAt, '$maxSeen');
      }
      if (repairing && repairComplete) await _setState(_kContentRepair, '1');
    } catch (_) {
      // 列分片失败按没有处理
    }
    return applied;
  }

  /// 修复旧版已合并元数据但遗漏书源字段的记录。
  Future<bool> _repairShardContent(
    String id,
    String localSha,
    Map<String, dynamic> row,
  ) async {
    final sha = row['file_sha256'] as String? ?? '';
    if (sha == localSha || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha)) {
      return false;
    }
    await (_db.update(_db.books)..where((b) => b.id.equals(id))).write(
      BooksCompanion(
        fileSha256: Value(sha),
        filePath: Value(_plannedBookPath(id, sha)),
        fileSize: Value((row['file_size'] as num?)?.toInt() ?? 0),
        format: Value(row['format'] as String? ?? 'epub'),
        chapterCount: Value((row['chapter_count'] as num?)?.toInt() ?? 0),
        wordCount: Value((row['word_count'] as num?)?.toInt() ?? 0),
      ),
    );
    return true;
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
      final pendingOps = (await _pendingOps()).length;
      final pendingBooks = (await pendingShardBooks()).length;
      final total = pendingOps + pendingBooks;
      onProgress?.call(SyncProgress('正在准备同步', 0, total));
      // 升级前的历史会话没有 op：首次同步补齐一次（幂等，见 _backfillSessionOps）
      await _backfillSessionOps();
      final push = await _push(onProgress: onProgress);
      // 新设备首次同步（无拉取水位线）：先拉分片 + 单个压缩快照（ops-snapshot.json.gz），
      // 跳过上千个历史 ops/*.json 小文件，再增量拉取快照之后的新 op。
      final isFirstPull = (int.tryParse(await _stateOf(_kLastPullAt) ?? '') ?? 0) == 0;
      int pulledShards;
      ({int pulled, int applied, int skipped}) pull;
      var snapshotSessions = 0;
      if (isFirstPull) {
        pulledShards = await _pullShards(onProgress: onProgress);
        snapshotSessions = await _pullOpsSnapshot(onProgress: onProgress);
        pull = await _pull(onProgress: onProgress);
      } else {
        pull = await _pull(onProgress: onProgress);
        pulledShards = await _pullShards(onProgress: onProgress);
      }
      // 书籍若曾被删后恢复（或分片带回），sync_ops 里已存在但 reading_sessions
      // 缺失的会话不会被 _pull() 重放：这里按「仍在书架上的书」自动补回并更新日汇总。
      await _repairMissingBookSessions();
      // 分片/远端带来的 file_path 是别的设备的路径：归一化成本机计划路径
      // （书籍按需下载，首次打开时才拉书源文件）。
      await _normalizeCloudBookPaths();
      // 封面列表查询一次，供「补拉缺失封面」与「补传本地封面」共用，避免重复列举与无效 404。
      Set<String>? cloudCovers;
      try {
        cloudCovers = (await _store.list(_coversPrefix)).toSet();
      } catch (_) {
        cloudCovers = null;
      }
      // 云端有封面、本地文件缺失（旧版本拉取 / 清过缓存）：仅拉云端存在的封面并 12 路并发。
      await _restoreLocalCovers(
        existingCovers: cloudCovers,
        onProgress: onProgress,
      );
      onProgress?.call(SyncProgress('正在核对云端数据', total, total));
      // 本地 -> 云端：只传本次 push 的书，**只认本机发出的 op**。
      // 不能按 uploaded_at 时间窗取：拉回来的远端 op 也会被标记 uploaded_at，
      // 那样会把远端改动过的书全部重新导出、上传一遍分片（同步越用越慢）。
      final backup = await _uploadShards(push.books, onProgress: onProgress);
      // 本地有、云端没有的书源与封面：补齐上传（含之前同步失败/换桶的情况）
      onProgress?.call(SyncProgress('正在补齐本地文件', total, total));
      final files = await _backupLocalBlobs(
        existingCovers: cloudCovers,
        onProgress: onProgress,
      );
      // 维护历史 op/会话聚合快照：有新改动或云端尚无快照时更新（压缩后通常几十 KB）。
      await _maybeUploadOpsSnapshot(
        dirty: push.pushed > 0 || pull.applied > 0 || pulledShards > 0,
      );
      // 资源与阅读目标互不依赖（仅主题依赖背景）：并行同步，缩短等待时间。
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
          // 主题清单在背景之后同步：背景图先到位，主题里的文件名才能还原成本机路径。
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
      await _setState(_kLastSyncAt, '${DateTime.now().millisecondsSinceEpoch}');
      await _setState(_kLastError, '');
      return SyncResult(
        pushed: push.pushed,
        pulled: pull.pulled + (snapshotSessions > 0 ? 1 : 0),
        applied: pull.applied + pulledShards + snapshotSessions,
        skipped: pull.skipped,
        dbBytes: backup.bytes,
        dbError: backup.error,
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

  // ---- 推送 ----

  /// 历史会话补传：v2.46.0 之前记录的会话没有 session op，换设备看不到
  /// 那些时长。首次同步把**本机记录**的会话按 `opId='ses-<id>'` 补写 op
  /// （与 recordSession 同一规则，已推过的跳过），状态表置位后不再跑。
  /// 只认 deviceId 是本机的会话：从远端合并来的会话由对方设备补传，
  /// 别在这里回传（回声）。补传被中断也没关系：对端按会话 id 幂等合并，
  /// 重复应用不会重复计数。
  Future<void> _backfillSessionOps() async {
    if (await _stateOf(_kSessionsBackfilled) == '1') return;
    final rows = await (_db.select(
      _db.readingSessions,
    )..where((r) => r.deviceId.equals(_deviceId))).get();
    if (rows.isNotEmpty) {
      final existingOps = await (_db.select(
        _db.syncOps,
      )..where((r) => r.entity.equals('session'))).get();
      final hasOp = existingOps.map((e) => e.opId).toSet();
      for (final s in rows) {
        final opId = 'ses-${s.id}';
        if (hasOp.contains(opId)) continue;
        final hlc = _hlcClock.tick().encode();
        await _db
            .into(_db.syncOps)
            .insert(
              SyncOpsCompanion.insert(
                opId: opId,
                entity: 'session',
                entityId: s.bookId,
                op: 'upsert',
                payload: jsonEncode(<String, dynamic>{
                  'id': s.id,
                  'bookId': s.bookId,
                  'startedAt': s.startedAt,
                  'endedAt': s.endedAt,
                  'durationMs': s.durationMs,
                  'charsRead': s.charsRead,
                  'deviceId': s.deviceId,
                  'hlc': hlc,
                }),
                hlc: hlc,
                createdAt: s.endedAt,
              ),
            );
      }
    }
    await _setState(_kSessionsBackfilled, '1');
  }

  Future<({int pushed, Set<String> books})> _push({
    void Function(SyncProgress progress)? onProgress,
  }) async {
    final ops = await _pendingOps();
    if (ops.isEmpty) return (pushed: 0, books: <String>{});
    final touched = <String>{};
    var pushed = 0;

    // 预加载书名，避免逐条 op 查询数据库。
    final titleCache = <String, String>{};
    final bookRows = await _db
        .customSelect('SELECT id, title FROM books')
        .get();
    for (final row in bookRows) {
      final id = row.data['id'] as String?;
      final title = row.data['title'] as String?;
      if (id != null && title != null && title.isNotEmpty) {
        titleCache[id] = title;
      }
    }

    for (var i = 0; i < ops.length; i += _kPushConcurrency) {
      final chunk = ops.sublist(
        i,
        i + _kPushConcurrency > ops.length ? ops.length : i + _kPushConcurrency,
      );
      // 批次内有 book op 时先确保书源上传完成（去重）。
      final bookBlobIds = {
        for (final op in chunk)
          if (op.entity == 'book' && op.op != 'delete') op.entityId,
      };
      if (bookBlobIds.isNotEmpty) {
        await Future.wait(bookBlobIds.map(_uploadBookBlob));
      }

      // 并发上传本批 op JSON。
      await Future.wait(
        chunk.map((op) async {
          final wrapper = jsonEncode(<String, dynamic>{
            'opId': op.opId,
            'entity': op.entity,
            'entityId': op.entityId,
            'op': op.op,
            'payload': op.payload,
            'hlc': op.hlc,
            'deviceId': _deviceId,
            'createdAt': op.createdAt,
          });
          await _store.put('$_opsPrefix${op.opId}.json', utf8.encode(wrapper));
        }),
      );

      // 单事务批量标记已上传。
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await _db.transaction(() async {
        for (final op in chunk) {
          await (_db.update(_db.syncOps)..where((r) => r.seq.equals(op.seq)))
              .write(SyncOpsCompanion(uploadedAt: Value(nowMs)));
        }
      });

      for (final op in chunk) {
        // 墓碑推上去后再清云端书源/封面/分片；失败下次同步重试。
        if (op.entity == 'book' && op.op == 'delete') {
          String? sha;
          try {
            final payload = jsonDecode(op.payload);
            if (payload is Map) sha = payload['fileSha256'] as String?;
          } catch (_) {}
          await deleteCloudBook(op.entityId, fileSha256: sha);
        }
        final bookId = _bookIdOfOp(op);
        if (bookId != null) touched.add(bookId);
        pushed++;
        final title = titleCache[bookId ?? op.entityId] ?? '';
        final what = _entityLabel(op.entity);
        onProgress?.call(
          SyncProgress(
            title.isEmpty ? '正在上传本机改动' : '正在上传《$title》的$what',
            pushed,
            ops.length,
          ),
        );
      }
    }
    return (pushed: pushed, books: touched);
  }

  /// 书源文件的桶 key（内容寻址；扩展名固定 .epub 仅为历史惯例）。
  String _bookBlobKey(String fileSha256) => '$_booksPrefix$fileSha256.epub';

  /// 封面的桶 key（按书 id；导入时写一次，之后不变）。
  String _coverBlobKey(String bookId) => '$_coversPrefix$bookId.jpg';

  /// 把云端的封面拉到本地标准路径；本地已有或云端没有时返回 null/路径。
  Future<String?> _downloadCover(String bookId) async {
    final path = p.join(_libraryDir.path, 'covers', '$bookId.jpg');
    final file = File(path);
    if (await file.exists()) return path;
    try {
      final blob = await _store.get(_coverBlobKey(bookId));
      if (blob == null) return null;
      await file.parent.create(recursive: true);
      await file.writeAsBytes(blob, flush: true);
      return path;
    } catch (_) {
      return null;
    }
  }

  /// 分片应用后确保本地有封面（并把行里的 cover_path 指到本地文件）。
  Future<void> _ensureCoverForBook(String bookId) async {
    final row = await _db
        .customSelect(
          'SELECT cover_path FROM books WHERE id = ?',
          variables: [Variable.withString(bookId)],
        )
        .getSingleOrNull();
    if (row == null) return;
    final current = row.data['cover_path'] as String?;
    final local = await _downloadCover(bookId);
    if (local == null || local == current) return;
    await (_db.update(_db.books)..where((b) => b.id.equals(bookId))).write(
      BooksCompanion(coverPath: Value(local)),
    );
  }

  /// 本地有书、封面文件却不在时，从云端补回（旧版本拉取 / 清过缓存）。
  ///
  /// 若已提前拿到 [existingCovers]（云端 `covers/` 列表），先过滤掉云端不存在的封面，
  /// 避免对无封面书籍发无效 404 请求，剩余缺口按 12 路并发下载。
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

  /// 新设备首次同步时下载聚合快照（`ops-snapshot.json.gz`）：
  /// 1 次下载即可导入全部历史阅读会话并标记历史 `knownOpIds`，
  /// 让后续 `_pull()` 跳过上千个已合并的小 `ops/*.json` 文件。
  Future<int> _pullOpsSnapshot({
    void Function(SyncProgress progress)? onProgress,
  }) async {
    try {
      final rawBytes = await _store.get(_opsSnapshotKey);
      if (rawBytes == null || rawBytes.isEmpty) return 0;
      onProgress?.call(const SyncProgress('正在应用历史阅读快照', 0, 1));
      final decoded = jsonDecode(utf8.decode(gzip.decode(rawBytes)));
      if (decoded is! Map) return 0;

      final sessionsRaw = decoded['sessions'];
      final knownOpIdsRaw = decoded['knownOpIds'];
      final maxOpModifiedAt = (decoded['maxOpModifiedAt'] as num?)?.toInt() ?? 0;

      final existingSessionRows = await _db
          .customSelect('SELECT id FROM reading_sessions')
          .get();
      final existingSessionIds = {
        for (final r in existingSessionRows)
          if (r.data['id'] is String) r.data['id'] as String,
      };

      var insertedSessions = 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      await _db.transaction(() async {
        if (sessionsRaw is List) {
          for (final item in sessionsRaw) {
            if (item is! Map) continue;
            final id = item['id'] as String? ?? '';
            final bookId = item['bookId'] as String? ?? '';
            final startedAt = (item['startedAt'] as num?)?.toInt() ?? 0;
            final endedAt = (item['endedAt'] as num?)?.toInt() ?? 0;
            final durationMs = (item['durationMs'] as num?)?.toInt() ?? 0;
            final charsRead = (item['charsRead'] as num?)?.toInt() ?? 0;
            final deviceId = item['deviceId'] as String? ?? '';
            if (id.isEmpty ||
                durationMs <= 0 ||
                startedAt <= 0 ||
                endedAt <= startedAt ||
                existingSessionIds.contains(id)) {
              continue;
            }
            await _db
                .into(_db.readingSessions)
                .insert(
                  ReadingSessionRow(
                    id: id,
                    bookId: bookId,
                    startedAt: startedAt,
                    endedAt: endedAt,
                    durationMs: durationMs,
                    charsRead: charsRead < 0 ? 0 : charsRead,
                    deviceId: deviceId,
                  ),
                  mode: InsertMode.insertOrIgnore,
                );
            existingSessionIds.add(id);
            insertedSessions++;
          }
        }

        if (knownOpIdsRaw is List && knownOpIdsRaw.isNotEmpty) {
          final existingOps = await _knownOpIds();
          await _db.batch((b) {
            for (final rawId in knownOpIdsRaw) {
              if (rawId is! String ||
                  rawId.isEmpty ||
                  existingOps.contains(rawId)) {
                continue;
              }
              b.insert(
                _db.syncOps,
                SyncOpsCompanion.insert(
                  opId: rawId,
                  entity: 'snapshot',
                  entityId: '',
                  op: 'upsert',
                  payload: '{}',
                  hlc: '',
                  createdAt: nowMs,
                  uploadedAt: const Value(0),
                ),
                mode: InsertMode.insertOrIgnore,
              );
              existingOps.add(rawId);
            }
          });
        }
      });

      if (insertedSessions > 0) {
        await _db.rebuildSessionStatistics();
        bumpStatsRevision();
      }
      if (maxOpModifiedAt > 0) {
        await _setState(_kLastPullAt, '$maxOpModifiedAt');
      }
      return insertedSessions;
    } catch (_) {
      // 快照损坏或不存在时静默回退到常规 _pull()，不影响同步正确性。
      return 0;
    }
  }

  /// 将本机已同步的 `reading_sessions` 与 `knownOpIds` 压缩打包上传为聚合快照，
  /// 供新设备首次同步快速拉取；旧设备仍可继续读取 `ops/*.json`，完全向后兼容。
  Future<void> _maybeUploadOpsSnapshot({required bool dirty}) async {
    try {
      if (!dirty && await _store.exists(_opsSnapshotKey)) return;
      final sessions = await _db.select(_db.readingSessions).get();
      final opRows = await _db
          .customSelect(
            "SELECT op_id FROM sync_ops WHERE op_id != '' AND uploaded_at IS NOT NULL",
          )
          .get();
      if (sessions.isEmpty && opRows.isEmpty) return;

      final knownOpIds = <String>[
        for (final r in opRows)
          if (r.data['op_id'] is String) r.data['op_id'] as String,
      ];
      final watermark = int.tryParse(await _stateOf(_kLastPullAt) ?? '') ?? 0;
      final payload = <String, dynamic>{
        'v': 1,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
        'maxOpModifiedAt': watermark,
        'knownOpIds': knownOpIds,
        'sessions': [
          for (final s in sessions)
            <String, dynamic>{
              'id': s.id,
              'bookId': s.bookId,
              'startedAt': s.startedAt,
              'endedAt': s.endedAt,
              'durationMs': s.durationMs,
              'charsRead': s.charsRead,
              'deviceId': s.deviceId,
            },
        ],
      };
      final gz = Uint8List.fromList(
        gzip.encode(utf8.encode(jsonEncode(payload))),
      );
      await _store.put(_opsSnapshotKey, gz);
    } catch (_) {
      // 快照上传失败不阻塞主同步流程
    }
  }

  /// 上传书源文件（按 sha256 内容寻址）。
  Future<void> _uploadBookBlob(String bookId) async {
    final row = await _db.bookDao.getById(bookId);
    if (row == null) return;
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

  @override
  Future<bool> clearLocalBookCache(String bookId) async {
    final row = await _db.bookDao.getById(bookId);
    if (row == null) return false;
    // 先确保云端有备份；没有就绝不动本地文件（否则不可恢复）。
    await _uploadBookBlob(bookId);
    if (!await isBookBackedUp(bookId)) return false;
    try {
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
      // 封面与分片都按书 id 存放。
      await _store.delete(_coverBlobKey(bookId));
      await _store.delete('$_shardsPrefix$bookId.json');
    } catch (_) {
      // 云端删除失败不影响本地删除；下次同步推送墓碑时会再次尝试
    }
  }

  @override
  Future<bool> ensureBookFileLocal(String bookId) async {
    final row = await _db.bookDao.getById(bookId);
    if (row == null) return false;
    final file = File(row.filePath);
    if (await file.exists()) return true;
    try {
      final blob = await _store.get(_bookBlobKey(row.fileSha256));
      if (blob == null) return false;
      await file.parent.create(recursive: true);
      await file.writeAsBytes(blob, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  // ---- 拉取 ----

  /// 拉取云端 ops：**增量**——按对象的服务端修改时间过滤，只处理比上次
  /// 拉取新的 op。已知 op 直接按对象 key（`ops/<opId>.json`）跳过，连下载
  /// 都不做；只有真正要应用的 op 才报「正在同步《书名》」，避免看起来像
  /// 「所有书都同步了一遍」。
  ///
  /// 水位线存 `sync.lastPullAt`（取已成功下载对象的最大修改时间），
  /// 并回看 10 分钟兜底设备时钟偏差；opId 幂等比对改为一次性读出
  /// 本地全部 opId（原来一条 op 一次 DB 查询）。
  Future<({int pulled, int applied, int skipped})> _pull({
    void Function(SyncProgress progress)? onProgress,
  }) async {
    final entries = await _store.listDetailed(_opsPrefix);
    var pulled = 0;
    var applied = 0;
    var skipped = 0;
    final watermarkRaw = await _stateOf(_kLastPullAt);
    final watermark = int.tryParse(watermarkRaw ?? '') ?? 0;
    final cutoff = watermark - _pullLookbackMs;
    final known = await _knownOpIds();
    var maxSeen = watermark;
    var statsDirty = false;
    final candidates = entries.where((entry) {
      if (!entry.key.endsWith('.json')) return false;
      // 修改时间取不到（0）时按「可能更新」处理，宁可多拉。
      final keyOpId = _opIdFromKey(entry.key);
      final isSession = keyOpId?.startsWith('ses-') ?? false;
      if (!isSession &&
          entry.modifiedAtMs > 0 &&
          entry.modifiedAtMs <= cutoff) {
        return false;
      }
      // 对象名就是 opId：已知 op 直接按 key 跳过，连下载都不做。
      if (keyOpId != null && known.contains(keyOpId)) {
        skipped++;
        if (entry.modifiedAtMs > maxSeen) maxSeen = entry.modifiedAtMs;
        return false;
      }
      return true;
    }).toList(growable: false);

    // 预加载书名映射，避免逐条 op 查询数据库。
    final titleCache = <String, String>{};
    if (candidates.isNotEmpty) {
      final bookRows = await _db
          .customSelect('SELECT id, title FROM books')
          .get();
      for (final row in bookRows) {
        final id = row.data['id'] as String?;
        final title = row.data['title'] as String?;
        if (id != null && title != null && title.isNotEmpty) {
          titleCache[id] = title;
        }
      }
    }

    // 按批次并发下载，按原序在单个事务中落库（新设备首同步提速约 10x）。
    for (var i = 0; i < candidates.length; i += _kPullConcurrency) {
      final chunk = candidates.sublist(
        i,
        i + _kPullConcurrency > candidates.length
            ? candidates.length
            : i + _kPullConcurrency,
      );
      final downloaded = await Future.wait(
        chunk.map((entry) async => (entry, await _store.get(entry.key))),
      );
      final opsToApply = <Map<String, dynamic>>[];
      for (final (entry, bytes) in downloaded) {
        if (bytes == null) continue; // 下载失败：不推进水位线，下次重试
        pulled++;
        if (entry.modifiedAtMs > maxSeen) maxSeen = entry.modifiedAtMs;
        Map<String, dynamic> op;
        try {
          op = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        } catch (_) {
          continue; // 坏对象跳过，不阻塞其它操作
        }
        final opId = op['opId'] as String?;
        if (opId == null) continue;
        if (known.contains(opId)) {
          skipped++;
          continue;
        }
        final entityId = op['entityId'] as String? ?? '';
        final entity = op['entity'] as String? ?? '';
        if (entity == 'book') {
          final rawPayload = op['payload'];
          if (rawPayload is String) {
            try {
              final decoded = jsonDecode(rawPayload);
              if (decoded is Map && decoded['title'] is String) {
                final title = (decoded['title'] as String).trim();
                if (title.isNotEmpty && entityId.isNotEmpty) {
                  titleCache[entityId] = title;
                }
              }
            } catch (_) {}
          }
        }
        final cachedTitle = titleCache[entityId] ?? '';
        onProgress?.call(
          SyncProgress(
            cachedTitle.isEmpty
                ? '正在同步云端数据'
                : '正在同步《$cachedTitle》的${_entityLabel(entity)}',
            pulled,
            candidates.length,
          ),
        );
        known.add(opId);
        opsToApply.add(op);
      }

      if (opsToApply.isNotEmpty) {
        await _db.transaction(() async {
          for (final op in opsToApply) {
            final opId = op['opId'] as String;
            final entity = op['entity'] as String? ?? 'unknown';
            if (entity == 'session') statsDirty = true;
            await _applyRemoteOpBody(op, notifyStats: false);
            await _db
                .into(_db.syncOps)
                .insert(
                  SyncOpsCompanion.insert(
                    opId: opId,
                    entity: entity,
                    entityId: op['entityId'] as String? ?? '',
                    op: op['op'] as String? ?? 'upsert',
                    payload: op['payload'] as String? ?? '{}',
                    hlc: op['hlc'] as String? ?? _hlcClock.tick().encode(),
                    createdAt:
                        (op['createdAt'] as num?)?.toInt() ??
                        DateTime.now().millisecondsSinceEpoch,
                    // 远端来的 op 不是本机改动：用 0 标记，别再当成待上传/待传分片。
                    uploadedAt: const Value(0),
                  ),
                  mode: InsertMode.insertOrIgnore,
                );
            applied++;
          }
        });
      }
    }
    if (statsDirty) bumpStatsRevision();
    if (maxSeen > watermark) {
      await _setState(_kLastPullAt, '$maxSeen');
    }
    return (pulled: pulled, applied: applied, skipped: skipped);
  }

  /// 本地 sync_ops 里已见过的全部 opId（仅查 op_id 列，避免加载大 payload）。
  Future<Set<String>> _knownOpIds() async {
    final rows = await _db
        .customSelect("SELECT op_id FROM sync_ops WHERE op_id != ''")
        .get();
    return {
      for (final row in rows)
        if (row.data['op_id'] is String) row.data['op_id'] as String,
    };
  }

  /// 从对象 key 取 opId（写入时固定为 `ops/<opId>.json`）。
  String? _opIdFromKey(String key) {
    final name = key.split('/').last;
    if (!name.endsWith('.json')) return null;
    return name.substring(0, name.length - '.json'.length);
  }

  /// 合并一条远端操作（假设调用方已开启事务）。
  Future<void> _applyRemoteOpBody(
    Map<String, dynamic> op, {
    bool notifyStats = true,
  }) async {
    final entity = op['entity'] as String? ?? '';
    final payloadRaw = op['payload'] as String? ?? '{}';
    final Map<String, dynamic> payload;
    try {
      payload = jsonDecode(payloadRaw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final remoteHlc = payload['hlc'] as String? ?? op['hlc'] as String? ?? '';
    switch (entity) {
      case 'book':
        await _mergeBook(payload, remoteHlc);
      case 'progress':
        await _mergeProgress(payload, remoteHlc);
      case 'annotation':
        await _mergeAnnotation(payload, remoteHlc);
      case 'bookmark':
        await _mergeBookmark(payload, remoteHlc);
      case 'session':
        await _mergeSession(payload, notifyStats: notifyStats);
      default:
        break; // 未知实体（未来版本）静默跳过，向前兼容
    }
  }

  /// 补回「书籍仍在书架、但会话明细缺失」的历史会话 op（幂等）。
  ///
  /// 常见场景：某本书曾收到删除墓碑触发 `deleteBookSessions`，后来书籍恢复/
  /// 重新同步回来，但 `sync_ops` 里仍留有 `ses-<id>` 记录导致 `_pull()` 永久跳过。
  /// 只修复当前 `books` 表中未删除书籍的会话，不会把已删除书籍的会话复活。
  Future<void> _repairMissingBookSessions() async {
    final liveBooks = await (_db.select(
      _db.books,
    )..where((b) => b.deletedAt.isNull())).get();
    if (liveBooks.isEmpty) return;
    final liveBookIds = {for (final b in liveBooks) b.id};

    final existingSessions = await _db.select(_db.readingSessions).get();
    final existingIds = {for (final s in existingSessions) s.id};

    final sessionOps = await (_db.select(
      _db.syncOps,
    )..where((o) => o.entity.equals('session'))).get();

    var repaired = 0;
    for (final op in sessionOps) {
      if (!liveBookIds.contains(op.entityId)) continue;
      final idFromOp = op.opId.startsWith('ses-')
          ? op.opId.substring('ses-'.length)
          : '';
      if (idFromOp.isNotEmpty && existingIds.contains(idFromOp)) continue;
      Map<String, dynamic> payload;
      try {
        payload = jsonDecode(op.payload) as Map<String, dynamic>;
      } catch (_) {
        continue;
      }
      final sid = payload['id'] as String? ?? '';
      if (sid.isEmpty || existingIds.contains(sid)) continue;
      await _db.transaction(() => _mergeSession(payload));
      existingIds.add(sid);
      repaired++;
    }
    if (repaired > 0) bumpStatsRevision();
  }

  /// 按会话 id 去重，在同一事务更新明细和按日统计。
  Future<void> _mergeSession(
    Map<String, dynamic> payload, {
    bool notifyStats = true,
  }) async {
    final id = payload['id'] as String? ?? '';
    final bookId = payload['bookId'] as String? ?? '';
    final startedAt = (payload['startedAt'] as num?)?.toInt() ?? 0;
    final endedAt = (payload['endedAt'] as num?)?.toInt() ?? 0;
    final durationMs = (payload['durationMs'] as num?)?.toInt() ?? 0;
    final charsRead = (payload['charsRead'] as num?)?.toInt() ?? 0;
    final deviceId = payload['deviceId'] as String? ?? '';
    if (id.isEmpty ||
        durationMs <= 0 ||
        startedAt <= 0 ||
        endedAt <= startedAt) {
      return;
    }
    final existing = await (_db.select(
      _db.readingSessions,
    )..where((r) => r.id.equals(id))).getSingleOrNull();
    if (existing != null) return; // 幂等：同一会话只算一次
    await _db.insertSessionWithStats(
      ReadingSessionRow(
        id: id,
        bookId: bookId,
        startedAt: startedAt,
        endedAt: endedAt,
        durationMs: durationMs,
        charsRead: charsRead < 0 ? 0 : charsRead,
        deviceId: deviceId,
      ),
    );
    // 远端会话合并进当日聚合：通知可见的首页/统计页重拉
    if (notifyStats) bumpStatsRevision();
  }

  // ---- 实体合并 ----

  Future<void> _mergeBook(
    Map<String, dynamic> payload,
    String remoteHlc,
  ) async {
    // 删除墓碑：payload 只有 id/deletedAt/fileSha256（没有完整书籍字段），
    // 不能走 bookFromJson。按 HLC 判断后删除本地整本书及关联数据。
    final tombstoneId = payload['id'] as String?;
    final deletedAt = (payload['deletedAt'] as num?)?.toInt();
    if (tombstoneId != null && deletedAt != null && payload['title'] == null) {
      final local = await _db.bookDao.getById(tombstoneId);
      if (local == null || !_isNewer(remoteHlc, local.hlc)) return;
      await (_db.delete(
        _db.readingProgress,
      )..where((t) => t.bookId.equals(tombstoneId))).go();
      await _db.deleteBookSessions(tombstoneId);
      await (_db.delete(
        _db.chapters,
      )..where((t) => t.bookId.equals(tombstoneId))).go();
      await (_db.delete(
        _db.annotations,
      )..where((t) => t.bookId.equals(tombstoneId))).go();
      await (_db.delete(
        _db.bookmarks,
      )..where((t) => t.bookId.equals(tombstoneId))).go();
      await (_db.delete(
        _db.books,
      )..where((t) => t.id.equals(tombstoneId))).go();
      try {
        await _db.customStatement('DELETE FROM book_fts WHERE book_id = ?', [
          tombstoneId,
        ]);
      } catch (_) {
        // FTS 是派生表，删不掉不影响主流程
      }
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
      return;
    }
    final Book remote;
    try {
      remote = bookFromJson(payload);
    } catch (_) {
      return;
    }
    final local = await _db.bookDao.getById(remote.id);
    if (local != null) {
      // LWW：远端更新才覆盖元数据（书源文件保留本地路径）
      if (_isNewer(remoteHlc, local.hlc)) {
        final contentChanged =
            remote.fileSha256 != local.fileSha256 &&
            RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(remote.fileSha256);
        if (contentChanged) {
          await (_db.delete(
            _db.chapters,
          )..where((c) => c.bookId.equals(remote.id))).go();
        }
        await (_db.update(
          _db.books,
        )..where((r) => r.id.equals(remote.id))).write(
          BooksCompanion(
            fileSha256: Value(
              contentChanged ? remote.fileSha256 : local.fileSha256,
            ),
            filePath: Value(
              contentChanged
                  ? _plannedBookPath(remote.id, remote.fileSha256)
                  : local.filePath,
            ),
            fileSize: Value(contentChanged ? remote.fileSize : local.fileSize),
            format: Value(contentChanged ? remote.format.name : local.format),
            chapterCount: Value(
              contentChanged ? remote.chapterCount : local.chapterCount,
            ),
            wordCount: Value(
              contentChanged ? remote.wordCount : local.wordCount,
            ),
            title: Value(remote.title),
            author: Value(remote.author),
            language: Value(remote.language),
            description: Value(remote.description),
            updatedAt: Value(remote.updatedAt),
            lastOpenedAt: Value(remote.lastOpenedAt),
            finishedAt: Value(remote.finishedAt),
            isFinished: Value(remote.isFinished),
            readStatus: Value(remote.readStatus.name),
            isArchived: Value(remote.isArchived),
            rating: Value(remote.rating),
            review: Value(remote.review),
            tags: Value(remote.tags.isEmpty ? null : jsonEncode(remote.tags)),
            category: Value(remote.category),
            pinnedAt: Value(remote.pinnedAt),
            // 旧设备不包含收藏字段，不应清掉本地收藏。
            isFavorite: Value(
              payload.containsKey('isFavorite')
                  ? remote.isFavorite
                  : local.isFavorite,
            ),
            // 同理：旧版本（v3.12.0 及以前）不带精排字段，不能把本机按书
            // 打开的精排同步成关。
            preciseTypesetting: Value(
              payload.containsKey('preciseTypesetting')
                  ? remote.preciseTypesetting
                  : local.preciseTypesetting,
            ),
            deletedAt: Value(remote.deletedAt),
            hlc: Value(remote.hlc),
            deviceId: Value(remote.deviceId),
          ),
        );
      }
      if (remote.deletedAt == null) await _ensureCoverForBook(remote.id);
      return;
    }
    // 本地没有：**按需下载**——同步只落书籍元数据（含封面），书源文件
    // 留在云端；首次打开时由 `ensureBookFileLocal` 拉回。新设备同步
    // 不再把所有书源文件一口气下载到本地（v2.30.0）。
    if (remote.deletedAt != null) return; // 墓碑且本地无实体，无需处理
    final bookPath = _plannedBookPath(remote.id);

    // 封面：优先从桶拉（小文件，书架展示需要）；旧版本同步的远端路径
    // 若在本机存在则兜底。
    final downloadedCover = await _downloadCover(remote.id);
    final remoteCover = remote.coverPath;
    final coverPath =
        downloadedCover ??
        (remoteCover != null &&
                remoteCover.isNotEmpty &&
                await File(remoteCover).exists()
            ? remoteCover
            : null);

    await _db
        .into(_db.books)
        .insert(
          _bookRowCompanion(remote, bookPath, coverPath: coverPath),
          mode: InsertMode.insertOrIgnore,
        );
  }

  /// 本地书源文件的计划路径（按需下载时落在这里）。
  String _plannedBookPath(String bookId, [String? sha]) => p.join(
    _libraryDir.path,
    'books',
    sha == null ? '$bookId.epub' : '${bookId}_$sha.epub',
  );

  /// 归一化云端书籍的本地路径：分片/远端带来的 `file_path` 是别的设备
  /// 上的路径，本机文件不在时改写为本机计划路径，按需下载才落对地方。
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
        if (path.isEmpty) {
          await (_db.update(_db.books)..where((b) => b.id.equals(id))).write(
            BooksCompanion(filePath: Value(_plannedBookPath(id))),
          );
          continue;
        }
        if (await File(path).exists()) continue;
        final sha = row.data['file_sha256'] as String? ?? '';
        final planned = _plannedBookPath(
          id,
          RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha) ? sha : null,
        );
        if (path == planned) continue;
        await (_db.update(_db.books)..where((b) => b.id.equals(id))).write(
          BooksCompanion(filePath: Value(planned)),
        );
      }
    } catch (_) {
      // 归一化失败不阻塞同步（下次同步再试）
    }
  }

  BooksCompanion _bookRowCompanion(
    Book b,
    String filePath, {
    String? coverPath,
  }) => BooksCompanion.insert(
    id: b.id,
    title: b.title,
    author: Value(b.author),
    series: Value(b.series),
    seriesIndex: Value(b.seriesIndex),
    language: Value(b.language),
    description: Value(b.description),
    format: b.format.name,
    filePath: filePath,
    fileSha256: b.fileSha256,
    fileSize: b.fileSize,
    coverPath: Value(coverPath),
    chapterCount: Value(b.chapterCount),
    wordCount: Value(b.wordCount),
    addedAt: b.addedAt,
    updatedAt: b.updatedAt,
    lastOpenedAt: Value(b.lastOpenedAt),
    finishedAt: Value(b.finishedAt),
    isFinished: Value(b.isFinished),
    readStatus: Value(b.readStatus.name),
    isArchived: Value(b.isArchived),
    rating: Value(b.rating),
    review: Value(b.review),
    tags: Value(b.tags.isEmpty ? null : jsonEncode(b.tags)),
    category: Value(b.category),
    pinnedAt: Value(b.pinnedAt),
    isFavorite: Value(b.isFavorite),
    preciseTypesetting: Value(b.preciseTypesetting),
    deletedAt: Value(b.deletedAt),
    metaJson: Value(b.metaJson),
    hlc: b.hlc,
    deviceId: b.deviceId,
  );

  Future<void> _mergeProgress(
    Map<String, dynamic> payload,
    String remoteHlc,
  ) async {
    final bookId = payload['bookId'] as String?;
    if (bookId == null) return;
    final remotePercent = (payload['percent'] as num?)?.toDouble() ?? 0;
    final remoteFurthest =
        (payload['furthestPercent'] as num?)?.toDouble() ?? 0;
    final local = await _db.progressDao.getForBook(bookId);

    if (local == null) {
      await _db.progressDao.upsert(
        ReadingProgressRow(
          bookId: bookId,
          locator: payload['locator'] as String? ?? '{}',
          percent: remotePercent,
          furthestLocator: payload['furthestLocator'] as String?,
          furthestPercent: remoteFurthest,
          updatedAt:
              (payload['createdAt'] as num?)?.toInt() ??
              DateTime.now().millisecondsSinceEpoch,
          hlc: remoteHlc,
          deviceId: payload['deviceId'] as String? ?? '',
        ),
      );
      return;
    }

    // 当前进度 LWW
    final lww = _isNewer(remoteHlc, local.hlc);
    // 最远进度取 max，永不回退
    final takeFurthest = remoteFurthest > local.furthestPercent;
    if (!lww && !takeFurthest) return;
    await _db.progressDao.upsert(
      local.copyWith(
        locator: lww
            ? (payload['locator'] as String? ?? local.locator)
            : local.locator,
        percent: lww ? remotePercent : local.percent,
        furthestLocator: Value(
          takeFurthest
              ? (payload['furthestLocator'] as String? ?? local.furthestLocator)
              : local.furthestLocator,
        ),
        furthestPercent: takeFurthest ? remoteFurthest : local.furthestPercent,
        hlc: lww ? remoteHlc : local.hlc,
        deviceId: lww
            ? (payload['deviceId'] as String? ?? local.deviceId)
            : local.deviceId,
      ),
    );
  }

  Future<void> _mergeAnnotation(
    Map<String, dynamic> payload,
    String remoteHlc,
  ) async {
    final id = payload['id'] as String?;
    final bookId = payload['bookId'] as String?;
    if (id == null || bookId == null) return;
    final existing = await _annotationById(id);
    if (existing != null && !_isNewer(remoteHlc, existing.hlc)) return;
    final deleted = payload['deletedAt'] as num?;
    await _db
        .into(_db.annotations)
        .insertOnConflictUpdate(
          AnnotationRow(
            id: id,
            bookId: bookId,
            type: payload['type'] as String? ?? 'highlight',
            color: payload['color'] as String? ?? 'yellow',
            locatorStart: payload['locatorStart'] as String? ?? '{}',
            locatorEnd: payload['locatorEnd'] as String? ?? '{}',
            quotedText: payload['quotedText'] as String?,
            note: payload['note'] as String?,
            createdAt:
                (payload['createdAt'] as num?)?.toInt() ??
                DateTime.now().millisecondsSinceEpoch,
            updatedAt:
                (payload['createdAt'] as num?)?.toInt() ??
                DateTime.now().millisecondsSinceEpoch,
            deletedAt: deleted?.toInt(),
            hlc: remoteHlc,
            deviceId: payload['deviceId'] as String? ?? '',
          ),
        );
  }

  Future<void> _mergeBookmark(
    Map<String, dynamic> payload,
    String remoteHlc,
  ) async {
    final id = payload['id'] as String?;
    final bookId = payload['bookId'] as String?;
    if (id == null || bookId == null) return;
    final existing = await _bookmarkById(id);
    if (existing != null && !_isNewer(remoteHlc, existing.hlc)) return;
    final deleted = payload['deletedAt'] as num?;
    await _db
        .into(_db.bookmarks)
        .insertOnConflictUpdate(
          BookmarkRow(
            id: id,
            bookId: bookId,
            locator: payload['locator'] as String? ?? '{}',
            label: payload['label'] as String?,
            createdAt:
                (payload['createdAt'] as num?)?.toInt() ??
                DateTime.now().millisecondsSinceEpoch,
            deletedAt: deleted?.toInt(),
            hlc: remoteHlc,
            deviceId: payload['deviceId'] as String? ?? '',
          ),
        );
  }

  // ---- 内部工具 ----

  Future<List<SyncOpRow>> _pendingOps() =>
      (_db.select(_db.syncOps)
            ..where((r) => r.uploadedAt.isNull())
            ..orderBy([(r) => OrderingTerm.asc(r.seq)]))
          .get();

  Future<AnnotationRow?> _annotationById(String id) => (_db.select(
    _db.annotations,
  )..where((r) => r.id.equals(id))).getSingleOrNull();

  Future<BookmarkRow?> _bookmarkById(String id) => (_db.select(
    _db.bookmarks,
  )..where((r) => r.id.equals(id))).getSingleOrNull();

  /// 同步进度里的「在同步什么」：书籍信息 / 阅读进度 / 笔记 / 书签 /
  /// 阅读时长。
  String _entityLabel(String entity) => switch (entity) {
    'book' => '书籍信息',
    'progress' => '阅读进度',
    'annotation' => '笔记',
    'bookmark' => '书签',
    'session' => '阅读时长',
    _ => '阅读数据',
  };

  /// 同步自定义阅读字体（字体文件 + 清单）。
  ///
  /// 字体不是书籍数据，不进 `sync_ops`：上传按 sha256 内容寻址，清单放在
  /// `spaces/<空间>/fonts/manifest.json`；拉取侧补进本机字体目录与 prefs
  /// `reader.fonts`，`ReaderFontsController` 同步后刷新即可选到。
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

  /// 背景图也走同步：spaces/<空间>/backgrounds/* + manifest。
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

  /// 背景音乐（导入音频）也走同步：spaces/<空间>/music/* + manifest。
  ///
  /// 音频落在应用支持目录 `music/`，与 `AudioLibraryController` 同目录同
  /// prefs 清单；内置曲目在 APK 里，不参与同步。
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

  /// 自定义阅读主题清单也走同步（`spaces/<空间>/themes.json`）。
  ///
  /// 背景图必须已经同步过：主题里只存图片文件名，本机路径在这里还原。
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

  /// 书名缓存（同步进度文案用；一次同步内同一本书只查一次）。
  final Map<String, String> _titleCache = <String, String>{};

  /// 取书名；查不到回退成 id 前 6 位，保证进度文案不空白。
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
    } catch (_) {
      // 查不到就用 id
    }
    if (title.isEmpty) {
      title = id.length > 6 ? id.substring(0, 6) : id;
    }
    _titleCache[id] = title;
    return title;
  }

  /// HLC 字符串定宽可排序：比较即时间序。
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
