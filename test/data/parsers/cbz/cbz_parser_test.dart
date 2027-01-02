/// CBZ 解析与漫画章单测：页列表 / 自然排序 / 条目读取 / 导入链路 / 章节源。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Locator;
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/core/db/app_database.dart';
import 'package:qy_reader/core/hlc.dart';
import 'package:qy_reader/data/parsers/cbz/cbz_parser.dart';
import 'package:qy_reader/data/repositories/book_repository_impl.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/features/reader/native/native_chapter_source.dart';

/// 最小 JPEG 头（magic bytes 足够，尺寸解析不走这条路）。
Uint8List fakeJpeg([int seed = 1]) {
  final b = Uint8List(64);
  b[0] = 0xFF;
  b[1] = 0xD8;
  b[2] = 0xFF;
  for (var i = 3; i < b.length; i++) {
    b[i] = (seed + i) & 0xFF;
  }
  return b;
}

Uint8List buildCbz(
  Map<String, Uint8List> entries, {
  bool deflate = false,
}) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(
      ArchiveFile.bytes(name, bytes)
        ..compression = deflate
            ? CompressionType.deflate
            : CompressionType.none,
    );
  });
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('qy_reader_cbz');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  int openSeq = 0;

  Future<CbzArchive?> openBytes(
    Uint8List bytes,
  ) async {
    final file = File(
      '${tempDir.path}/t-${DateTime.now().microsecondsSinceEpoch}-'
      '${openSeq++}.cbz',
    );
    await file.writeAsBytes(bytes);
    return CbzArchive.open(file.path);
  }

  test('自然排序：page2 排在 page10 前，大小写扩展名都认', () async {
    final cbz = await openBytes(buildCbz({
      'page10.jpg': fakeJpeg(10),
      'page2.jpg': fakeJpeg(2),
      'Cover.PNG': fakeJpeg(0),
    }));
    expect(cbz, isNotNull);
    expect(cbz!.imagePages(), ['Cover.PNG', 'page2.jpg', 'page10.jpg']);
    cbz.close();
  });

  test('跳过 __MACOSX、隐藏文件与非图片条目', () async {
    final cbz = await openBytes(buildCbz({
      'a.jpg': fakeJpeg(1),
      '__MACOSX/a.jpg._comment': Uint8List.fromList([0x00]),
      '.DS_Store': Uint8List.fromList([0x00]),
      'info.txt': Uint8List.fromList([0x74, 0x78, 0x74]),
    }));
    expect(cbz!.imagePages(), ['a.jpg']);
    cbz.close();
  });

  test('store 与 deflate 两种压缩方式都能读出原字节', () async {
    final source = fakeJpeg(7);
    final stored = await openBytes(buildCbz({'p.jpg': source}));
    final deflated = await openBytes(buildCbz({'p.jpg': source}, deflate: true));
    expect(await stored!.readEntry('p.jpg'), source);
    expect(await deflated!.readEntry('p.jpg'), source);
    // 缺失条目返回 null
    expect(await stored.readEntry('missing.jpg'), isNull);
    stored.close();
    deflated.close();
  });

  test('非 zip 内容返回 null；空包没有图片页', () async {
    final file = File('${tempDir.path}/bad.cbz');
    await file.writeAsBytes([1, 2, 3, 4, 5]);
    expect(await CbzArchive.open(file.path), isNull);

    final zip = await openBytes(
      buildCbz({'only.txt': Uint8List.fromList([0x61])}),
    );
    expect(zip!.imagePages(), isEmpty);
    zip.close();
  });

  test('导入 CBZ：格式 cbz、单章、封面取首页、不进 FTS', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = BookRepositoryImpl(
      db: db,
      hlcClock: HlcClock(deviceId: 'testdev1'),
      deviceId: 'testdev1',
      libraryDir: tempDir,
    );
    final cbzFile = File('${tempDir.path}/我的漫画.cbz');
    await cbzFile.writeAsBytes(
      buildCbz({
        '001.jpg': fakeJpeg(1),
        '002.jpg': fakeJpeg(2),
        '003.jpg': fakeJpeg(3),
      }),
    );
    final result = await repo.importFromFile(cbzFile.path);
    final book = result.when(
      ok: (b) => b,
      failure: (e) => throw StateError('导入失败: ${e.message}'),
    );
    expect(book.format, BookFormat.cbz);
    expect(book.title, '我的漫画');
    expect(book.chapterCount, 1);
    expect(book.wordCount, 0);
    expect(book.coverPath, isNotNull);
    expect(book.filePath.endsWith('.cbz'), isTrue);

    final chapters = await repo.getChapters(book.id);
    expect(chapters, hasLength(1));
    expect(chapters.single.href, 'cbz://pages');

    final rows = await db
        .customSelect('SELECT book_id FROM book_fts')
        .get();
    expect(rows, isEmpty, reason: '漫画没有正文，不应进检索索引');
    await db.close();
  });

  test('章节源：CBZ 整本单章，每页一个占位段，进度偏移随页推进', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = BookRepositoryImpl(
      db: db,
      hlcClock: HlcClock(deviceId: 'testdev1'),
      deviceId: 'testdev1',
      libraryDir: tempDir,
    );
    final cbzFile = File('${tempDir.path}/m.cbz');
    await cbzFile.writeAsBytes(
      buildCbz({
        'b.jpg': fakeJpeg(2),
        'a.jpg': fakeJpeg(1),
      }),
    );
    final result = await repo.importFromFile(cbzFile.path);
    final book = result.when(
      ok: (b) => b,
      failure: (e) => throw StateError('导入失败: ${e.message}'),
    );

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final chapters = await container.read(
      nativeChaptersProvider(NativeChaptersKey.of(book)).future,
    );
    expect(chapters, hasLength(1));
    final chapter = chapters.single;
    expect(chapter.comic, isTrue);
    expect(chapter.paragraphs, hasLength(2));
    // 占位符保留在纯文本坐标：进度偏移按页推进
    expect(chapter.text, '\uFFFC\n\uFFFC');
    expect(chapter.layoutText, chapter.text);
    expect(chapter.imageOffsets, [0, 2]);
    expect(chapter.images[0].ref.widthPct, 1.0);
    expect(chapter.images[0].ref.src, 'a.jpg');
    expect(chapter.images[1].ref.src, 'b.jpg');
  });

  test('buildComicChapters：构造结果与图片一一对应且居中段落', () {
    final chapter = buildComicChapters(
      pages: ['x/1.jpg', 'x/2.jpg', 'x/3.jpg'],
      title: '测试',
    );
    expect(chapter.comic, isTrue);
    expect(chapter.paragraphs, hasLength(3));
    expect(chapter.imageOffsets, [0, 2, 4]);
    expect(
      chapter.imageRefs.map((r) => r.src),
      ['x/1.jpg', 'x/2.jpg', 'x/3.jpg'],
    );
    expect(chapter.paragraphCentered, everyElement(isTrue));
    expect(chapter.paragraphLevels, everyElement(0));
  });
}
