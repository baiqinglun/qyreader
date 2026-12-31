import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:qy_reader/app/providers.dart';
import 'package:qy_reader/core/db/app_database.dart';
import 'package:qy_reader/core/hlc.dart';
import 'package:qy_reader/data/covers/douban_cover.dart';
import 'package:qy_reader/data/covers/local_cover.dart';
import 'package:qy_reader/data/repositories/book_repository_impl.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/domain/repositories/book_repository.dart';
import 'package:qy_reader/features/shelf/widgets/book_card.dart';
import 'package:qy_reader/features/shelf/widgets/book_spine.dart';
import 'package:qy_reader/features/shelf/widgets/local_cover_sheet.dart';
import 'package:qy_reader/features/shelf/widgets/recent_shelf.dart';

import '../../data/parsers/epub_parser_test.dart' show buildEpub;

final _samplePng = Uint8List.fromList(
  img.encodePng(img.Image(width: 400, height: 800)),
);
final _sampleJpg = Uint8List.fromList(
  img.encodeJpg(img.Image(width: 120, height: 180)),
);
final _tinyPng = Uint8List.fromList(
  img.encodePng(img.Image(width: 16, height: 16)),
);

const _book = Book(
  id: 'local-cover-book',
  title: '测试书',
  author: '作者甲',
  format: BookFormat.epub,
  filePath: '',
  fileSha256: '',
  fileSize: 0,
  coverPath: 'old-cover.jpg',
  addedAt: 0,
  updatedAt: 0,
  hlc: '',
  deviceId: '',
);

class _FakeRepo implements BookRepository {
  final writes = <(Book, List<int>)>[];
  bool shouldThrow = false;

  @override
  Future<void> replaceCover(Book book, List<int> jpeg) async {
    if (shouldThrow) throw StateError('disk full');
    writes.add((book, jpeg));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('normalizeLocalCover 支持 PNG/JPG 并缩放到长边 512', () {
    final normalizedPng = normalizeLocalCover(_samplePng);
    final decodedPng = img.decodeJpg(normalizedPng);
    expect(decodedPng, isNotNull);
    expect(decodedPng!.height, 512);
    expect(decodedPng.width, 256);

    final normalizedJpg = normalizeLocalCover(_sampleJpg);
    final decodedJpg = img.decodeJpg(normalizedJpg);
    expect(decodedJpg, isNotNull);
    expect(decodedJpg!.width, 120);
    expect(decodedJpg.height, 180);
  });

  test('normalizeLocalCover 拒绝空数据、超大体积、非图片、损坏图与过小图', () {
    expect(
      () => normalizeLocalCover(Uint8List(0)),
      throwsA(isA<CoverError>()),
    );
    expect(
      () => normalizeLocalCover(Uint8List(kLocalCoverMaxBytes + 1)),
      throwsA(isA<CoverError>()),
    );
    expect(
      () => normalizeLocalCover(Uint8List.fromList('not an image'.codeUnits)),
      throwsA(isA<CoverError>()),
    );
    expect(
      () => normalizeLocalCover(Uint8List.fromList([255, 216, 255, 217])),
      throwsA(isA<CoverError>()),
    );
    expect(() => normalizeLocalCover(_tinyPng), throwsA(isA<CoverError>()));
  });

  test('loadLocalCoverFile 读取合法图片并拒绝缺失/空/非图片文件', () async {
    final dir = await Directory.systemTemp.createTemp('qy_local_cover_test_');
    addTearDown(() => dir.delete(recursive: true));

    final pngFile = File('${dir.path}/cover.png')..writeAsBytesSync(_samplePng);
    final emptyFile = File('${dir.path}/empty.jpg')..writeAsBytesSync(const []);
    final textFile = File('${dir.path}/fake.jpg')
      ..writeAsStringSync('hello world');

    final output = await loadLocalCoverFile(pngFile.path);
    expect(img.decodeJpg(output)!.height, 512);

    await expectLater(
      loadLocalCoverFile('${dir.path}/missing.png'),
      throwsA(isA<CoverError>()),
    );
    await expectLater(
      loadLocalCoverFile(emptyFile.path),
      throwsA(isA<CoverError>()),
    );
    await expectLater(
      loadLocalCoverFile(textFile.path),
      throwsA(isA<CoverError>()),
    );
  });

  testWidgets('取消选择、坏图失败、预览取消均不写入，确认后写入指定书并提示成功', (tester) async {
    final repo = _FakeRepo();
    String? nextPath;
    bool? lastResult;
    Future<Uint8List> fakeLoad(String path) async {
      if (path == 'bad.jpg') throw const CoverError('无法解析该图片，请选择有效的 JPG、PNG 或 WebP 图片');
      return _sampleJpg;
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookRepositoryProvider.overrideWith((ref) async => repo)],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () async {
                  lastResult = await showLocalCoverPicker(
                    context,
                    ref,
                    _book,
                    pickFile: () async => nextPath,
                    loadFile: fakeLoad,
                  );
                },
                child: const Text('选择封面'),
              ),
            ),
          ),
        ),
      ),
    );

    // 1. 取消选文件
    nextPath = null;
    await tester.tap(find.text('选择封面'));
    await tester.pumpAndSettle();
    expect(lastResult, isFalse);
    expect(repo.writes, isEmpty);

    // 2. 损坏/非图片文件
    nextPath = 'bad.jpg';
    await tester.tap(find.text('选择封面'));
    await tester.pumpAndSettle();
    expect(find.text('无法解析该图片，请选择有效的 JPG、PNG 或 WebP 图片'), findsOneWidget);
    expect(lastResult, isFalse);
    expect(repo.writes, isEmpty);
    ScaffoldMessenger.of(tester.element(find.text('选择封面'))).clearSnackBars();
    await tester.pumpAndSettle();

    // 3. 合法图片预览后取消
    nextPath = 'good.jpg';
    await tester.tap(find.text('选择封面'));
    await tester.pumpAndSettle();
    expect(find.text('更换封面？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(lastResult, isFalse);
    expect(repo.writes, isEmpty);

    // 4. 合法图片预览后确认替换
    await tester.tap(find.text('选择封面'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认更换'));
    await tester.pumpAndSettle();
    expect(lastResult, isTrue);
    expect(repo.writes, hasLength(1));
    expect(repo.writes.single.$1, _book);
    expect(repo.writes.single.$2, _sampleJpg);
    expect(find.text('已更换封面'), findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.text('选择封面'))).clearSnackBars();
    await tester.pumpAndSettle();

    // 5. 写入失败提示错误
    repo.shouldThrow = true;
    await tester.tap(find.text('选择封面'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认更换'));
    await tester.pumpAndSettle();
    expect(lastResult, isFalse);
    expect(find.text('封面保存失败，请检查存储空间或重新打开书籍'), findsOneWidget);
  });

  testWidgets('本地封面写入数据库并重开后持久化，且书架/最近在读/书脊三处同步刷新', (tester) async {
    late ShelfItem persisted;
    late String newCoverPath;
    await tester.runAsync(() async {
      final tempDir = await Directory.systemTemp.createTemp(
        'qy_local_cover_db_',
      );
      final dbFile = File('${tempDir.path}/covers.sqlite');
      final epubFile = File('${tempDir.path}/fixture.epub')
        ..writeAsBytesSync(buildEpub());
      final localPng = File('${tempDir.path}/custom.png')
        ..writeAsBytesSync(_samplePng);

      var db = AppDatabase(NativeDatabase(dbFile));
      var repo = BookRepositoryImpl(
        db: db,
        hlcClock: HlcClock(deviceId: 'testdev1'),
        deviceId: 'testdev1',
        libraryDir: tempDir,
      );
      try {
        final imported = (await repo.importFromFile(epubFile.path)).when(
          ok: (b) => b,
          failure: (e) => throw StateError('$e'),
        );
        final oldCoverPath = imported.coverPath;
        final bytes = await loadLocalCoverFile(localPng.path);
        await repo.replaceCover(imported, bytes);

        // 重开磁盘数据库验证持久化
        await db.close();
        db = AppDatabase(NativeDatabase(dbFile));
        repo = BookRepositoryImpl(
          db: db,
          hlcClock: HlcClock(deviceId: 'testdev1'),
          deviceId: 'testdev1',
          libraryDir: tempDir,
        );

        persisted = (await repo.watchShelf().first).single;
        newCoverPath = persisted.book.coverPath!;
        expect(newCoverPath, isNot(oldCoverPath));
        expect(await File(newCoverPath).readAsBytes(), bytes);
        expect(persisted.book.title, imported.title);
        expect(persisted.book.author, imported.author);
      } finally {
        await db.close();
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    });

    // 验证网格、最近在读、书脊三处都展示新封面路径
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              SizedBox(
                width: 90,
                height: 120,
                child: BookCard(
                  item: persisted,
                  onOpen: () {},
                  onManage: () {},
                ),
              ),
              RecentShelf(
                items: [persisted],
                onOpen: (_) {},
                onManage: (_) {},
                onHide: () {},
              ),
              BookSpine(book: persisted.book, onTap: () {}, onLongPress: () {}),
            ],
          ),
        ),
      ),
    );
    final images = tester.widgetList<Image>(find.byType(Image));
    expect(images, hasLength(3));
    for (final image in images) {
      final provider = image.image;
      final file = provider is ResizeImage ? provider.imageProvider : provider;
      expect((file as FileImage).file.path, newCoverPath);
    }
  });
}
