import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/app_theme.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/core/widgets/app_menu.dart';

void main() {
  test('AppTheme 浅/深色统一菜单样式令牌与弹窗背景一致', () {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      final popup = theme.popupMenuTheme;
      expect(popup.color, theme.dialogTheme.backgroundColor);
      expect(popup.color, theme.cardColor);
      expect(popup.surfaceTintColor, Colors.transparent);
      expect(popup.elevation, AppMenuTokens.elevation);
      expect(popup.position, PopupMenuPosition.under);
      final popupShape = popup.shape as RoundedRectangleBorder;
      expect(
        popupShape.borderRadius,
        BorderRadius.circular(AppMenuTokens.radius),
      );
      expect(popupShape.side.width, AppMenuTokens.borderWidth);

      final menuStyle = theme.menuTheme.style!;
      expect(menuStyle.backgroundColor?.resolve(const {}), theme.cardColor);
      expect(menuStyle.surfaceTintColor?.resolve(const {}), Colors.transparent);
      final menuShape =
          menuStyle.shape?.resolve(const {}) as RoundedRectangleBorder;
      expect(
        menuShape.borderRadius,
        BorderRadius.circular(AppMenuTokens.radius),
      );
      expect(menuShape.side.width, AppMenuTokens.borderWidth);

      final dropdownStyle = theme.dropdownMenuTheme.menuStyle!;
      expect(dropdownStyle.backgroundColor?.resolve(const {}), theme.cardColor);
      expect(
        dropdownStyle.surfaceTintColor?.resolve(const {}),
        Colors.transparent,
      );
    }
  });

  for (final theme in [AppTheme.light(), AppTheme.dark()]) {
    testWidgets(
      'AppPopupMenuButton 覆盖选中态、禁用态、危险项、分割线与回调 (${theme.brightness})',
      (tester) async {
        String? selected;
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Center(
                child: AppPopupMenuButton<String>(
                  key: const ValueKey('test-popup'),
                  tooltip: '更多操作',
                  onSelected: (v) => selected = v,
                  items: const [
                    AppMenuOption(
                      value: 'active',
                      label: '当前选中项',
                      icon: Icons.sort,
                      selected: true,
                    ),
                    AppMenuOption(
                      value: 'disabled',
                      label: '不可点击项',
                      icon: Icons.block,
                      enabled: false,
                    ),
                    AppMenuOption(
                      value: 'delete',
                      label: '删除数据',
                      icon: Icons.delete_outline,
                      destructive: true,
                      dividerBefore: true,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('test-popup')));
        await tester.pumpAndSettle();

        expect(find.byType(AppPopupMenuDivider), findsOneWidget);
        expect(find.byIcon(Icons.check_rounded), findsOneWidget);

        // 危险项使用 error 语义色
        final dangerText = tester.widget<Text>(find.text('删除数据'));
        expect(dangerText.style?.color, theme.colorScheme.error);

        // 选中项使用主色且加粗
        final activeText = tester.widget<Text>(find.text('当前选中项'));
        expect(activeText.style?.color, theme.colorScheme.primary);
        expect(activeText.style?.fontWeight, FontWeight.w600);

        // 禁用项点击不触发回调
        await tester.tap(find.text('不可点击项'));
        await tester.pumpAndSettle();
        expect(selected, isNull);

        // 正常项点击触发回调并收起
        await tester.tap(find.text('删除数据'));
        await tester.pumpAndSettle();
        expect(selected, 'delete');
      },
    );
  }

  testWidgets('长文本省略且超长菜单在矮屏上限高滚动不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    int? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: AppPopupMenuButton<int>(
              key: const ValueKey('long-popup'),
              onSelected: (v) => picked = v,
              items: [
                for (var i = 0; i < 20; i++)
                  AppMenuOption(
                    value: i,
                    label: '第 $i 项：非常非常长的一段用于验证窄屏省略号不会溢出的菜单文案',
                    selected: i == 0,
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('long-popup')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final firstText = tester.widget<Text>(find.textContaining('第 0 项').first);
    expect(firstText.maxLines, 1);
    expect(firstText.overflow, TextOverflow.ellipsis);

    await tester.tap(find.textContaining('第 1 项'));
    await tester.pumpAndSettle();
    expect(picked, 1);
  });

  testWidgets('AppDropdown 与 AppDropdownFormField 支持浅/深色及 5 套阅读主题与回调', (
    tester,
  ) async {
    String current = 'a';
    String formValue = 'm1';
    for (final readingTheme in ReadingTheme.values) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    AppDropdown<String>(
                      key: ValueKey('dd-${readingTheme.name}'),
                      value: current,
                      readingTheme: readingTheme,
                      options: const [
                        AppMenuOption(value: 'a', label: '选项甲'),
                        AppMenuOption(value: 'b', label: '选项乙（超长名称验证省略表现不会溢出）'),
                        AppMenuOption(
                          value: 'c',
                          label: '已禁用选项',
                          enabled: false,
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => current = v);
                      },
                    ),
                    const SizedBox(height: 12),
                    AppDropdownFormField<String>(
                      key: ValueKey('ddf-${readingTheme.name}'),
                      value: formValue,
                      labelText: '模型',
                      readingTheme: readingTheme,
                      options: const [
                        AppMenuOption(value: 'm1', label: 'model-alpha'),
                        AppMenuOption(value: 'm2', label: 'model-beta'),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => formValue = v);
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      final dropdownWidget = tester.widget<DropdownButton<String>>(
        find.descendant(
          of: find.byKey(ValueKey('dd-${readingTheme.name}')),
          matching: find.byType(DropdownButton<String>),
        ),
      );
      expect(dropdownWidget.dropdownColor, readingTheme.chromeSurface);
      expect(
        dropdownWidget.borderRadius,
        BorderRadius.circular(AppMenuTokens.radius),
      );

      // 切换选项并验证回调
      await tester.tap(find.byKey(ValueKey('dd-${readingTheme.name}')));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsWidgets);
      await tester.tap(find.text('选项乙（超长名称验证省略表现不会溢出）').last);
      await tester.pumpAndSettle();
      expect(current, 'b');
      expect(tester.takeException(), isNull);
      current = 'a';
    }
  });

  testWidgets('showAppOptionDialog 支持选中高亮、禁用项、描述与回调返回', (tester) async {
    String? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                result = await showAppOptionDialog<String>(
                  context: context,
                  title: '选择分组',
                  description: '选择后将刷新当前页签',
                  selectedValue: 'tag',
                  options: const [
                    AppMenuOption(value: 'category', label: '分类'),
                    AppMenuOption(value: 'tag', label: '标签'),
                    AppMenuOption(
                      value: 'locked',
                      label: '锁定项',
                      enabled: false,
                    ),
                  ],
                );
              },
              child: const Text('打开弹窗'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开弹窗'));
    await tester.pumpAndSettle();

    expect(find.text('选择分组'), findsOneWidget);
    expect(find.text('选择后将刷新当前页签'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    // 点禁用项不会关闭
    await tester.tap(find.text('锁定项'));
    await tester.pumpAndSettle();
    expect(find.text('选择分组'), findsOneWidget);

    // 点有效项返回对应值
    await tester.tap(find.text('分类'));
    await tester.pumpAndSettle();
    expect(result, 'category');
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppMenuItemButton 支持自定义前置组件、禁用态与点击', (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(
            children: [
              AppMenuItemButton(
                key: const ValueKey('menu-leading'),
                leading: Container(
                  key: const ValueKey('menu-bar'),
                  width: 4,
                  height: 32,
                  color: Colors.red,
                ),
                label: '标注',
                subtitle: '副标题',
                onTap: () => tapped++,
              ),
              AppMenuItemButton(
                key: const ValueKey('menu-disabled'),
                label: '禁用项',
                enabled: false,
                onTap: () => tapped++,
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('menu-bar')), findsOneWidget);
    expect(find.text('标注'), findsOneWidget);
    expect(find.text('副标题'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-leading')));
    await tester.pump();
    expect(tapped, 1);
    await tester.tap(find.byKey(const ValueKey('menu-disabled')));
    await tester.pump();
    expect(tapped, 1);
  });
}
