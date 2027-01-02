import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/features/reader/reader_display_prefs.dart';
import 'package:qy_reader/features/reader/widgets/reader_display_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('日/夜亮度与护眼独立记忆并持久化', () async {
    final ctrl = ReaderDisplayPrefsController();
    await Future<void>.delayed(Duration.zero);

    ctrl.setDim(0.30, isDark: false);
    ctrl.setDim(0.45, isDark: true);
    ctrl.setEyecare(true);
    ctrl.setEyecareWarmth(0.22);
    ctrl.rememberTheme(id: 'builtin:warm', isDark: false);
    ctrl.rememberTheme(id: 'builtin:black', isDark: true);
    await Future<void>.delayed(Duration.zero);

    expect(ctrl.state.dimFor(isDark: false), closeTo(0.30, 1e-6));
    expect(ctrl.state.dimFor(isDark: true), closeTo(0.45, 1e-6));
    expect(ctrl.state.eyecare, isTrue);
    expect(ctrl.state.eyecareWarmth, closeTo(0.22, 1e-6));
    expect(ctrl.state.lastLightThemeId, 'builtin:warm');
    expect(ctrl.state.lastDarkThemeId, 'builtin:black');

    final restored = ReaderDisplayPrefsController();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(restored.state.dimFor(isDark: false), closeTo(0.30, 1e-6));
    expect(restored.state.dimFor(isDark: true), closeTo(0.45, 1e-6));
    expect(restored.state.eyecare, isTrue);
    expect(restored.state.eyecareWarmth, closeTo(0.22, 1e-6));
    expect(restored.state.lastLightThemeId, 'builtin:warm');
    expect(restored.state.lastDarkThemeId, 'builtin:black');
    expect(restored.state.nightImageDim, isTrue);

    restored.setNightImageDim(false);
    restored.setTocPinned(true);
    await Future<void>.delayed(Duration.zero);
    expect(restored.state.nightImageDim, isFalse);
    expect(restored.state.tocPinned, isTrue);
  });

  testWidgets('ReaderDisplayPanel 显示日夜亮度、护眼开关与色温滑杆', (tester) async {
    var eyecare = false;
    var resetCalled = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Center(
              child: ReaderDisplayPanel(
                theme: ReadingTheme.night,
                brightness: 0.6,
                eyecare: eyecare,
                eyecareWarmth: 0.5,
                onBrightnessChanged: (_) {},
                onBrightnessChangeEnd: (_) {},
                onResetBrightness: () => resetCalled = true,
                onEyecareChanged: (v) => setState(() => eyecare = v),
                onEyecareWarmthChanged: (_) {},
                onEyecareWarmthChangeEnd: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('夜间亮度'), findsOneWidget);
    expect(find.text('60%'), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-display-warmth-slider')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('reader-display-brightness-reset')));
    expect(resetCalled, isTrue);

    await tester.tap(find.byKey(const ValueKey('reader-display-eyecare-switch')));
    await tester.pumpAndSettle();
    expect(eyecare, isTrue);
    expect(find.byKey(const ValueKey('reader-display-warmth-slider')), findsOneWidget);
  });

  testWidgets('进度预览胶囊与撤回原位胶囊可正常展示与交互', (tester) async {
    var undone = false;
    var dismissed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const ReaderSeekPreviewPill(
                theme: ReadingTheme.paper,
                title: '第三章 远行',
                percentLabel: '42.5%',
              ),
              ReaderSeekUndoPill(
                theme: ReadingTheme.paper,
                onUndo: () => undone = true,
                onDismiss: () => dismissed = true,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('第三章 远行'), findsOneWidget);
    expect(find.text('42.5%'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('reader-seek-undo-button')));
    expect(undone, isTrue);
    await tester.tap(find.byTooltip('关闭'));
    expect(dismissed, isTrue);
  });
}
