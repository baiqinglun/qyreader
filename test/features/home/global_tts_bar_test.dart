/// 全局听书控制条覆盖层：朗读中在所有页面底部显示（阅读页不再自绘，
/// 由覆盖层统一提供，主页/阅读页同一位置），在阅读页上点封面进听书页；
/// 听书页声明盖住（suppress）时隐藏；overlayBottomInset 抬高控件；空闲时收缩。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:qy_reader/app/router.dart' show routerProvider;
import 'package:qy_reader/app/transitions/book_open_transition.dart';
import 'package:qy_reader/core/locator.dart' as locators;
import 'package:qy_reader/features/shelf/shelf_controller.dart';
import 'package:qy_reader/features/home/widgets/global_tts_bar.dart';
import 'package:qy_reader/features/reader/tts/tts_playback.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePlayingTts extends TtsPlayback {
  @override
  TtsPlaybackState build() => const TtsPlaybackState(
    status: TtsPlaybackStatus.playing,
    bookId: 'b1',
    bookTitle: '测试的书',
    index: 1,
    total: 9,
    currentText: '正在朗读的句子',
    highlight: TtsHighlight(chapterIndex: 3, start: 42, end: 50),
  );
}

class _FakeIdleTts extends TtsPlayback {
  @override
  TtsPlaybackState build() => const TtsPlaybackState();
}

Widget _host(GoRouter router, {List<Override> overrides = const []}) =>
    ProviderScope(
      overrides: [
        routerProvider.overrideWithValue(router),
        shelfItemsProvider.overrideWith((ref) => Stream.value([])),
        ...overrides,
      ],
      child: MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => TtsBarOverlay(child: child),
      ),
    );

GoRouter makeRouter() => GoRouter(
  initialLocation: '/',
  routes: [
    GoRoute(
      path: '/',
      builder: (_, __) => const Scaffold(body: SizedBox()),
    ),
    GoRoute(
      path: '/other',
      builder: (_, __) => const Scaffold(body: SizedBox()),
    ),
    GoRoute(
      path: '/reader/:bookId',
      builder: (_, state) {
        final launch = state.extra as BookLaunch;
        final loc = locators.locatorFromJson(launch.initialLocatorJson!);
        return Scaffold(body: Text('朗读位置 ${loc!.chapterIndex}:${loc.offset}'));
      },
    ),
    GoRoute(
      path: '/reader/:bookId/tts',
      builder: (_, __) => const Scaffold(body: Text('听书页')),
    ),
  ],
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TtsBarOverlay.resetForTest();
  });

  tearDown(TtsBarOverlay.resetForTest);

  testWidgets('主框架路由：覆盖层不显示（HomeShell 自己的条负责）', (tester) async {
    final router = makeRouter();
    await tester.pumpWidget(
      _host(
        router,
        overrides: [ttsPlaybackProvider.overrideWith(_FakePlayingTts.new)],
      ),
    );
    await tester.pumpAndSettle();

    // 栈顶 '/' 是主框架：覆盖层让位，HomeShell 里的 'home-tts-bar' 负责
    expect(find.byKey(const ValueKey('overlay-tts-bar')), findsNothing);
  });

  testWidgets('非主框架路由：覆盖层显示控制条，点信息区进听书页', (tester) async {
    final router = makeRouter();
    await tester.pumpWidget(
      _host(
        router,
        overrides: [ttsPlaybackProvider.overrideWith(_FakePlayingTts.new)],
      ),
    );
    await tester.pumpAndSettle();
    unawaited(router.push('/other'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('overlay-tts-bar')), findsOneWidget);
    expect(
      tester.getTopRight(find.byKey(const ValueKey('overlay-tts-bar'))).dx,
      closeTo(784, 1),
    );
    await tester.tap(find.byKey(const ValueKey('tts-floating-cover')));
    await tester.pumpAndSettle();
    expect(find.text('朗读位置 3:42'), findsOneWidget);
  });

  testWidgets('阅读页路由上：覆盖层显示控制条，点封面进听书页不再压栈阅读页', (tester) async {
    final router = makeRouter();
    await tester.pumpWidget(
      _host(
        router,
        overrides: [ttsPlaybackProvider.overrideWith(_FakePlayingTts.new)],
      ),
    );
    await tester.pumpAndSettle();
    unawaited(
      router.push(
        '/reader/b1',
        extra: BookLaunch(
          bookId: 'b1',
          kind: BookLaunchKind.card,
          initialLocatorJson: locators.locatorToJson(
            locators.Locator(chapterIndex: 3, offset: 42),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 阅读页不再声明盖住：覆盖层控件可见（与主页同一位置、同一个实例）。
    expect(find.byKey(const ValueKey('overlay-tts-bar')), findsOneWidget);
    expect(find.text('朗读位置 3:42'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('tts-floating-cover')));
    await tester.pumpAndSettle();
    expect(find.text('听书页'), findsOneWidget);
    expect(find.text('朗读位置 3:42'), findsNothing);
  });

  testWidgets('overlayBottomInset 抬高控制条，归零后回落', (tester) async {
    final router = makeRouter();
    await tester.pumpWidget(
      _host(
        router,
        overrides: [ttsPlaybackProvider.overrideWith(_FakePlayingTts.new)],
      ),
    );
    await tester.pumpAndSettle();
    unawaited(router.push('/other'));
    await tester.pumpAndSettle();

    final before = tester
        .getBottomRight(find.byKey(const ValueKey('overlay-tts-bar')))
        .dy;
    TtsBarOverlay.overlayBottomInset.value = 88;
    await tester.pumpAndSettle();
    final after = tester
        .getBottomRight(find.byKey(const ValueKey('overlay-tts-bar')))
        .dy;
    expect(before - after, closeTo(88, 1));

    TtsBarOverlay.overlayBottomInset.value = 0;
    await tester.pumpAndSettle();
    final restored = tester
        .getBottomRight(find.byKey(const ValueKey('overlay-tts-bar')))
        .dy;
    expect(restored, closeTo(before, 1));
  });

  testWidgets('听书页声明盖住时：控制条隐藏', (tester) async {
    final router = makeRouter();
    await tester.pumpWidget(
      _host(
        router,
        overrides: [ttsPlaybackProvider.overrideWith(_FakePlayingTts.new)],
      ),
    );
    // 听书页挂载时声明盖住
    TtsBarOverlay.suppress();
    unawaited(router.push('/other'));
    await tester.pumpAndSettle();

    // 声明盖住 → 非主框架路由上也不显示
    expect(find.byKey(const ValueKey('overlay-tts-bar')), findsNothing);

    // 归还后重新显示（栈顶 '/other' 非主框架）
    TtsBarOverlay.unsuppress();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('overlay-tts-bar')), findsOneWidget);
  });

  testWidgets('空闲：控制条收缩（不渲染条本体）', (tester) async {
    final router = makeRouter();
    await tester.pumpWidget(
      _host(
        router,
        overrides: [ttsPlaybackProvider.overrideWith(_FakeIdleTts.new)],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('overlay-tts-bar')), findsNothing);
    expect(find.text('正在朗读的句子'), findsNothing);
  });
  testWidgets('悬浮按钮显示章节进度并响应暂停、继续和结束', (tester) async {
    var opened = 0;
    var paused = 0;
    var resumed = 0;
    var stopped = 0;
    Widget controls(TtsPlaybackStatus status) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: FloatingTtsControls(
            state: TtsPlaybackState(
              status: status,
              bookTitle: '测试书',
              index: 1,
              total: 4,
            ),
            coverPath: null,
            onOpen: () => opened++,
            onPause: () => paused++,
            onResume: () => resumed++,
            onStop: () => stopped++,
          ),
        ),
      ),
    );
    await tester.pumpWidget(controls(TtsPlaybackStatus.playing));
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.byType(CircularProgressIndicator),
          )
          .value,
      0.5,
    );
    await tester.tap(find.byKey(const ValueKey('tts-floating-cover')));
    await tester.tap(find.byIcon(Icons.pause_rounded));
    await tester.tap(find.byIcon(Icons.stop_rounded));
    expect([opened, paused, stopped], [1, 1, 1]);
    await tester.pumpWidget(controls(TtsPlaybackStatus.paused));
    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    expect(resumed, 1);
  });

  testWidgets('定时后悬浮控件显示倒计时；暂停中变灰；取消后消失', (tester) async {
    final remaining = ValueNotifier<Duration?>(null);
    addTearDown(remaining.dispose);
    Widget controls(TtsPlaybackStatus status) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: FloatingTtsControls(
            state: TtsPlaybackState(
              status: status,
              bookTitle: '测试书',
              index: 1,
              total: 4,
            ),
            coverPath: null,
            remainingListenable: remaining,
            onOpen: () {},
            onPause: () {},
            onResume: () {},
            onStop: () {},
          ),
        ),
      ),
    );
    await tester.pumpWidget(controls(TtsPlaybackStatus.playing));
    // 没定时不显示倒计时
    expect(find.byKey(const ValueKey('tts-floating-countdown')), findsNothing);

    remaining.value = const Duration(minutes: 8, seconds: 5);
    await tester.pump();
    expect(find.text('8:05'), findsOneWidget);

    // 暂停中倒计时停走：图标变灰（不再用主题强调色）
    await tester.pumpWidget(controls(TtsPlaybackStatus.paused));
    await tester.pump();
    expect(find.text('8:05'), findsOneWidget);
    final scheme = Theme.of(
      tester.element(find.byType(FloatingTtsControls)),
    ).colorScheme;
    expect(
      tester.widget<Icon>(find.byIcon(Icons.alarm_rounded)).color,
      scheme.onSurfaceVariant,
    );

    remaining.value = null;
    await tester.pump();
    expect(find.byKey(const ValueKey('tts-floating-countdown')), findsNothing);
  });
}
