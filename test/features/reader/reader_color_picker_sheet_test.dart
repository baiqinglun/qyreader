import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/features/reader/widgets/auto_turn_pill.dart';
import 'package:qy_reader/features/reader/widgets/reader_color_picker_sheet.dart';

void main() {
  test('contrastRatio 计算黑白为 21:1，同色为 1:1', () {
    expect(contrastRatio(Colors.white, Colors.black), closeTo(21.0, 0.01));
    expect(contrastRatio(Colors.white, Colors.white), closeTo(1.0, 0.01));
  });

  testWidgets('自定义配色弹层支持通道切换、应用与恢复默认', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            ctx = context;
            return const Scaffold();
          },
        ),
      ),
    );

    final f1 = showReaderColorPickerSheet(
      ctx,
      baseTheme: ReadingTheme.paper,
      initialBg: const Color(0xFFF7F3EB),
      initialFg: const Color(0xFF2B2B2B),
      initialAccent: const Color(0xFF2E7D6B),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('custom-color-preview')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('custom-color-tab-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('custom-color-apply')));
    await tester.pumpAndSettle();
    final applied = await f1;
    expect(applied, isNotNull);
    expect(applied!.reset, isFalse);
    expect(applied.bg, const Color(0xFFF7F3EB).toARGB32());

    final f2 = showReaderColorPickerSheet(
      ctx,
      baseTheme: ReadingTheme.paper,
      initialBg: const Color(0xFFF7F3EB),
      initialFg: const Color(0xFF2B2B2B),
      initialAccent: const Color(0xFF2E7D6B),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('custom-color-reset')));
    await tester.pumpAndSettle();
    final reset = await f2;
    expect(reset?.reset, isTrue);
  });

  testWidgets('AutoTurnPill 支持暂停/继续、调速与关闭', (tester) async {
    var paused = false;
    var seconds = 8;
    var closed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Center(
              child: AutoTurnPill(
                theme: ReadingTheme.paper,
                seconds: seconds,
                paused: paused,
                onTogglePause: () => setState(() => paused = !paused),
                onChangeSeconds: (v) => setState(() => seconds = v),
                onClose: () => setState(() => closed = true),
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('8秒'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('auto-turn-toggle')));
    await tester.pump();
    expect(paused, isTrue);
    await tester.tap(find.byKey(const ValueKey('auto-turn-plus')));
    await tester.pump();
    expect(seconds, 9);
    await tester.tap(find.byKey(const ValueKey('auto-turn-minus')));
    await tester.pump();
    expect(seconds, 8);
    await tester.tap(find.byKey(const ValueKey('auto-turn-close')));
    await tester.pump();
    expect(closed, isTrue);
  });
}
