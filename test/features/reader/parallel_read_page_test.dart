/// 双书对照阅读页单测：双窗格标题、选书弹层、空态与换书入口。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/providers.dart';
import 'package:qy_reader/core/result.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/domain/entities/reading_progress.dart';
import 'package:qy_reader/domain/repositories/book_repository.dart';
import 'package:qy_reader/domain/repositories/progress_repository.dart';
import 'package:qy_reader/features/reader/parallel/parallel_read_page.dart';
import 'package:qy_reader/features/shelf/shelf_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBookRepository implements BookRepository {
  _FakeBookRepository(this._books);

  final Map<String, Book> _books;

  @override
  Future<Book?> getById(String bookId) async => _books[bookId];

  @override
  Future<void> touchOpened(String bookId) async {}

  @override
  Future<void> flushOpened(String bookId) async {}

  @override
  Future<void> replaceCover(Book book, List<int> jpeg) async {}

  @override
  Future<int> renameTag(String from, String to) async => 0;

  @override
  Future<int> deleteTag(String tag) async => 0;

  @override
  Future<void> deleteBook(String bookId, {required bool deleteAnnotations}) =>
      throw UnimplementedError();

  @override
  Future<List<BookChapter>> getChapters(String bookId) async => const [];

  @override
  Future<Result<Book>> importFromFile(
    String sourcePath, {
    bool returnExistingOnDuplicate = false,
  }) => throw UnimplementedError();

  @override
  Future<Result<Book>> replaceBookContent(String bookId, String sourcePath) =>
      throw UnimplementedError();

  @override
  Future<void> setPersonalization(
    String bookId, {
    int? rating,
    String? review,
    List<String>? tags,
    String? category,
    BookReadStatus? readStatus,
  }) async {}

  @override
  Future<void> applyReadingState(
    String bookId, {
    BookReadStatus? readStatus,
    int? lastOpenedAt,
    int? finishedAt,
  }) async {}

  @override
  Future<void> setFavorite(String bookId, bool favorite) async {}

  @override
  Future<void> setPreciseTypesetting(String bookId, bool enabled) async {}

  @override
  Future<void> setPinned(String bookId, bool pinned) async {}

  @override
  Future<void> updateBookMeta(String bookId, {String? title, String? author}) =>
      Future.value();

  @override
  Stream<List<ShelfItem>> watchShelf() => Stream.value(const []);
}

class _FakeProgressRepository implements ProgressRepository {
  int saveCalls = 0;

  @override
  Future<ReadingProgressSnapshot?> getProgress(String bookId) async => null;

  @override
  Future<void> saveProgress({
    required String bookId,
    required String locator,
    required double percent,
  }) async {
    saveCalls++;
  }

  @override
  Future<void> saveExternalProgress({
    required String bookId,
    required double percent,
  }) async {}
}

Book _book(String id, String title) => Book(
  id: id,
  title: title,
  format: BookFormat.txt,
  filePath: '/nonexistent/$id.txt',
  fileSha256: 'sha-$id',
  fileSize: 128,
  addedAt: 0,
  updatedAt: 0,
  hlc: '0000000000000-00000-aaaaaaaa',
  deviceId: 'aaaaaaaa',
);

ShelfItem _item(Book book) => ShelfItem(book: book, percent: 0);

Future<void> _pump(
  WidgetTester tester, {
  required List<Book> books,
  required List<Book> shelf,
  String? initialOtherBookId,
}) async {
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        bookRepositoryProvider.overrideWith(
          (ref) async =>
              _FakeBookRepository({for (final b in books) b.id: b}),
        ),
        progressRepositoryProvider.overrideWith(
          (ref) async => _FakeProgressRepository(),
        ),
        shelfItemsProvider.overrideWith(
          (ref) => Stream.value([for (final b in shelf) _item(b)]),
        ),
      ],
      child: MaterialApp(
        home: ParallelReadPage(
          primaryBookId: books.first.id,
          initialOtherBookId: initialOtherBookId,
        ),
      ),
    ),
  );
  // 不用 pumpAndSettle：窗格里的加载圈是永久动画，等它不会停。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('对照页并排渲染两本书的窗格标题（窄屏上下排列）', (tester) async {
    await _pump(
      tester,
      books: [_book('a', '书甲'), _book('b', '书乙')],
      shelf: [_book('a', '书甲'), _book('b', '书乙'), _book('c', '书丙')],
      initialOtherBookId: 'b',
    );

    expect(find.text('书甲'), findsOneWidget);
    expect(find.text('书乙'), findsOneWidget);
    // 只有对照窗格有「换一本书」
    expect(find.byTooltip('换一本书'), findsOneWidget);
    // 打开整本书按钮两侧都有
    expect(find.byTooltip('打开整本书'), findsNWidgets(2));
  });

  testWidgets('未选对照书：显示空态并自动弹选书，选中后载入该书', (tester) async {
    await _pump(
      tester,
      books: [_book('a', '书甲'), _book('c', '书丙')],
      shelf: [_book('a', '书甲'), _book('c', '书丙')],
      initialOtherBookId: null,
    );

    // 自动弹出选书层；主书窗格照常显示，对照窗格是空态
    expect(find.text('选择对照书籍'), findsOneWidget);
    expect(find.text('书甲'), findsOneWidget);
    expect(find.text('还没选择对照书籍'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('parallel-pick-c')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('还没选择对照书籍'), findsNothing);
    expect(find.text('书丙'), findsOneWidget);
    expect(find.byTooltip('换一本书'), findsOneWidget);
  });

  testWidgets('拖动分隔条调整两侧比例（页面保持双窗格）', (tester) async {
    await _pump(
      tester,
      books: [_book('a', '书甲'), _book('b', '书乙')],
      shelf: const [],
      initialOtherBookId: 'b',
    );

    await tester.drag(
      find.byKey(const ValueKey('parallel-divider')),
      const Offset(0, 120),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('书甲'), findsOneWidget);
    expect(find.text('书乙'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
