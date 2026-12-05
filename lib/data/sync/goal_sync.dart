import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/stats_revision.dart';
import '../../domain/sync/object_store.dart';

/// Per-device goal snapshots avoid overwriting concurrent updates from another device.
class GoalSync {
  GoalSync({
    required this.store,
    required this.spaceId,
    required this.deviceId,
    required this.prefs,
  });
  final ObjectStore store;
  final String spaceId;
  final String deviceId;
  final SharedPreferences prefs;

  static const dailyKey = 'stats.dailyGoalMinutes';
  static const yearlyKey = 'home.yearlyGoalBooks';
  static const keys = [dailyKey, yearlyKey];
  static String _atKey(String key) => 'sync.goal.$key.at';
  static String _originKey(String key) => 'sync.goal.$key.origin';

  /// Marks an explicit local edit; old unmarked values remain eligible for migration.
  static Future<void> save(
    SharedPreferences prefs,
    String key,
    int value,
  ) async {
    final previous = prefs.getInt(_atKey(key)) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    await prefs.setInt(key, value);
    await prefs.setInt(_atKey(key), now > previous ? now : previous + 1);
    await prefs.remove(_originKey(key));
  }

  bool _valid(String key, Object? value) =>
      value is int &&
      (key == dailyKey
          ? value >= 0 && value <= 600
          : value >= 1 && value <= 999);

  Map<String, dynamic> _local() {
    final result = <String, dynamic>{};
    for (final key in keys) {
      final value = prefs.getInt(key);
      if (!_valid(key, value)) continue;
      final origin = prefs.getString(_originKey(key));
      result[key] = {
        'value': value,
        'at': prefs.getInt(_atKey(key)) ?? 0,
        'origin': origin == null || origin.isEmpty ? deviceId : origin,
      };
    }
    return result;
  }

  bool _newer(Map candidate, Map current) {
    final a = candidate['at'] as int;
    final b = current['at'] as int;
    return a > b ||
        (a == b &&
            (candidate['origin'] as String).compareTo(
                  current['origin'] as String,
                ) >
                0);
  }

  Future<void> run() async {
    final prefix = 'spaces/$spaceId/goals/';
    final ownKey = '$prefix${Uri.encodeComponent(deviceId)}.json';
    final local = _local();
    if (local.isNotEmpty) {
      await store.put(ownKey, utf8.encode(jsonEncode(local)));
    }
    final winners = <String, Map>{
      for (final e in local.entries) e.key: e.value as Map,
    };
    for (final path in await store.list(prefix)) {
      if (path == ownKey || !path.endsWith('.json')) continue;
      final bytes = await store.get(path);
      if (bytes == null) throw StateError('阅读目标同步文件读取失败');
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) throw const FormatException('阅读目标同步文件格式错误');
      for (final key in keys) {
        final row = decoded[key];
        if (row == null) continue;
        if (row is! Map ||
            !_valid(key, row['value']) ||
            row['at'] is! int ||
            (row['at'] as int) < 0 ||
            row['origin'] is! String ||
            (row['origin'] as String).isEmpty) {
          throw const FormatException('阅读目标同步文件格式错误');
        }
        if (!winners.containsKey(key) || _newer(row, winners[key]!)) {
          winners[key] = row;
        }
      }
    }
    var changed = false;
    for (final entry in winners.entries) {
      final latest = _local()[entry.key] as Map?;
      if (latest != null && !_newer(entry.value, latest)) continue;
      await prefs.setInt(entry.key, entry.value['value'] as int);
      await prefs.setInt(_atKey(entry.key), entry.value['at'] as int);
      await prefs.setString(
        _originKey(entry.key),
        entry.value['origin'] as String,
      );
      changed = true;
    }
    if (changed) bumpStatsRevision();
  }
}
