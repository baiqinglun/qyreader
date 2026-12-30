import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/core/widgets/app_switch.dart';

void main() {
  final control = find.byType(AppSwitch);

  Widget host(Widget child, {bool rtl = false}) => MaterialApp(
    theme: rtl ? ThemeData.dark() : ThemeData.light(),
    home: Scaffold(
      body: Directionality(
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        child: Center(child: child),
      ),
    ),
  );

  testWidgets('点击、键盘与父组件同步，切换有过渡动画', (tester) async {
    var value = false;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (_, update) => AppSwitch(
            value: value,
            semanticLabel: '开关',
            onChanged: (v) => update(() => value = v),
          ),
        ),
      ),
    );
    expect(tester.getSize(control).height, greaterThanOrEqualTo(48));
    await tester.tap(control);
    await tester.pump();
    expect(value, isTrue);
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(control),
      containsSemantics(
        label: '开关',
        hasToggledState: true,
        isToggled: true,
        hasTapAction: true,
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(value, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(value, isTrue);
  });

  for (final rtl in [false, true]) {
    testWidgets('拖动按方向提交，取消或父组件拒绝时回弹 rtl=$rtl', (tester) async {
      final changes = <bool>[];
      await tester.pumpWidget(
        host(AppSwitch(value: false, onChanged: changes.add), rtl: rtl),
      );
      final offset = Offset(rtl ? -32 : 32, 0);
      final gesture = await tester.startGesture(tester.getCenter(control));
      await gesture.moveBy(offset);
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(changes, isEmpty);
      await tester.drag(control, offset);
      await tester.pumpAndSettle();
      expect(changes, [true]);
      await tester.drag(control, -offset);
      await tester.pumpAndSettle();
      expect(changes, [true]);
    });
  }

  testWidgets('禁用开关不响应手势，仍报告状态', (tester) async {
    await tester.pumpWidget(
      host(const AppSwitch(value: true, onChanged: null)),
    );
    await tester.tap(control, warnIfMissed: false);
    await tester.drag(control, const Offset(-32, 0), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(control),
      containsSemantics(
        hasEnabledState: true,
        isEnabled: false,
        isToggled: true,
        hasTapAction: false,
      ),
    );
  });

  testWidgets('整行与滑块点击各提交一次，共享语义节点', (tester) async {
    final changes = <bool>[];
    await tester.pumpWidget(
      host(
        AppSwitchListTile(
          title: const Text('置顶'),
          subtitle: const Text('书架'),
          value: true,
          onChanged: changes.add,
        ),
      ),
    );
    expect(
      tester.getSemantics(find.byType(AppSwitchListTile)),
      containsSemantics(label: '置顶\n书架', isToggled: true, hasTapAction: true),
    );
    await tester.tap(find.text('置顶'));
    await tester.tap(control);
    await tester.drag(control, const Offset(-32, 0));
    await tester.pumpAndSettle();
    expect(changes, [false, false, false]);
  });
}
