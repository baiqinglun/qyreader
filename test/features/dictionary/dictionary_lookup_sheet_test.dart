/// 离线查词面板：从选区打开、展示词条与空态。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/features/dictionary/dictionary_lookup_sheet.dart';
import 'package:qy_reader/features/dictionary/offline_dictionary.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);

  final Directory root;

  @override
  Future<String?> getApplicationSupportPath() async =>
      Directory('${root.path}/support').path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('查词面板展示导入词典中的词条', (tester) async {
    final root = Directory.systemTemp.createTempSync('qy-dict-ui-');
    addTearDown(() => root.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(root);
    final source = File('${root.path}/sample.json')
      ..writeAsStringSync('{"阅读": "看书并理解内容"}');
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(
      () => container
          .read(offlineDictionaryProvider.notifier)
          .importFromFile(source.path),
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDictionaryLookupSheet(
                  context,
                  query: '阅读',
                  theme: ReadingTheme.paper,
                ),
                child: const Text('查词'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('查词'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('dictionary-query-field')),
      findsOneWidget,
    );
    expect(find.text('阅读'), findsWidgets);
    expect(find.text('看书并理解内容'), findsOneWidget);
    expect(find.byKey(const ValueKey('dictionary-result-阅读')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有词典时显示导入提示', (tester) async {
    final root = Directory.systemTemp.createTempSync('qy-dict-empty-');
    addTearDown(() => root.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(root);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(
      () => container.read(offlineDictionaryProvider.notifier).ensureLoaded(),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: DictionaryLookupSheet(query: '测试')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有导入离线词典'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('dictionary-sheet-import')),
      findsOneWidget,
    );
  });
}
