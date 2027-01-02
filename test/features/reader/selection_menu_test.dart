/// 选区菜单：复制 / 划线 / 高亮 / 笔记 / 从此听 五个入口。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/domain/entities/annotation.dart';
import 'package:qy_reader/features/reader/reader_bridge_events.dart';
import 'package:qy_reader/features/reader/widgets/selection_menu.dart';

void main() {
  testWidgets('五个动作都能点击并回调', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final taps = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              SelectionMenu(
                rect: const SelectionRect(
                  left: 20,
                  top: 300,
                  width: 1,
                  height: 1,
                ),
                theme: ReadingTheme.paper,
                onCopy: () => taps.add('copy'),
                onUnderline: () => taps.add('underline'),
                onHighlight: () => taps.add('highlight'),
                onNote: () => taps.add('note'),
                onListen: () => taps.add('listen'),
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('selection-menu')), findsOneWidget);
    expect(find.text('跨页'), findsNothing);
    for (final label in ['复制', '划线', '高亮', '笔记', '从此听']) {
      expect(find.text(label), findsOneWidget);
      await tester.tap(find.text(label));
      await tester.pump();
    }
    expect(taps, ['copy', 'underline', 'highlight', 'note', 'listen']);
  });

  testWidgets('有未定位笔记时多一个「定位」入口', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var locateTaps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              SelectionMenu(
                rect: const SelectionRect(
                  left: 20,
                  top: 300,
                  width: 1,
                  height: 1,
                ),
                theme: ReadingTheme.paper,
                onCopy: () {},
                onUnderline: () {},
                onHighlight: () {},
                onNote: () {},
                onLocateNote: () => locateTaps++,
                onListen: () {},
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('定位'), findsOneWidget);
    await tester.tap(find.text('定位'));
    await tester.pump();
    expect(locateTaps, 1);
  });

  testWidgets('选区菜单可切换标注颜色', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    AnnotationColor? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              SelectionMenu(
                rect: const SelectionRect(
                  left: 20,
                  top: 300,
                  width: 1,
                  height: 1,
                ),
                theme: ReadingTheme.paper,
                selectedColor: AnnotationColor.yellow,
                onColorSelected: (c) => picked = c,
                onCopy: () {},
                onUnderline: () {},
                onHighlight: () {},
                onNote: () {},
                onListen: () {},
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('selection-color-purple')));
    await tester.pump();
    expect(picked, AnnotationColor.purple);
  });

  testWidgets('选区菜单传入 onAskAi 时显示「问AI」并回调', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var asked = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              SelectionMenu(
                rect: const SelectionRect(
                  left: 20,
                  top: 300,
                  width: 1,
                  height: 1,
                ),
                theme: ReadingTheme.paper,
                onCopy: () {},
                onUnderline: () {},
                onHighlight: () {},
                onNote: () {},
                onListen: () {},
                onAskAi: () => asked++,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('问AI'), findsOneWidget);
    await tester.tap(find.text('问AI'));
    await tester.pump();
    expect(asked, 1);
  });

  testWidgets('传入 onLookup 时显示「查词」并回调，窄屏不溢出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var lookup = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              SelectionMenu(
                rect: const SelectionRect(
                  left: 20,
                  top: 300,
                  width: 1,
                  height: 1,
                ),
                theme: ReadingTheme.paper,
                onCopy: () {},
                onUnderline: () {},
                onHighlight: () {},
                onNote: () {},
                onListen: () {},
                onAskAi: () {},
                onLocateNote: () {},
                onLookup: () => lookup++,
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('查词'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('查词'));
    await tester.pump();
    expect(lookup, 1);
  });

  testWidgets('传入 onTranslate 时显示「翻译」并回调；全部动作两行不溢出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var translated = 0;
    var lookedUp = 0;
    var asked = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              SelectionMenu(
                rect: const SelectionRect(
                  left: 20,
                  top: 300,
                  width: 1,
                  height: 1,
                ),
                theme: ReadingTheme.paper,
                onCopy: () {},
                onUnderline: () {},
                onHighlight: () {},
                onNote: () {},
                onListen: () {},
                onAskAi: () => asked++,
                onLocateNote: () {},
                onLookup: () => lookedUp++,
                onTranslate: () => translated++,
              ),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    for (final label in [
      '复制',
      '查词',
      '翻译',
      '划线',
      '高亮',
      '笔记',
      '定位',
      '从此听',
      '问AI',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('翻译'));
    await tester.tap(find.text('问AI'));
    await tester.tap(find.text('查词'));
    await tester.pump();
    expect(translated, 1);
    expect(asked, 1);
    expect(lookedUp, 1);
  });

  testWidgets('传入 onQuickStyle 时展示一步标注样式行并直接回调', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final styles = <AnnotationType>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              SelectionMenu(
                rect: const SelectionRect(
                  left: 20,
                  top: 300,
                  width: 1,
                  height: 1,
                ),
                theme: ReadingTheme.paper,
                onCopy: () {},
                onUnderline: () {},
                onHighlight: () {},
                onNote: () {},
                onListen: () {},
                onQuickStyle: styles.add,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('selection-style-dashed')));
    await tester.tap(find.byKey(const ValueKey('selection-style-wavy')));
    await tester.tap(find.byKey(const ValueKey('selection-style-marker')));
    await tester.pump();
    expect(styles, [
      AnnotationType.dashed,
      AnnotationType.wavy,
      AnnotationType.marker,
    ]);
    expect(tester.takeException(), isNull);
  });
}
