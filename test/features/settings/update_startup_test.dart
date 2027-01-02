import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/settings/update_check.dart';
import 'package:shared_preferences/shared_preferences.dart';

const update = UpdateManifest('4.0.0', 400, '示例', []);

Future<BuildContext> mount(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('首页'))));
  return tester.element(find.text('首页'));
}

void main() {
  testWidgets('启动后台检查，成功后六小时内跳过，手动检查不受限制', (tester) async {
    final context = await mount(tester);
    var calls = 0;
    final checks = AppUpdateChecks(
      windows: false,
      lookup: () async {
        calls++;
        return null;
      },
    );
    await checks.run(context, automatic: true);
    await checks.run(context, automatic: true);
    expect(calls, 1);
    expect(find.byType(AlertDialog), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
      AppUpdateChecks.lastCheckKey,
      DateTime.now().subtract(const Duration(hours: 7)).millisecondsSinceEpoch,
    );
    await checks.run(context, automatic: true);
    expect(calls, 2);
    unawaited(checks.run(context, automatic: false));
    await tester.pumpAndSettle();
    expect(calls, 3);
    expect(find.text('当前已是最新版本。'), findsOneWidget);
  });

  testWidgets('自动失败静默且不占成功间隔，手动失败可重试', (tester) async {
    final context = await mount(tester);
    final checks = AppUpdateChecks(
      windows: true,
      lookup: () async => throw const FormatException(),
    );
    await checks.run(context, automatic: true);
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      (await SharedPreferences.getInstance()).getInt(
        AppUpdateChecks.lastCheckKey,
      ),
      isNull,
    );
    unawaited(checks.run(context, automatic: false));
    await tester.pumpAndSettle();
    expect(find.text('检查更新失败'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('手动接管启动请求，只产生一次请求及一个弹窗', (tester) async {
    final context = await mount(tester);
    var calls = 0;
    final pending = Completer<UpdateManifest?>();
    final checks = AppUpdateChecks(
      windows: false,
      lookup: () {
        calls++;
        return pending.future;
      },
    );
    unawaited(checks.run(context, automatic: true));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    unawaited(checks.run(context, automatic: false));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    pending.complete(update);
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.byType(UpdateDialog), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateDialog), findsNothing);
  });

  testWidgets('启动发现新版会提示，但不覆盖已打开的阅读页', (tester) async {
    final context = await mount(tester);
    final checks = AppUpdateChecks(windows: false, lookup: () async => update);
    unawaited(checks.run(context, automatic: true));
    await tester.pumpAndSettle();
    expect(find.text('发现新版本 4.0.0'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await (await SharedPreferences.getInstance()).remove(
      AppUpdateChecks.lastCheckKey,
    );
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('阅读页')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await checks.run(context, automatic: true);
    await tester.pumpAndSettle();
    expect(find.byType(UpdateDialog), findsNothing);
  });
}
