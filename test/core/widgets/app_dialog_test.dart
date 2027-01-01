/// 统一确认 / 提示 / 输入对话框。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/app_theme.dart';
import 'package:qy_reader/core/widgets/app_dialog.dart';

void main() {
  testWidgets('确认对话框：取消返回 false，确认返回 true', (tester) async {
    final results = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                results.add(
                  await showAppConfirmDialog(
                    context: context,
                    title: '删除书籍',
                    message: '删除后无法恢复。',
                    confirmLabel: '删除',
                    destructive: true,
                    confirmKey: const ValueKey('confirm-delete'),
                  ),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('删除书籍'), findsOneWidget);
    expect(find.text('删除后无法恢复。'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(results, [false]);

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-delete')));
    await tester.pumpAndSettle();
    expect(results, [false, true]);
  });

  testWidgets('提示对话框：只有确认按钮', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showAppMessageDialog(
                context: context,
                title: '检查更新',
                message: '当前已是最新版本。',
                confirmLabel: '确定',
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('确定'), findsOneWidget);
    expect(find.text('取消'), findsNothing);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('输入对话框：预填、校验、保存去除首尾空格，取消返回 null', (tester) async {
    final results = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                results.add(
                  await showAppPromptDialog(
                    context: context,
                    title: '重命名作者',
                    initialValue: '刘慈欣',
                    labelText: '作者名',
                    fieldKey: const ValueKey('prompt-field'),
                    confirmKey: const ValueKey('prompt-save'),
                    validator: (value) => value.trim().isEmpty ? '不能为空' : null,
                  ),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextFormField>(find.byType(TextFormField)).controller!.text,
      '刘慈欣',
    );
    final input = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const ValueKey('prompt-field')),
        matching: find.byType(TextField),
      ),
    );
    expect(input.decoration?.filled, isTrue);
    expect(
      (input.decoration?.border! as OutlineInputBorder).borderRadius,
      BorderRadius.circular(14),
    );

    await tester.enterText(find.byKey(const ValueKey('prompt-field')), '   ');
    await tester.tap(find.byKey(const ValueKey('prompt-save')));
    await tester.pumpAndSettle();
    expect(find.text('不能为空'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('prompt-field')),
      '  刘慈欣（中）  ',
    );
    await tester.tap(find.byKey(const ValueKey('prompt-save')));
    await tester.pumpAndSettle();
    expect(results, ['刘慈欣（中）']);

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(results, ['刘慈欣（中）', null]);
  });

  testWidgets('窄屏大字号下对话框可滚动且不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showAppConfirmDialog(
                context: context,
                title: '删除选中的重复书籍？',
                message: '将删除 12 本书，笔记和书签会一起删除，无法恢复。',
                confirmLabel: '删除',
                destructive: true,
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('删除'), findsOneWidget);
  });
}
