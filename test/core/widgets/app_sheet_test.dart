import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/app_theme.dart';
import 'package:qy_reader/core/widgets/app_sheet.dart';

void main() {
  for (final theme in [AppTheme.light(), AppTheme.dark()]) {
    testWidgets('弹窗与面板按主题统一，保留关闭结果 ${theme.brightness}', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showAppSheet<String>(
                    context: context,
                    builder: (ctx) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: SheetHeader(
                        '选择要导出的书籍以及其他内容',
                        icon: Icons.folder_outlined,
                        trailing: TextButton(
                          onPressed: () => Navigator.pop(ctx, 'ok'),
                          child: const Text('完成'),
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      expect(
        theme.dialogTheme.barrierColor,
        theme.bottomSheetTheme.modalBarrierColor,
      );
      expect(theme.dialogTheme.backgroundColor, theme.popupMenuTheme.color);
      for (final size in [const Size(320, 640), const Size(640, 320)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<BottomSheet>(find.byType(BottomSheet)).showDragHandle,
          size.height > 480,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('完成'));
        await tester.pumpAndSettle();
        expect(result, 'ok');
        result = null;
      }
    });
  }

  testWidgets('SheetLayout 支持无标题与固定高度', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: SheetLayout(height: 240, body: Text('内容'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('内容'), findsOneWidget);
    expect(tester.getSize(find.byType(SheetLayout)).height, 240);
    expect(tester.takeException(), isNull);
  });
}
