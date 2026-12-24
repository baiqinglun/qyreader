/// 字体选择居中弹窗：顶部分类 Tab 切换与分类管理测试。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/reader/fonts/reader_fonts.dart';
import 'package:qy_reader/features/reader/widgets/font_picker_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderContainer> _pumpOpener(WidgetTester tester) async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await container.read(readerFontsControllerProvider.notifier).waitRestored();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showFontPickerSheet(context),
              child: const Text('打开字体'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets('中间弹窗展示顶部分类 Tab 并按分类过滤字体', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'reader.fonts': jsonEncode(<String, dynamic>{
        'v': 1,
        'categories': ['宋体', '楷体'],
        'fonts': [
          {'id': 'f1', 'name': '思源宋体', 'file': 'f1.ttf', 'category': '宋体'},
          {'id': 'f2', 'name': '霞鹜文楷', 'file': 'f2.ttf', 'category': '楷体'},
          {'id': 'f3', 'name': '未归类字体', 'file': 'f3.ttf'},
        ],
      }),
    });

    await _pumpOpener(tester);
    await tester.tap(find.text('打开字体'));
    await tester.pumpAndSettle();

    // 是居中 Dialog 而不是底部 Sheet
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);

    // 顶部 TabBar 存在且包含 全部 / 宋体 / 楷体 / 未分类
    final tabBar = find.byKey(const ValueKey('font-category-tabs'));
    expect(tabBar, findsOneWidget);
    expect(find.descendant(of: tabBar, matching: find.text('全部')), findsOneWidget);
    expect(find.descendant(of: tabBar, matching: find.text('宋体')), findsOneWidget);
    expect(find.descendant(of: tabBar, matching: find.text('楷体')), findsOneWidget);
    expect(
      find.descendant(of: tabBar, matching: find.text('未分类')),
      findsOneWidget,
    );

    // 全部页签可见系统默认与所有字体
    expect(find.text('系统默认'), findsOneWidget);
    expect(find.text('思源宋体'), findsOneWidget);
    expect(find.text('霞鹜文楷'), findsOneWidget);
    expect(find.text('未归类字体'), findsOneWidget);

    // 切换到「楷体」Tab：仅展示霞鹜文楷
    await tester.tap(find.descendant(of: tabBar, matching: find.text('楷体')));
    await tester.pumpAndSettle();
    expect(find.text('霞鹜文楷'), findsOneWidget);
    expect(find.text('思源宋体'), findsNothing);
    expect(find.text('未归类字体'), findsNothing);
    expect(find.text('系统默认'), findsNothing);
  });

  testWidgets('可新增字体分类并出现在顶部 Tab', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final container = await _pumpOpener(tester);

    await tester.tap(find.text('打开字体'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('font-manage-categories')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('font-new-category-input')),
      '手写体',
    );
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    final tabBar = find.byKey(const ValueKey('font-category-tabs'));
    expect(
      find.descendant(of: tabBar, matching: find.text('手写体')),
      findsOneWidget,
    );
    expect(
      container.read(readerFontsControllerProvider.notifier).categories,
      contains('手写体'),
    );
  });
}
