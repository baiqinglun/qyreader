/// 全书检索仓储单测：trigram 中文检索、snippet、短查询 LIKE 降级、懒重建。
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:qy_reader/core/db/app_database.dart';
import 'package:qy_reader/data/repositories/search_repository_impl.dart';
import 'package:qy_reader/data/sync/book_shard.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/domain/repositories/book_repository.dart';
import 'package:qy_reader/domain/repositories/search_repository.dart';

/// 恒返回 null 书籍的 BookRepository 桩（懒重建不触发路径）。
class _NullBooks implements BookRepository {
  @override
  Future<Book?> getById(String bookId) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 返回内存映射书籍的 BookRepository 桩（用于 TXT/MD 懒重建测试）。
class _MapBooks implements BookRepository {
  _MapBooks(this.items);
  final Map<String, Book> items;

  @override
  Future<Book?> getById(String bookId) async => items[bookId];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late SearchRepository repo;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = AppDatabase(NativeDatabase.memory());
    repo = SearchRepositoryImpl(db: db, books: _NullBooks());
  });

  tearDown(() async => db.close());

  Future<void> seed() => repo.indexBook('b1', [
    (0, 'OEBPS/ch1.xhtml', '第一章', '山川湖海，日月星辰。天地玄黄，宇宙洪荒。'),
    (1, 'OEBPS/ch2.xhtml', '第二章', '寒来暑往，秋收冬藏。闰余成岁，律吕调阳。'),
  ]);

  test('indexBook + 中文长查询命中并带章节信息', () async {
    await seed();
    expect(await repo.hasIndex('b1'), isTrue);

    final hits = await repo.search(bookId: 'b1', query: '山川湖海');
    expect(hits, hasLength(1));
    expect(hits.single.chapterIdx, 0);
    expect(hits.single.href, 'OEBPS/ch1.xhtml');
    expect(hits.single.snippet, contains('山川湖海'));
    expect(hits.single.offset, 0);
  });

  test('重复 indexBook 覆盖旧索引', () async {
    await seed();
    await repo.indexBook('b1', [(0, 'OEBPS/x.xhtml', '新章', '新的正文内容。')]);
    final hits = await repo.search(bookId: 'b1', query: '山川湖海');
    expect(hits, isEmpty);
    expect(await repo.search(bookId: 'b1', query: '新的正文'), hasLength(1));
  });

  test('三字以上查询走 FTS snippet 路径不抛 SQL 异常', () async {
    await seed();
    // 回归：snippet() 的字符串参数曾用双引号（SQLite 视为标识符）报错
    final hits = await repo.search(bookId: 'b1', query: '日月星辰');
    expect(hits, hasLength(1));
    expect(hits.single.snippet, contains('【日月星辰】'));
    // 点击搜索结果要能跳到命中位置，而不是只跳章首。
    expect(hits.single.offset, 5);
  });

  test('两字短查询降级 LIKE 路径仍可命中', () async {
    await seed();
    final hits = await repo.search(bookId: 'b1', query: '寒来');
    expect(hits, hasLength(1));
    expect(hits.single.chapterIdx, 1);
    expect(hits.single.snippet, contains('【寒来】'));
    expect(hits.single.offset, 0);
  });

  test('未命中返回空；空查询返回空', () async {
    await seed();
    expect(await repo.search(bookId: 'b1', query: '不存在的词组'), isEmpty);
    expect(await repo.search(bookId: 'b1', query: '  '), isEmpty);
  });

  test('hasIndex=false 时不崩（懒重建由上层触发，桩返回 null 直接跳过）', () async {
    expect(await repo.hasIndex('nope'), isFalse);
    expect(await repo.search(bookId: 'nope', query: '山川湖海'), isEmpty);
  });

  test('TXT 和 Markdown 缺索引时自动重建并命中关键词，换源后仅命中新文', () async {
    final dir = await Directory.systemTemp.createTemp('qy_search_txt_md');
    addTearDown(() async => dir.delete(recursive: true));

    final txtFile = File('${dir.path}/sample.txt');
    await txtFile.writeAsString('第一章 启程\n江南草长莺飞，旧版专属词句。\n');
    final mdFile = File('${dir.path}/sample.md');
    await mdFile.writeAsString('# 概览\n这里记录了 Markdown 检索样本。\n');

    final books = <String, Book>{
      'txt1': Book(
        id: 'txt1',
        title: '文本书',
        format: BookFormat.txt,
        filePath: txtFile.path,
        fileSha256: 'sha-old',
        fileSize: await txtFile.length(),
        chapterCount: 1,
        wordCount: 20,
        addedAt: 1,
        updatedAt: 1,
        hlc: '00001:00001:a',
        deviceId: 'a',
      ),
      'md1': Book(
        id: 'md1',
        title: '标记书',
        format: BookFormat.md,
        filePath: mdFile.path,
        fileSha256: 'sha-md',
        fileSize: await mdFile.length(),
        chapterCount: 1,
        wordCount: 20,
        addedAt: 1,
        updatedAt: 1,
        hlc: '00001:00001:a',
        deviceId: 'a',
      ),
    };
    final dynamicRepo = SearchRepositoryImpl(db: db, books: _MapBooks(books));

    // 1) TXT / MD 缺索引自动重建并命中
    expect(await dynamicRepo.hasIndex('txt1'), isFalse);
    final txtHits = await dynamicRepo.search(bookId: 'txt1', query: '旧版专属词句');
    expect(txtHits, hasLength(1));
    expect(txtHits.single.snippet, contains('旧版专属词句'));

    expect(await dynamicRepo.hasIndex('md1'), isFalse);
    final mdHits = await dynamicRepo.search(bookId: 'md1', query: '检索样本');
    expect(mdHits, hasLength(1));
    expect(mdHits.single.snippet, contains('检索样本'));

    // 2) 写入本地书籍并通过 BookShard.merge 模拟远端换源：旧索引应失效
    await db.customStatement(
      'INSERT INTO books (id, title, format, file_path, file_sha256, file_size, '
      'chapter_count, word_count, added_at, updated_at, hlc, device_id) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        'txt1',
        '文本书',
        'txt',
        txtFile.path,
        'sha-old',
        await txtFile.length(),
        1,
        20,
        1,
        1,
        '00001:00001:a',
        'a',
      ],
    );
    await txtFile.writeAsString('第一章 更新\n北国风光千里冰封，新版专属词句。\n');
    await BookShard.merge(db, {
      'schema': kBookShardSchema,
      'bookId': 'txt1',
      'books': [
        {
          'id': 'txt1',
          'title': '文本书',
          'format': 'txt',
          'file_path': txtFile.path,
          'file_sha256': 'sha-new',
          'file_size': await txtFile.length(),
          'chapter_count': 1,
          'word_count': 20,
          'added_at': 1,
          'updated_at': 2,
          'hlc': '00002:00001:b',
          'device_id': 'b',
        },
      ],
    });
    expect(await dynamicRepo.hasIndex('txt1'), isFalse);
    expect(await dynamicRepo.search(bookId: 'txt1', query: '旧版专属词句'), isEmpty);
    final newHits = await dynamicRepo.search(bookId: 'txt1', query: '新版专属词句');
    expect(newHits, hasLength(1));
  });
}
