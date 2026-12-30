import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/app_theme.dart';
import 'package:qy_reader/core/widgets/app_progress.dart';

Widget _bar(double? value, {bool rtl = false, bool reduced = false}) =>
    Directionality(
      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Center(
          child: SizedBox(
            width: 200,
            child: AppProgressBar(
              value: value,
              minHeight: 6,
              semanticsLabel: '同步',
              color: Colors.blue,
              backgroundColor: Colors.grey,
            ),
          ),
        ),
      ),
    );

void main() {
  final bar = find.byType(AppProgressBar);
  final painter = find.descendant(of: bar, matching: find.byType(CustomPaint));

  testWidgets('fill mirrors in RTL, preserves height and announces progress', (
    tester,
  ) async {
    for (final rtl in [false, true]) {
      await tester.pumpWidget(_bar(.25, rtl: rtl));
      expect(tester.getSize(bar), const Size(200, 6));
      expect(tester.getSemantics(bar).value, '25%');
      expect(tester.getSemantics(bar).label, '同步');
      expect(
        tester.renderObject(painter),
        paints
          ..rrect(color: Colors.grey)
          ..rrect(
            color: Colors.blue,
            rrect: RRect.fromRectAndRadius(
              Rect.fromLTWH(rtl ? 150 : 0, 0, 50, 6),
              const Radius.circular(3),
            ),
          ),
      );
    }
  });

  testWidgets(
    'clamps values, animates updates and stops sweeping when resolved',
    (tester) async {
      await tester.pumpWidget(_bar(-1));
      expect(tester.getSemantics(bar).value, '0%');
      await tester.pumpWidget(_bar(2));
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pumpAndSettle();
      expect(tester.getSemantics(bar).value, '100%');
      await tester.pumpWidget(_bar(null));
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.binding.hasScheduledFrame, isTrue);
      expect(tester.getSemantics(bar).value, isEmpty);
      expect(
        tester.renderObject(painter),
        paints
          ..rrect()
          ..rrect(color: Colors.blue),
      );
      await tester.pumpWidget(_bar(.5));
      await tester.pumpAndSettle();
      expect(tester.getSemantics(bar).value, '50%');
    },
  );

  testWidgets('reduced motion leaves a static loading segment', (tester) async {
    await tester.pumpWidget(_bar(null, reduced: true));
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(
      tester.renderObject(painter),
      paints
        ..rrect()
        ..rrect(color: Colors.blue),
    );
    await tester.pumpWidget(_bar(0, reduced: true));
    await tester.pumpWidget(_bar(.75, reduced: true));
    expect(tester.getSemantics(bar).value, '75%');
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'native slider retains divisions, RTL and disabled semantics in $brightness',
      (tester) async {
        final theme = brightness == Brightness.light
            ? AppTheme.light(Colors.teal)
            : AppTheme.dark(Colors.teal);
        expect(theme.sliderTheme.trackShape, isNotNull);
        expect(theme.sliderTheme.thumbShape, isNotNull);
        double? selected;
        Widget slider(bool enabled) => MaterialApp(
          theme: theme,
          home: Material(
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: Center(
                child: Slider(
                  value: .25,
                  secondaryTrackValue: .75,
                  divisions: 4,
                  onChanged: enabled ? (v) => selected = v : null,
                ),
              ),
            ),
          ),
        );
        final control = find.byType(Slider);
        await tester.pumpWidget(slider(true));
        expect(
          tester
              .getSemantics(control)
              .getSemanticsData()
              .hasAction(SemanticsAction.increase),
          isTrue,
        );
        await tester.tapAt(
          tester.getRect(control).centerLeft + const Offset(180, 0),
        );
        await tester.pumpAndSettle();
        expect(selected, .75);
        await tester.pumpWidget(slider(false));
        await tester.pumpAndSettle();
        expect(
          tester
              .getSemantics(control)
              .getSemanticsData()
              .hasAction(SemanticsAction.increase),
          isFalse,
        );
      },
    );
  }
}
