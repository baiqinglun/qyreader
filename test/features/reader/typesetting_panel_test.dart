/// 排版面板交互单测：选项型设置统一走下拉框，选中后真的写进设置。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/reader/reader_settings.dart';
import 'package:qy_reader/features/reader/reader_themes.dart';
import 'package:qy_reader/features/reader/widgets/typesetting_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderContainer> _pumpPanel(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2600);
  tester.view.devicePixelRatio = 2.6;
  addTearDown(tester.view.reset);

  final container = ProviderContainer();
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: TypesettingPanel())),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

/// 点开一个下拉框并选中某个选项。
Future<void> _pick(WidgetTester tester, Finder dropdown, String option) async {
  await tester.scrollUntilVisible(
    dropdown,
    80,
    scrollable: find.byType(Scrollable).last,
  );
  await tester.pumpAndSettle();
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  await tester.tap(find.text(option).last);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('按用途分为六组，三类边距只在页面中显示', (tester) async {
    await _pumpPanel(tester);
    expect(find.byType(Tab), findsNWidgets(6));
    expect(find.byKey(const ValueKey('typeset-precise')), findsOneWidget);
    expect(find.text('正文边距'), findsNothing);
    await tester.tap(find.text('页面'));
    await tester.pumpAndSettle();
    for (final label in ['单双页', '进度条', '正文边距', '页眉边距', '页脚边距']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('阅读'));
    await tester.pumpAndSettle();
    for (final label in ['阅读模式', '翻页音效', '点击区域', '阅读尺', '逐段聚焦']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('页眉页脚'));
    await tester.pumpAndSettle();
    expect(find.text('正文边距'), findsNothing);
    expect(find.text('页眉'), findsOneWidget);
    expect(find.text('页脚'), findsOneWidget);
  });

  testWidgets('页面页签：单双页支持单页 / 双页 / 自动三态', (tester) async {
    final container = await _pumpPanel(tester);
    await tester.tap(find.text('页面'));
    await tester.pumpAndSettle();

    final dropdown = find.byKey(const ValueKey('typeset-spread-mode'));
    await _pick(tester, dropdown, '自动');
    expect(
      container.read(readingSettingsControllerProvider).pageSpreadMode,
      PageSpreadMode.auto,
    );
    await _pick(tester, dropdown, '双页');
    expect(
      container.read(readingSettingsControllerProvider).pageSpreadMode,
      PageSpreadMode.double,
    );
    await _pick(tester, dropdown, '单页');
    expect(
      container.read(readingSettingsControllerProvider).pageSpreadMode,
      PageSpreadMode.single,
    );
  });

  testWidgets('窄屏主题等宽排列，暖杏使用纯色与宽行距', (tester) async {
    final c = await _pumpPanel(tester);
    tester.view.physicalSize = const Size(832, 2600);
    await tester.pumpAndSettle();
    await tester.tap(find.text('主题'));
    await tester.pumpAndSettle();
    Finder tile(String name) =>
        find.byKey(ValueKey('typeset-theme-chip-builtin:$name'));
    expect(tester.getSize(tile('paper')), tester.getSize(tile('warm')));
    expect(
      tester.getTopLeft(tile('paper')).dy,
      tester.getTopLeft(tile('warm')).dy,
    );
    await tester.tap(tile('warm'));
    await tester.pumpAndSettle();
    final s = c.read(readingSettingsControllerProvider);
    expect(s.theme.background, const Color(0xFFF2E2C9));
    expect(s.backgroundImage, isEmpty);
    expect(s.lineHeight, 1.85);
  });

  testWidgets('界面设置默认打开正文，加减字号即时生效', (tester) async {
    final container = await _pumpPanel(tester);
    expect(find.text('界面设置'), findsOneWidget);
    final before = container.read(readingSettingsControllerProvider).fontSize;
    await tester.tap(find.byTooltip('增大字号'));
    await tester.pumpAndSettle();
    expect(
      container.read(readingSettingsControllerProvider).fontSize,
      before + 1,
    );
    await tester.tap(find.byTooltip('减小字号'));
    await tester.pumpAndSettle();
    expect(container.read(readingSettingsControllerProvider).fontSize, before);
  });

  testWidgets('页眉右侧选「章节页」写入设置（下拉框）', (tester) async {
    final container = await _pumpPanel(tester);

    await tester.tap(find.text('页眉页脚'));
    await tester.pumpAndSettle();

    // 页眉左/中/右、页脚左/中/右 → 第 3 个下拉框是页眉右槽。
    final dropdown = find.byType(DropdownButton<RunningContent>).at(2);
    await _pick(tester, dropdown, '章节页');

    expect(
      container.read(readingSettingsControllerProvider).headerRight,
      RunningContent.chapterPages,
    );
  });

  testWidgets('标题样式可选并保存', (tester) async {
    final container = await _pumpPanel(tester);
    await tester.tap(find.text('标题'));
    await tester.pumpAndSettle();
    for (final style in [
      HeadingStyle.leadingBar,
      HeadingStyle.diamond,
      HeadingStyle.doubleUnderline,
    ]) {
      await _pick(
        tester,
        find.byType(DropdownButton<HeadingStyle>),
        style.label,
      );
      expect(
        container.read(readingSettingsControllerProvider).headingStyle,
        style,
      );
      final prefs = await SharedPreferences.getInstance();
      expect(
        jsonDecode(prefs.getString('reader.settings')!)['headingStyle'],
        style.name,
      );
    }
  });

  testWidgets('正文缩进与分段字重可改', (tester) async {
    final container = await _pumpPanel(tester);

    await tester.tap(find.text('正文'));
    await tester.pumpAndSettle();

    await _pick(tester, find.byType(DropdownButton<ParagraphIndent>), '四字');
    expect(
      container.read(readingSettingsControllerProvider).bodyIndent,
      ParagraphIndent.four,
    );

    await tester.ensureVisible(find.text('半粗'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('半粗'));
    await tester.pumpAndSettle();
    expect(
      container.read(readingSettingsControllerProvider).bodyWeight,
      BodyFontWeight.semiBold,
    );
  });

  testWidgets('正文字体样式可选底部虚线并保存', (tester) async {
    final container = await _pumpPanel(tester);

    await tester.tap(find.text('正文'));
    await tester.pumpAndSettle();

    await _pick(
      tester,
      find.byType(DropdownButton<BodyFontStyle>),
      BodyFontStyle.dashedUnderline.label,
    );
    expect(
      container.read(readingSettingsControllerProvider).bodyFontStyle,
      BodyFontStyle.dashedUnderline,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(
      jsonDecode(prefs.getString('reader.settings')!)['bodyFontStyle'],
      BodyFontStyle.dashedUnderline.name,
    );
  });

  testWidgets('主题页签：背景图可切完整显示，不再强制裁切', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'reader.settings': jsonEncode(
        const ReadingSettings(backgroundImage: '/tmp/bg.png').toMap(),
      ),
    });
    final container = await _pumpPanel(tester);

    await tester.tap(find.text('主题'));
    await tester.pumpAndSettle();

    await _pick(
      tester,
      find.byType(DropdownButton<BackgroundImageFit>),
      BackgroundImageFit.contain.label,
    );
    expect(
      container.read(readingSettingsControllerProvider).backgroundFit,
      BackgroundImageFit.contain,
    );
  });

  testWidgets('阅读页签：翻页方式用下拉框选，选项齐全', (tester) async {
    final container = await _pumpPanel(tester);

    await tester.tap(find.text('阅读'));
    await tester.pumpAndSettle();

    final dropdown = find.byType(DropdownButton<PageTurnMode>);
    await _pick(tester, dropdown, PageTurnMode.curl.label);

    expect(
      container.read(readingSettingsControllerProvider).pageTurnMode,
      PageTurnMode.curl,
    );
  });

  testWidgets('阅读页签可选滚动模式并开关阅读尺与逐段聚焦', (tester) async {
    final container = await _pumpPanel(tester);

    await tester.tap(find.text('阅读'));
    await tester.pumpAndSettle();
    await _pick(
      tester,
      find.byType(DropdownButton<ReadingFlow>),
      ReadingFlow.scrolled.label,
    );
    expect(
      container.read(readingSettingsControllerProvider).flow,
      ReadingFlow.scrolled,
    );

    Future<void> toggle(Key key) async {
      final finder = find.byKey(key);
      await tester.scrollUntilVisible(
        finder,
        100,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      final rect = tester.getRect(finder);
      await tester.tapAt(Offset(rect.right - 24, rect.center.dy));
      await tester.pumpAndSettle();
    }

    await toggle(const ValueKey('typeset-reading-ruler'));
    expect(
      container.read(readingSettingsControllerProvider).readingRuler,
      isTrue,
    );
    await toggle(const ValueKey('typeset-paragraph-focus'));
    expect(
      container.read(readingSettingsControllerProvider).paragraphFocus,
      isTrue,
    );
    final prefs = await SharedPreferences.getInstance();
    final saved = jsonDecode(prefs.getString('reader.settings')!) as Map;
    expect(saved['readingRuler'], isTrue);
    expect(saved['paragraphFocus'], isTrue);
    expect(saved['flow'], ReadingFlow.scrolled.name);
  });

  testWidgets('阅读页签可开关墨水屏模式，主题页签展示自定义配色入口', (tester) async {
    final container = await _pumpPanel(tester);
    await tester.tap(find.text('主题'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('typeset-custom-colors')), findsOneWidget);

    await tester.tap(find.text('阅读'));
    await tester.pumpAndSettle();
    final finder = find.byKey(const ValueKey('typeset-eink-mode'));
    await tester.scrollUntilVisible(
      finder,
      100,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    final rect = tester.getRect(finder);
    await tester.tapAt(Offset(rect.right - 24, rect.center.dy));
    await tester.pumpAndSettle();
    expect(container.read(readingSettingsControllerProvider).einkMode, isTrue);
  });

  testWidgets('主题页签：加号复制当前主题、减号删除自定义主题', (tester) async {
    final container = await _pumpPanel(tester);

    await tester.tap(find.text('主题'));
    await tester.pumpAndSettle();

    // 内置主题：减号禁用、加号可用。
    final remove = tester.widget<IconButton>(
      find.byKey(const ValueKey('typeset-theme-remove')),
    );
    expect(remove.onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('typeset-theme-add')));
    await tester.pumpAndSettle();

    // 复制后弹出改名弹窗；改成「我的副本」并保存。
    expect(find.text('主题名称'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('typeset-theme-name')),
      '我的副本',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final state = container.read(readerThemesControllerProvider);
    expect(state.custom, hasLength(1));
    expect(state.active.name, '我的副本');
    expect(state.active.snapshot, isNotNull);

    await tester.longPress(find.text('我的副本'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('纯色背景'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暖杏').last);
    await tester.pumpAndSettle();
    final changed = container.read(readerThemesControllerProvider).active;
    expect(changed.snapshot?['theme'], 'warm');
    expect(changed.backgroundImage, isEmpty);
    expect(container.read(readingSettingsControllerProvider).lineHeight, 1.7);

    // 现在减号可用：删掉刚建的主题，回退内置主题。
    await tester.tap(find.byKey(const ValueKey('typeset-theme-remove')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    final after = container.read(readerThemesControllerProvider);
    expect(after.custom, isEmpty);
    expect(after.active.builtIn, isTrue);
  });
}
