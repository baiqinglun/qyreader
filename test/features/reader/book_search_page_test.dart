import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/providers.dart';
import 'package:qy_reader/domain/repositories/search_repository.dart';
import 'package:qy_reader/features/reader/widgets/search_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Search implements SearchRepository {
  final pending = <String, Completer<List<BookSearchHit>>>{};

  @override
  Future<List<BookSearchHit>> search({
    required String bookId,
    required String query,
    int limit = 50,
  }) => (pending[query] = Completer<List<BookSearchHit>>()).future;

  @override
  Future<bool> hasIndex(String bookId) async => true;

  @override
  Future<void> indexBook(
    String bookId,
    List<(int, String, String, String)> chapters,
  ) async {}
}

void main() {
  testWidgets('全书搜索丢弃过期结果，清空后可再次搜索', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repo = _Search();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [searchRepositoryProvider.overrideWith((ref) async => repo)],
        child: const MaterialApp(home: BookSearchPage(bookId: 'book')),
      ),
    );
    await tester.pumpAndSettle();
    for (final term in ['旧词', '新词']) {
      await tester.enterText(find.byType(TextField), term);
      await tester.pump();
      await tester.tap(find.byTooltip('搜索'));
      await tester.pump();
    }
    repo.pending['新词']!.complete(const [
      BookSearchHit(
        chapterIdx: 1,
        href: 'ch2',
        chapterTitle: '第二章',
        snippet: '【新词】',
      ),
    ]);
    await tester.pumpAndSettle();
    repo.pending['旧词']!.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('第二章'), findsOneWidget);
    expect(find.text('显示 1 条结果'), findsOneWidget);
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle();
    expect(find.text('第二章'), findsNothing);
    expect(find.text('输入关键词检索全书'), findsOneWidget);
  });
}
