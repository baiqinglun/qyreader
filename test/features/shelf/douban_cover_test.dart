import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:qy_reader/app/providers.dart';
import 'package:qy_reader/data/covers/douban_cover.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/domain/repositories/book_repository.dart';
import 'package:qy_reader/features/shelf/widgets/book_card.dart';
import 'package:qy_reader/features/shelf/widgets/book_spine.dart';
import 'package:qy_reader/features/shelf/widgets/recent_shelf.dart';
import 'package:qy_reader/features/shelf/widgets/douban_cover_sheet.dart';

const page = 'https://book.douban.com/subject/4913064/';
const pic = 'https://img9.doubanio.com/view/subject/s/public/s29869926.jpg';
final jpeg = img.encodeJpg(img.Image(width: 80, height: 120));
const book = Book(
  id: 'only',
  title: '原书',
  author: '原作者',
  format: BookFormat.epub,
  filePath: '',
  fileSha256: '',
  fileSize: 0,
  addedAt: 0,
  updatedAt: 0,
  hlc: '',
  deviceId: '',
);

class _Client extends DoubanCoverClient {
  final queries = <String>[];
  @override
  Future<List<DoubanEdition>> search(String query, String author) async {
    queries.add('$query $author');
    if (query == '失败') throw const CoverError('网络错误');
    return [DoubanEdition('活着', '余华 · 2012', Uri.parse(page), Uri.parse(pic))];
  }

  @override
  Future<Uint8List> download(DoubanEdition edition) async => jpeg;
}

class _Repo implements BookRepository {
  final writes = <Book>[];
  @override
  Future<void> replaceCover(Book book, List<int> image) async {
    expect(image, jpeg);
    writes.add(book);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('候选只保留书籍与可信图片，作者优先，联想小图换为大图', () {
    final row = {
      'title': '活着',
      'type': 'b',
      'url': page,
      'pic': pic,
      'year': '2012',
    };
    final rows = parseSuggestions(
      jsonEncode([
        row,
        {...row, 'author_name': '余华'},
        {...row, 'type': 'a'},
        {...row, 'pic': 'https://example.com/a.jpg'},
      ]),
      '余华',
    );
    expect(rows, hasLength(2));
    expect(rows.first.info, '余华 · 2012');
    expect(rows.first.image.path, contains('/l/'));
    expect(
      () => parseSuggestions('<html>验证</html>', ''),
      throwsA(isA<CoverError>()),
    );
  });
  test('详情页属性顺序与版本识别', () {
    final e = parseDoubanPage(
      '''<meta content="活着" property="og:title" />
   <meta property='og:image' content='$pic'>
   <meta property="book:author" content="余华"><meta property="book:isbn" content="9787506365437">''',
      Uri.parse(page),
    );
    expect(e.info, '余华 · 9787506365437');
    expect(e.image.toString(), pic);
  });
  test('拒绝非 HTTPS、用户信息、跨站及跨类型跳转', () async {
    final client = DoubanCoverClient();
    addTearDown(client.close);
    for (final value in [
      'http://book.douban.com/subject/1/',
      'https://user@book.douban.com/subject/1/',
      'https://book.douban.com:444/subject/1/',
      'https://book.douban.com.evil.com/subject/1/',
      'https://127.0.0.1/',
    ]) {
      await expectLater(client.search(value, ''), throwsA(isA<CoverError>()));
      expect(
        () => checkedCoverRedirect(Uri.parse(page), value),
        throwsA(isA<CoverError>()),
      );
    }
    expect(
      () => checkedCoverRedirect(Uri.parse(pic), page),
      throwsA(isA<CoverError>()),
    );
    expect(
      checkedCoverRedirect(Uri.parse(page), '/subject/2/?from=x').toString(),
      'https://book.douban.com/subject/2/',
    );
  });
  test('限制分块累计体积，拒绝伪 JPEG，压缩长边', () async {
    await expectLater(
      readCoverBody(
        Stream.fromIterable([
          [1, 2],
          [3],
        ]),
        2,
      ),
      throwsA(isA<CoverError>()),
    );
    expect(
      () => normalizeDoubanCover(Uint8List.fromList([255, 216, 255, 217])),
      throwsA(isA<CoverError>()),
    );
    final result = normalizeDoubanCover(
      img.encodeJpg(img.Image(width: 400, height: 800)),
    );
    expect(img.decodeJpg(result)!.height, 512);
  });
  testWidgets('同一本书换路径后网格、最近在读和书脊都更新图片', (tester) async {
    for (final path in ['old.jpg', 'new.jpg']) {
      final item = ShelfItem(book: book.copyWith(coverPath: path));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                SizedBox(
                  width: 90,
                  height: 120,
                  child: BookCard(item: item, onOpen: () {}, onManage: () {}),
                ),
                RecentShelf(
                  items: [item],
                  onOpen: (_) {},
                  onManage: (_) {},
                  onHide: () {},
                ),
                BookSpine(book: item.book, onTap: () {}, onLongPress: () {}),
              ],
            ),
          ),
        ),
      );
      final images = tester.widgetList<Image>(find.byType(Image));
      expect(images, hasLength(3));
      for (final image in images) {
        final provider = image.image;
        final file = provider is ResizeImage
            ? provider.imageProvider
            : provider;
        expect((file as FileImage).file.path, path);
      }
    }
  });

  testWidgets('进入不联网，搜索失败和预览取消不写入，确认只写指定书', (tester) async {
    final client = _Client();
    final repo = _Repo();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookRepositoryProvider.overrideWith((ref) async => repo)],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () =>
                    showDoubanCoverSheet(context, ref, book, client: client),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await tap('打开');
    expect(client.queries, isEmpty);
    expect(find.text('原书'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '失败');
    await tap('搜索封面');
    expect(find.text('网络错误'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '活着');
    await tester.enterText(find.byType(TextField).last, '余华');
    await tap('搜索封面');
    expect(client.queries.last, '活着 余华');
    await tap('预览封面');
    await tap('取消');
    expect(repo.writes, isEmpty);
    await tap('预览封面');
    await tap('确认更换');
    expect(repo.writes, [book]);
  });
}
