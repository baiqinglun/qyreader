import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/providers.dart';
import 'package:qy_reader/domain/entities/annotation.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/domain/entities/reading_progress.dart';
import 'package:qy_reader/domain/repositories/annotation_repository.dart';
import 'package:qy_reader/domain/repositories/book_repository.dart';
import 'package:qy_reader/domain/repositories/progress_repository.dart';
import 'package:qy_reader/domain/repositories/stats_repository.dart';
import 'package:qy_reader/features/book_detail/book_detail_page.dart';

const _detailBook = Book(
  id: 'detail-1',
  title: '封面测试书',
  author: '作者',
  format: BookFormat.epub,
  filePath: '/nonexistent/detail-1.epub',
  fileSha256: 'sha',
  fileSize: 1024,
  addedAt: 0,
  updatedAt: 0,
  hlc: '0000000000000-00000-aaaaaaaa',
  deviceId: 'aaaaaaaa',
);

class _FakeBookRepo implements BookRepository {
  @override
  Future<Book?> getById(String id) async => _detailBook;

  @override
  Future<List<BookChapter>> getChapters(String bookId) async => const [];

  @override
  Stream<List<ShelfItem>> watchShelf() =>
      Stream.value(const [ShelfItem(book: _detailBook)]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeProgressRepo implements ProgressRepository {
  @override
  Future<ReadingProgressSnapshot?> getProgress(String bookId) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeStatsRepo implements StatsRepository {
  @override
  Future<Map<String, int>> bookDailyDurations(
    String bookId, {
    int days = 14,
  }) async => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAnnotationRepo implements AnnotationRepository {
  @override
  Future<List<Annotation>> listForBook(String bookId) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('书籍编辑页长按封面弹出本地选择与豆瓣获取两个入口', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bookRepositoryProvider.overrideWith((ref) async => _FakeBookRepo()),
          progressRepositoryProvider.overrideWith(
            (ref) async => _FakeProgressRepo(),
          ),
          statsRepositoryProvider.overrideWith((ref) async => _FakeStatsRepo()),
          annotationRepositoryProvider.overrideWith(
            (ref) async => _FakeAnnotationRepo(),
          ),
        ],
        child: const MaterialApp(home: BookDetailPage(bookId: 'detail-1')),
      ),
    );
    // 等待异步 File.exists() 完成
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    // 封面占位框内显示书名，长按触发更换封面弹窗
    final coverFinder = find.text('封面测试书').first;
    await tester.longPress(coverFinder);
    await tester.pumpAndSettle();

    expect(find.text('更换封面'), findsOneWidget);
    expect(find.text('从本地选择封面'), findsOneWidget);
    expect(find.text('从豆瓣获取封面'), findsOneWidget);
  });
}
