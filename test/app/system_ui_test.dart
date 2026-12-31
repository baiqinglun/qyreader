import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/system_ui.dart';
import 'package:qy_reader/features/home/home_shell.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    AppSystemUi.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          calls.add(call);
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    AppSystemUi.resetForTest();
  });

  test('enter and exit immersive mode restores overlays, edgeToEdge, and light icon style', () async {
    final owner = Object();
    AppSystemUi.updateAppBrightness(Brightness.light);

    AppSystemUi.enterImmersive(owner);
    expect(AppSystemUi.isImmersive, isTrue);
    expect(calls, hasLength(1));
    expect(calls.single.method, 'SystemChrome.setEnabledSystemUIMode');
    expect(calls.single.arguments, 'SystemUiMode.immersiveSticky');

    calls.clear();
    AppSystemUi.exitImmersive(owner);
    await Future<void>.delayed(Duration.zero);

    expect(AppSystemUi.isImmersive, isFalse);
    expect(calls.map((c) => c.method).toList(), [
      'SystemChrome.setEnabledSystemUIOverlays',
      'SystemChrome.setEnabledSystemUIMode',
      'SystemChrome.setSystemUIOverlayStyle',
    ]);
    expect(calls[0].arguments, [
      'SystemUiOverlay.top',
      'SystemUiOverlay.bottom',
    ]);
    expect(calls[1].arguments, 'SystemUiMode.edgeToEdge');
    final style = Map<String, Object?>.from(calls[2].arguments as Map);
    expect(style['statusBarColor'], Colors.transparent.toARGB32());
    expect(style['statusBarBrightness'], 'Brightness.light');
    expect(style['statusBarIconBrightness'], 'Brightness.dark');
    expect(style['systemNavigationBarIconBrightness'], 'Brightness.dark');
  });

  test('dark brightness restores light status bar icons', () async {
    final owner = Object();
    AppSystemUi.exitImmersive(owner);
    expect(calls, isEmpty, reason: 'releasing an unknown owner is a no-op');

    AppSystemUi.enterImmersive(owner);
    calls.clear();

    AppSystemUi.exitImmersive(owner, brightness: Brightness.dark);
    await Future<void>.delayed(Duration.zero);

    final styleCall = calls.last;
    expect(styleCall.method, 'SystemChrome.setSystemUIOverlayStyle');
    final style = Map<String, Object?>.from(styleCall.arguments as Map);
    expect(style['statusBarBrightness'], 'Brightness.dark');
    expect(style['statusBarIconBrightness'], 'Brightness.light');
    expect(style['systemNavigationBarIconBrightness'], 'Brightness.light');
  });

  test('duplicate exit is idempotent and rapid re-enter is not clobbered by stale dispose', () async {
    final readerA = Object();
    final readerB = Object();

    // Open A -> exit A (pop) -> immediately open B -> A dispose fires late.
    AppSystemUi.enterImmersive(readerA);
    AppSystemUi.exitImmersive(readerA);
    await Future<void>.delayed(Duration.zero);
    calls.clear();

    AppSystemUi.enterImmersive(readerB);
    expect(AppSystemUi.isImmersive, isTrue);
    expect(calls.single.method, 'SystemChrome.setEnabledSystemUIMode');
    expect(calls.single.arguments, 'SystemUiMode.immersiveSticky');

    // Late dispose from A must not touch B's immersive mode.
    calls.clear();
    AppSystemUi.exitImmersive(readerA);
    await Future<void>.delayed(Duration.zero);
    expect(AppSystemUi.isImmersive, isTrue);
    expect(calls, isEmpty);

    // Exiting B restores normal UI. Use dark brightness so Flutter does not
    // deduplicate SystemChrome.setSystemUIOverlayStyle against readerA's exit.
    AppSystemUi.exitImmersive(readerB, brightness: Brightness.dark);
    await Future<void>.delayed(Duration.zero);
    expect(AppSystemUi.isImmersive, isFalse);
    expect(calls.map((c) => c.method).toList(), [
      'SystemChrome.setEnabledSystemUIOverlays',
      'SystemChrome.setEnabledSystemUIMode',
      'SystemChrome.setSystemUIOverlayStyle',
    ]);
  });

  test('overlapping two readers only restores when last owner exits', () async {
    final readerA = Object();
    final readerB = Object();

    AppSystemUi.enterImmersive(readerA);
    AppSystemUi.enterImmersive(readerB);
    calls.clear();

    AppSystemUi.exitImmersive(readerA);
    await Future<void>.delayed(Duration.zero);
    expect(AppSystemUi.isImmersive, isTrue);
    expect(calls, isEmpty);

    AppSystemUi.exitImmersive(readerB, brightness: Brightness.light);
    await Future<void>.delayed(Duration.zero);
    expect(AppSystemUi.isImmersive, isFalse);
    expect(calls.map((c) => c.method).toList(), [
      'SystemChrome.setEnabledSystemUIOverlays',
      'SystemChrome.setEnabledSystemUIMode',
      'SystemChrome.setSystemUIOverlayStyle',
    ]);
  });

  testWidgets('AdaptiveHomeNavigation provides full status bar and nav bar overlay style', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: AdaptiveHomeNavigation(
          index: 1,
          onSelect: (_) {},
          child: const SizedBox.shrink(),
        ),
      ),
    );

    final lightRegion = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
      find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
    );
    expect(lightRegion.value.statusBarColor, Colors.transparent);
    expect(lightRegion.value.statusBarBrightness, Brightness.light);
    expect(lightRegion.value.statusBarIconBrightness, Brightness.dark);
    expect(lightRegion.value.systemNavigationBarIconBrightness, Brightness.dark);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: AdaptiveHomeNavigation(
          index: 1,
          onSelect: (_) {},
          child: const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final darkRegion = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
      find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
    );
    expect(darkRegion.value.statusBarColor, Colors.transparent);
    expect(darkRegion.value.statusBarBrightness, Brightness.dark);
    expect(darkRegion.value.statusBarIconBrightness, Brightness.light);
    expect(darkRegion.value.systemNavigationBarIconBrightness, Brightness.light);
  });
}
