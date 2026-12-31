/// 「笔记回顾」数据流：全库划线 + 全库书签。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../app/providers.dart';
import '../../data/repositories/book_repository_impl.dart';
import '../../domain/entities/annotation.dart';
import '../../domain/entities/book.dart';
import '../../domain/entities/bookmark.dart';
import '../../domain/repositories/annotation_repository.dart';

part 'notes_providers.g.dart';

/// 全库划线（新在前，实时刷新）。
@riverpod
Stream<List<Annotation>> allAnnotations(Ref ref) async* {
  final AnnotationRepository repo = await ref.watch(
    annotationRepositoryProvider.future,
  );
  yield* repo.watchAll();
}

/// 全库书签（新在前，实时刷新）。
@riverpod
Stream<List<Bookmark>> allBookmarks(Ref ref) async* {
  final AnnotationRepository repo = await ref.watch(
    annotationRepositoryProvider.future,
  );
  yield* repo.watchAllBookmarks();
}

/// 已从书架移除但保留了笔记的归档书籍（供笔记概览与漫游继续展示/导出）。
final archivedNoteBooksProvider = StreamProvider.autoDispose<List<ShelfItem>>((
  ref,
) async* {
  final repo = await ref.watch(bookRepositoryProvider.future);
  if (repo is BookRepositoryImpl) {
    yield* repo.watchArchivedForNotes();
  } else {
    yield const <ShelfItem>[];
  }
});

/// 合并书架书籍与「删书保留笔记」的归档书籍（按 id 去重）。
List<ShelfItem> mergeNotesBooks(
  List<ShelfItem> shelfItems,
  List<ShelfItem> archivedItems,
) {
  if (archivedItems.isEmpty) return shelfItems;
  final seen = <String>{for (final item in shelfItems) item.book.id};
  return [
    ...shelfItems,
    for (final item in archivedItems)
      if (seen.add(item.book.id)) item,
  ];
}
