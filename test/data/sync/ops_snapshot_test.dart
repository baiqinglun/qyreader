/// 新设备首次同步通过聚合快照（ops-snapshot.json.gz）跳过历史 ops/*.json 小文件。
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/core/db/app_database.dart';
import 'package:qy_reader/core/hlc.dart';
import 'package:qy_reader/data/repositories/stats_repository_impl.dart';
import 'package:qy_reader/data/repositories/sync_repository_impl.dart';
import 'package:qy_reader/data/sync/local_object_store.dart';
import 'package:qy_reader/domain/sync/object_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 记录每个 key 的 get 次数，用于验证新设备跳过了历史 ops/*.json。
class _CountingStore implements ObjectStore {
  _CountingStore(this.inner);

  final ObjectStore inner;
  final List<String> fetchedKeys = <String>[];

  @override
  Future<void> put(String key, List<int> bytes) => inner.put(key, bytes);

  @override
  Future<List<int>?> get(String key) {
    fetchedKeys.add(key);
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

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('新设备首次同步拉取快照后跳过历史 ops/*.json，并保留完整阅读统计', () async {
    final root = await Directory.systemTemp.createTemp('qy_sync_snap_');
    final libA = await Directory.systemTemp.createTemp('qy_lib_a_');
    final libB = await Directory.systemTemp.createTemp('qy_lib_b_');
    final dbA = AppDatabase(NativeDatabase.memory());
    final dbB = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      await dbA.close();
      await dbB.close();
      if (await root.exists()) await root.delete(recursive: true);
      if (await libA.exists()) await libA.delete(recursive: true);
      if (await libB.exists()) await libB.delete(recursive: true);
    });

    final baseStore = LocalObjectStore(root);
    final clockA = HlcClock(deviceId: 'devA0001');
    final statsA = StatsRepositoryImpl(
      db: dbA,
      deviceId: 'devA0001',
      hlcClock: clockA,
    );
    final syncA = SyncRepositoryImpl(
      db: dbA,
      store: baseStore,
      spaceId: 'default',
      deviceId: 'devA0001',
      libraryDir: libA,
      hlcClock: clockA,
    );

    // 设备 A 产生 15 条历史阅读会话（每条 1 分钟）
    final baseTime = DateTime(2026, 12, 20, 10, 0).millisecondsSinceEpoch;
    for (var i = 0; i < 15; i++) {
      final start = baseTime + i * 120000;
      await statsA.recordSession(
        bookId: 'book-1',
        startedAt: start,
        endedAt: start + 60000,
        charsRead: 200,
        countedDurationMs: 60000,
      );
    }

    final resA = await syncA.syncNow();
    expect(resA.error, isNull);
    expect(await baseStore.exists('spaces/default/ops-snapshot.json.gz'), isTrue);

    // 新设备 B 首次同步：用计数包装检查下载了哪些 key
    final countingB = _CountingStore(baseStore);
    final clockB = HlcClock(deviceId: 'devB0002');
    final statsB = StatsRepositoryImpl(
      db: dbB,
      deviceId: 'devB0002',
      hlcClock: clockB,
    );
    final syncB = SyncRepositoryImpl(
      db: dbB,
      store: countingB,
      spaceId: 'default',
      deviceId: 'devB0002',
      libraryDir: libB,
      hlcClock: clockB,
    );

    final resB = await syncB.syncNow();
    expect(resB.error, isNull);

    // 验证：新设备下载了 1 次快照，0 次历史 ops/ses-*.json！
    expect(
      countingB.fetchedKeys,
      contains('spaces/default/ops-snapshot.json.gz'),
    );
    final fetchedOps = countingB.fetchedKeys
        .where((k) => k.startsWith('spaces/default/ops/'))
        .toList();
    expect(fetchedOps, isEmpty);

    // 验证：阅读会话明细与 daily_stats 全部完整一致（15 分钟）
    final overviewB = await statsB.overview();
    expect(overviewB.totalDurationMs, 15 * 60000);
    expect(overviewB.totalChars, 15 * 200);
  });
}
