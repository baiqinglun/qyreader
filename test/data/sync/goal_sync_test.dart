import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:qy_reader/data/sync/goal_sync.dart';
import 'package:qy_reader/data/sync/local_object_store.dart';

void main() {
  test('旧目标迁移、跨设备合并和后续单项修改', () async {
    final dir = await Directory.systemTemp.createTemp('goal_sync');
    addTearDown(() => dir.delete(recursive: true));
    final store = LocalObjectStore(dir);
    SharedPreferences.setMockInitialValues({
      GoalSync.dailyKey: 45,
      GoalSync.yearlyKey: 36,
    });
    var prefs = await SharedPreferences.getInstance();
    await GoalSync(
      store: store,
      spaceId: 's',
      deviceId: 'a',
      prefs: prefs,
    ).run();

    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    await GoalSync(
      store: store,
      spaceId: 's',
      deviceId: 'b',
      prefs: prefs,
    ).run();
    expect(prefs.getInt(GoalSync.dailyKey), 45);
    expect(prefs.getInt(GoalSync.yearlyKey), 36);
    await GoalSync.save(prefs, GoalSync.dailyKey, 90);
    await GoalSync(
      store: store,
      spaceId: 's',
      deviceId: 'b',
      prefs: prefs,
    ).run();

    SharedPreferences.setMockInitialValues({
      GoalSync.dailyKey: 45,
      GoalSync.yearlyKey: 36,
    });
    prefs = await SharedPreferences.getInstance();
    await GoalSync(
      store: store,
      spaceId: 's',
      deviceId: 'a',
      prefs: prefs,
    ).run();
    expect(prefs.getInt(GoalSync.dailyKey), 90);
    expect(prefs.getInt(GoalSync.yearlyKey), 36);
  });
}
