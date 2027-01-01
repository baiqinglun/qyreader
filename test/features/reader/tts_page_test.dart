/// 全屏听书页（文稿式）：文稿视图 / 功能行 / 运输排 / 设置面板。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/reader/tts/tts_page.dart';
import 'package:qy_reader/features/reader/tts/tts_playback.dart';
import 'package:qy_reader/features/reader/tts/tts_settings.dart';
import 'package:qy_reader/features/shelf/shelf_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 伪造「正在朗读」的全局控制器状态（真实控制器需要平台通道）。
class _FakePlayingTts extends TtsPlayback {
  @override
  TtsPlaybackState build() => const TtsPlaybackState(
    status: TtsPlaybackStatus.playing,
    bookId: 'b1',
    bookTitle: '测试的书',
    index: 1,
    total: 3,
    currentText: '第二句话。',
    sentences: <String>['第一句话。', '第二句话。', '第三句话。'],
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // flutter_tts 通道兜底（FakeAsync 下未 mock 的平台调用会挂起）
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter_tts'),
          (call) async => null,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flutter_tts'), null);
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    List<Override> overrides = const [],
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          shelfItemsProvider.overrideWith((ref) => Stream.value([])),
          ...overrides,
        ],
        child: MaterialApp(home: TtsPage(bookId: 'b1')),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('竖屏和短横屏保留封面、文稿及播放控制', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    await pumpPage(
      tester,
      overrides: [ttsPlaybackProvider.overrideWith(_FakePlayingTts.new)],
    );
    for (final size in [
      const Size(320, 640),
      const Size(640, 320),
      const Size(568, 320),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      if (size.width != 568) {
        expect(find.byKey(const ValueKey('tts-cover')), findsOneWidget);
      }
      expect(
        find.byKey(const ValueKey('tts-page-play')).hitTestable(),
        findsOneWidget,
      );
      expect(find.text('第二句话。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('空闲态：空文稿提示 + 播放键 + 无回到书籍按钮', (tester) async {
    await pumpPage(tester);

    expect(find.text('听书'), findsOneWidget);
    expect(find.text('点下方播放键开始听书'), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-page-play')), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-page-back-to-book')), findsNothing);

    // 功能行五个入口
    expect(find.text('原文'), findsOneWidget);
    expect(find.text('语速'), findsOneWidget);
    expect(find.text('音色'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);

    // 上一句在未播放时禁用
    final prev = tester.widget<IconButton>(
      find.byKey(const ValueKey('tts-page-prev')),
    );
    expect(prev.onPressed, isNull);
  });

  testWidgets('朗读中：文稿渲染整章句子，当前句高亮，回到书籍可见', (tester) async {
    await pumpPage(
      tester,
      overrides: [ttsPlaybackProvider.overrideWith(_FakePlayingTts.new)],
    );

    expect(find.byKey(const ValueKey('tts-cover')), findsOneWidget);
    expect(find.text('测试的书'), findsWidgets); // 页头
    expect(find.text('第一句话。'), findsOneWidget);
    expect(find.text('第二句话。'), findsOneWidget);
    expect(find.text('第三句话。'), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-page-back-to-book')), findsOneWidget);

    // 播放中显示暂停键
    final play = tester.widget<GestureDetector>(
      find.byKey(const ValueKey('tts-page-play')),
    );
    expect(play.onTap, isNotNull);
  });

  testWidgets('设置面板：引擎 / 定时 / 背景音乐可选（选内置雨声写入设置）', (tester) async {
    await pumpPage(tester);

    // 打开设置面板（底栏「设置」或 ⏰）
    await tester.tap(find.byKey(const ValueKey('tts-page-timer')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('tts-settings-engine')), findsOneWidget);
    expect(find.text('定时'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('tts-settings-bgm')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('雨声 · 内置').last);
    await tester.pump(const Duration(milliseconds: 300));

    final context = tester.element(
      find.byKey(const ValueKey('tts-settings-bgm')),
    );
    final state = ProviderScope.containerOf(
      context,
    ).read(ttsSettingsControllerProvider);
    expect(state.bgmId, 'builtin-rain');
    // 选中后出现音量行
    expect(
      find.byKey(const ValueKey('tts-settings-bgm-volume')),
      findsOneWidget,
    );
  });

  testWidgets('设置面板：中英混排自动切换开关可关闭并持久化', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('tts-page-timer')));
    await tester.pumpAndSettle();

    final toggle = find.byKey(const ValueKey('tts-settings-mixed-language'));
    expect(toggle, findsOneWidget);
    expect(find.text('中英混排自动切换'), findsOneWidget);
    final container = ProviderScope.containerOf(tester.element(toggle));
    expect(container.read(ttsSettingsControllerProvider).mixedLanguage, isTrue);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      container.read(ttsSettingsControllerProvider).mixedLanguage,
      isFalse,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('tts.settings'), contains('"mixedLanguage":false'));
  });

  testWidgets('定时后听书页显示倒计时（m:ss / h:mm:ss）；取消后消失', (tester) async {
    await pumpPage(
      tester,
      overrides: [ttsPlaybackProvider.overrideWith(_FakePlayingTts.new)],
    );
    // 没定时：定时按钮在，但没有倒计时
    expect(find.byKey(const ValueKey('tts-page-timer')), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-page-countdown')), findsNothing);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(TtsPage)),
    );
    final tts = container.read(ttsPlaybackProvider.notifier);
    tts.remaining.value = const Duration(minutes: 12, seconds: 34);
    await tester.pump();
    expect(find.byKey(const ValueKey('tts-page-countdown')), findsOneWidget);
    expect(find.text('12:34'), findsOneWidget);

    tts.remaining.value = const Duration(hours: 1, minutes: 5, seconds: 9);
    await tester.pump();
    expect(find.text('1:05:09'), findsOneWidget);

    tts.remaining.value = null;
    await tester.pump();
    expect(find.byKey(const ValueKey('tts-page-countdown')), findsNothing);

    // 定了时按钮仍能打开设置面板（改时长 / 取消）
    tts.remaining.value = const Duration(minutes: 5);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('tts-page-timer')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tts-settings-engine')), findsOneWidget);
    tts.remaining.value = null;
  });

  testWidgets('朗读中在设置面板选「N 分」：立即显示剩余时间', (tester) async {
    await pumpPage(
      tester,
      overrides: [ttsPlaybackProvider.overrideWith(_FakePlayingTts.new)],
    );
    await tester.tap(find.byKey(const ValueKey('tts-page-timer')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('tts-settings-timer-remaining')),
      findsNothing,
    );

    // 原来只写设置：朗读中选了「5 分」倒计时根本不走、界面也不显示
    await tester.tap(find.byKey(const ValueKey('tts-settings-timer-5')));
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('tts-settings-timer-remaining')),
      findsOneWidget,
    );
    expect(find.textContaining('剩余 5:00'), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byKey(const ValueKey('tts-settings-timer-5'))),
    );
    // 收尾：取消定时（假控制器不走 onDispose，别把周期定时器留给测试框架）
    container.read(ttsPlaybackProvider.notifier).applySleepTimer(0);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('tts-settings-timer-remaining')),
      findsNothing,
    );
  });
}
