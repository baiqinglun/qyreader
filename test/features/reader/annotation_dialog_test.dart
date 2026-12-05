/// 标注编辑弹窗：居中最中弹窗、改色、写想法、删除。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/domain/entities/annotation.dart';
import 'package:qy_reader/features/reader/widgets/annotation_dialog.dart';

Annotation _annotation({String? note}) => Annotation(
  id: 'a1',
  bookId: 'b1',
  type: AnnotationType.highlight,
  color: AnnotationColor.yellow,
  locatorStart: '{}',
  locatorEnd: '{}',
  quotedText: '这是一段被划线的原文。',
  note: note,
  createdAt: 1,
  updatedAt: 1,
);

void main() {
  Future<AnnotationEditResult?> Function() openDialog(WidgetTester tester) {
    AnnotationEditResult? result;
    return () async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    result = await showAnnotationEditDialog(
                      context,
                      annotation: _annotation(note: '旧想法'),
                      theme: ReadingTheme.paper,
                    );
                  },
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      return result;
    };
  }

  testWidgets('弹窗：显示原文、颜色、复制 / 擦除 / 添加笔记与长想法输入框', (tester) async {
    final open = openDialog(tester);
    await open();

    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('编辑标注'), findsOneWidget);
    expect(find.text('这是一段被划线的原文。'), findsOneWidget);
    expect(find.text('颜色'), findsOneWidget);
    expect(find.text('想法'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
    expect(find.text('擦除'), findsOneWidget);
    expect(find.text('添加笔记'), findsOneWidget);

    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('annotation-note-field')),
    );
    expect(field.minLines, 4);
    expect(field.maxLines, 8);
    expect(field.controller!.text, '旧想法');
    expect(field.decoration?.hintText, '写点笔记吧~');

    await tester.enterText(
      find.byKey(const ValueKey('annotation-note-field')),
      '新的想法',
    );
    await tester.tap(find.byKey(const ValueKey('annotation-color-blue')));
    await tester.tap(find.byKey(const ValueKey('annotation-save')));
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('保存返回选中的颜色与想法', (tester) async {
    AnnotationEditResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await showAnnotationEditDialog(
                    context,
                    annotation: _annotation(note: '旧想法'),
                    theme: ReadingTheme.white,
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('annotation-note-field')),
      '新的想法',
    );
    await tester.tap(find.text('划线'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('annotation-color-rose')));
    await tester.tap(find.byKey(const ValueKey('annotation-save')));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.color, AnnotationColor.rose);
    expect(result!.note, '新的想法');
    expect(result!.underline, isTrue);
    expect(result!.delete, isFalse);
  });

  testWidgets('复制按钮复制原文并返回 copy 标记', (tester) async {
    AnnotationEditResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await showAnnotationEditDialog(
                    context,
                    annotation: _annotation(),
                    theme: ReadingTheme.paper,
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('annotation-copy')));
    await tester.pumpAndSettle();
    expect(result?.copy, isTrue);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('键盘升起时弹窗占满可用高度，可滚动到保存', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showAnnotationEditDialog(
                  context,
                  annotation: _annotation(note: '旧想法'),
                  theme: ReadingTheme.paper,
                  focusNote: true,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    final dialog = tester.getSize(find.byType(Dialog));
    expect(dialog.height, greaterThan(340));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('annotation-save')),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.byKey(const ValueKey('annotation-save')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('擦除返回 delete 标记', (tester) async {
    AnnotationEditResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await showAnnotationEditDialog(
                    context,
                    annotation: _annotation(),
                    theme: ReadingTheme.paper,
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('annotation-delete')));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.delete, isTrue);
  });
  for (final choice in [
    (AnnotationType.dashed, '虚线'),
    (AnnotationType.wavy, '波浪线'),
    (AnnotationType.marker, '荧光笔'),
  ]) {
    testWidgets('编辑标注可选择${choice.$2}', (tester) async {
      AnnotationEditResult? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => result = await showAnnotationEditDialog(
                  context,
                  annotation: _annotation(note: '想法'),
                  theme: ReadingTheme.white,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(choice.$2));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('annotation-save')));
      await tester.tap(find.byKey(const ValueKey('annotation-save')));
      await tester.pumpAndSettle();
      expect(result!.style, choice.$1);
      expect(result!.note, '想法');
    });
  }
  testWidgets('窄屏可选择新增的颜色', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    AnnotationEditResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showAnnotationEditDialog(
                  context,
                  annotation: _annotation(),
                  theme: ReadingTheme.white,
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
    await tester.ensureVisible(
      find.byKey(const ValueKey('annotation-color-purple')),
    );
    await tester.tap(find.byKey(const ValueKey('annotation-color-purple')));
    await tester.ensureVisible(find.byKey(const ValueKey('annotation-save')));
    await tester.tap(find.byKey(const ValueKey('annotation-save')));
    await tester.pumpAndSettle();
    expect(result!.color, AnnotationColor.purple);
    expect(tester.takeException(), isNull);
  });
}
