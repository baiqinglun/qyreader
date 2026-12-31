import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:image/image.dart' as img;

class CoverError implements Exception {
  const CoverError(this.message, {this.skipEdition = false});
  final bool skipEdition;
  final String message;
  @override
  String toString() => message;
}

class DoubanEdition {
  const DoubanEdition(this.title, this.info, this.page, this.image);
  final String title, info;
  final Uri page, image;
}

const _restricted = CoverError('豆瓣暂时限制访问，请稍后再试');
const _badImage = CoverError('封面无效或尺寸过大，请换一个版本', skipEdition: true);
const _oversize = CoverError('豆瓣返回的内容过大');
const _maxImage = 4 * 1024 * 1024;

bool _secure(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    !uri.authority.contains('@');
bool _subject(Uri uri) =>
    _secure(uri) &&
    uri.host == 'book.douban.com' &&
    RegExp(r'^/subject/[0-9]+/?$').hasMatch(uri.path);
bool _picture(Uri uri) =>
    _secure(uri) &&
    RegExp(r'^img[0-9]*\.doubanio\.com$').hasMatch(uri.host) &&
    RegExp(
      r'^/view/subject/[a-z]+/public/[A-Za-z0-9_-]+\.jpg$',
    ).hasMatch(uri.path);
Uri _clean(Uri uri) => Uri.https(uri.host, uri.path);

Uri checkedCoverRedirect(Uri from, String location) {
  final next = from.resolve(location);
  if (_picture(from) ? !_picture(next) : !_subject(next)) throw _restricted;
  return _clean(next);
}

Future<Uint8List> readCoverBody(Stream<List<int>> body, int limit) async {
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in body) {
    if (bytes.length + chunk.length > limit) throw _oversize;
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}

Uint8List normalizeDoubanCover(Uint8List data) {
  if (data.length < 4 ||
      data.length > _maxImage ||
      data.first != 255 ||
      data[1] != 216 ||
      data[data.length - 2] != 255 ||
      data.last != 217) {
    throw _badImage;
  }
  try {
    final decoded = img.JpegDecoder(maxPixels: 8000000).decode(data);
    if (decoded == null ||
        decoded.width < 40 ||
        decoded.height < 40 ||
        decoded.width > 5000 ||
        decoded.height > 5000) {
      throw _badImage;
    }
    final resized = decoded.width <= 512 && decoded.height <= 512
        ? decoded
        : img.copyResize(
            decoded,
            width: decoded.width >= decoded.height ? 512 : null,
            height: decoded.height > decoded.width ? 512 : null,
            interpolation: img.Interpolation.average,
          );
    return img.encodeJpg(resized, quality: 82);
  } catch (_) {
    throw _badImage;
  }
}

class DoubanCoverClient {
  final _clients = <HttpClient>{};
  bool _closed = false;
  void close() {
    _closed = true;
    for (final client in _clients) {
      client.close(force: true);
    }
  }

  Future<(Uri, Uint8List)> _fetch(Uri uri, {Uri? referer}) async {
    if (_closed) throw const CoverError('已取消');
    final client = HttpClient()
      ..userAgent = 'QYReader/3 (book cover preview)'
      ..connectionTimeout = const Duration(seconds: 6);
    _clients.add(client);
    try {
      return await _request(
        client,
        uri,
        referer,
      ).timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw const CoverError('连接豆瓣超时，请重试');
    } on CoverError {
      rethrow;
    } catch (_) {
      throw const CoverError('无法连接豆瓣，请检查网络后重试');
    } finally {
      _clients.remove(client);
      client.close(force: true);
    }
  }

  Future<(Uri, Uint8List)> _request(
    HttpClient client,
    Uri uri,
    Uri? referer,
  ) async {
    for (var hop = 0; hop < 4; hop++) {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      if (referer != null) {
        request.headers.set(HttpHeaders.acceptHeader, 'image/jpeg');
        request.headers.set(HttpHeaders.refererHeader, referer.toString());
      }
      final response = await request.close();
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (response.isRedirect && location != null) {
        uri = checkedCoverRedirect(uri, location);
        continue;
      }
      if (response.statusCode == 404) {
        if (referer != null) throw _badImage;
        throw const CoverError('未找到该版本，请检查 ISBN 或链接');
      }
      if (response.statusCode != 200) throw _restricted;
      if (referer != null &&
          response.headers.contentType?.mimeType != 'image/jpeg') {
        throw _badImage;
      }
      final limit = referer == null ? 1024 * 1024 : _maxImage;
      if (response.contentLength > limit) throw _oversize;
      return (uri, await readCoverBody(response, limit));
    }
    throw _restricted;
  }

  Future<List<DoubanEdition>> search(String query, String author) async {
    final value = query.trim();
    if (value.isEmpty) throw const CoverError('请输入书名、ISBN 或详情链接');
    final isbn = value.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
    Uri uri;
    if (value.contains('://') || value.startsWith('book.douban.com')) {
      final link = Uri.tryParse(value);
      if (link == null || !_subject(link)) {
        throw const CoverError('请填写 https://book.douban.com/subject/数字/ 详情链接');
      }
      uri = _clean(link);
    } else if (RegExp(r'^(?:\d{9}[\dX]|\d{13})$').hasMatch(isbn)) {
      uri = Uri.https('book.douban.com', '/isbn/$isbn/');
    } else {
      final url = Uri.https('book.douban.com', '/j/subject_suggest', {
        'q': value,
      });
      return parseSuggestions(
        utf8.decode((await _fetch(url)).$2, allowMalformed: true),
        author,
      );
    }
    final (page, bytes) = await _fetch(uri);
    return [parseDoubanPage(utf8.decode(bytes, allowMalformed: true), page)];
  }

  Future<Uint8List> download(DoubanEdition edition) async {
    if (!_picture(edition.image) || !_subject(edition.page)) throw _badImage;
    final bytes = (await _fetch(
      _clean(edition.image),
      referer: _clean(edition.page),
    )).$2;
    return Isolate.run(() => normalizeDoubanCover(bytes));
  }
}

List<DoubanEdition> parseSuggestions(String body, String author) {
  Object? rows;
  try {
    rows = jsonDecode(body);
  } on FormatException {
    throw _restricted;
  }
  if (rows is! List) throw _restricted;
  final result = <DoubanEdition>[];
  for (final row in rows.whereType<Map>()) {
    if (row['type'] != 'b') continue;
    final page = Uri.tryParse(row['url']?.toString() ?? '');
    final image = Uri.tryParse(row['pic']?.toString() ?? '');
    final title = row['title'];
    if (page == null ||
        !_subject(page) ||
        image == null ||
        !_picture(image) ||
        title is! String ||
        title.isEmpty) {
      continue;
    }
    final info = [
      row['author_name'],
      row['year'],
    ].whereType<String>().where((s) => s.isNotEmpty).join(' · ');
    result.add(
      DoubanEdition(
        title,
        info,
        _clean(page),
        Uri.https(
          image.host,
          image.path.replaceFirst('/subject/s/', '/subject/l/'),
        ),
      ),
    );
    if (result.length == 8) break;
  }
  // 豆瓣按书名联想，作者仅在本地排序，避免漏掉其他译本。
  bool matches(DoubanEdition e) =>
      e.info.toLowerCase().contains(author.trim().toLowerCase());
  return [...result.where(matches), ...result.where((e) => !matches(e))];
}

DoubanEdition parseDoubanPage(String body, Uri page) {
  final fields = <String, String>{};
  for (final tag in RegExp(
    r'<meta\b[^>]*>',
    caseSensitive: false,
  ).allMatches(body)) {
    final attrs = {
      for (final match in RegExp(
        r'''(\w+)\s*=\s*(["'])(.*?)\2''',
      ).allMatches(tag[0]!))
        match[1]!: match[3]!
            .replaceAll('&amp;', '&')
            .replaceAll('&quot;', '"')
            .trim(),
    };
    fields[attrs['property'] ?? ''] = attrs['content'] ?? '';
  }
  final image = Uri.tryParse(fields['og:image'] ?? '');
  final title = fields['og:title'] ?? '';
  if (title.isEmpty) throw _restricted;
  if (!_subject(page) || image == null || !_picture(image)) throw _badImage;
  return DoubanEdition(
    title,
    [
      fields['book:author'],
      fields['book:isbn'],
    ].whereType<String>().join(' · '),
    _clean(page),
    _clean(image),
  );
}
