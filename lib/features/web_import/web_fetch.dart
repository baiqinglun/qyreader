/// 网页与图片下载：HttpClient + 大小/超时上限 + 字符集解码。
///
/// 只支持 http/https；页面默认 20 秒 / 8 MB，图片默认 10 秒 / 8 MB 且
/// 总量封顶。字符集按 HTTP 头 → meta 标签 → UTF-8 兜底解析，
/// GBK/GB2312 站点用 fast_gbk 解码（中文网文站常见编码）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';

/// 浏览器 User-Agent（不少站点会按 UA 拦截非浏览器请求）。
const String kWbUserAgent =
    'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/124.0 Mobile Safari/537.36';

/// 抓到的网页。
class WebPageBytes {
  const WebPageBytes({required this.bytes, required this.contentType});

  final Uint8List bytes;
  final String contentType;
}

class WebFetchException implements Exception {
  const WebFetchException(this.code, this.message);

  /// `fetch.network` / `fetch.http` / `fetch.too_large` / `fetch.timeout`。
  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 抓取网页正文字节。
Future<WebPageBytes> fetchWebPage(
  String url, {
  Duration timeout = const Duration(seconds: 20),
  int maxBytes = 8 * 1024 * 1024,
}) async {
  final uri = Uri.tryParse(url);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    throw const WebFetchException('fetch.network', '链接格式不正确');
  }
  final client = HttpClient();
  try {
    client.userAgent = kWbUserAgent;
    client.connectionTimeout = timeout;
    final request = await client
        .getUrl(uri)
        .timeout(timeout, onTimeout: () => throw TimeoutException('连接超时'));
    final response = await request.close().timeout(timeout);
    if (response.statusCode != 200) {
      throw WebFetchException(
        'fetch.http',
        '网页返回了 HTTP ${response.statusCode}',
      );
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
      if (builder.length > maxBytes) {
        throw const WebFetchException('fetch.too_large', '网页超过 8 MB，暂不支持');
      }
    }
    return WebPageBytes(
      bytes: builder.takeBytes(),
      contentType: response.headers.value('content-type') ?? '',
    );
  } on WebFetchException {
    rethrow;
  } on TimeoutException {
    throw const WebFetchException('fetch.timeout', '网页请求超时');
  } catch (e) {
    throw WebFetchException('fetch.network', '网络请求失败：$e');
  } finally {
    client.close(force: true);
  }
}

/// 按字符集把网页字节解码成文本。
///
/// 优先 HTTP Content-Type 的 charset；没有就扫前 4 KB 的 meta 标签；
/// 都没有按 UTF-8 兜底（allowMalformed 不抛错）。
String decodeWebPage(Uint8List bytes, String contentType) {
  var charset = _charsetOf(contentType);
  charset ??= _charsetOf(
    latin1.decode(bytes.sublist(0, bytes.length > 4096 ? 4096 : bytes.length)),
  );
  final name = (charset ?? 'utf-8').toLowerCase().replaceAll('"', '').trim();
  if (name.contains('gb')) {
    // gb2312 / gbk / gb18030 都按 GBK 解（超集）
    return gbk.decode(bytes, allowMalformed: true);
  }
  if (name == 'big5') {
    return gbk.decode(bytes, allowMalformed: true); // 近似兜底，不引入额外依赖
  }
  return utf8.decode(bytes, allowMalformed: true);
}

String? _charsetOf(String header) {
  final m = RegExp(
    r'charset\s*=\s*"?([A-Za-z0-9_\-]+)"?',
    caseSensitive: false,
  ).firstMatch(header);
  return m?.group(1);
}

/// 批量下载文章图片（按 magic bytes 校验；失败/超限的整张跳过）。
///
/// 返回 url → 字节。规则：最多 [maxImages] 张、单张 ≤ [maxPerImage]、
/// 总量 ≤ [maxTotalBytes]。
Future<Map<String, Uint8List>> downloadWebImages(
  Iterable<String> urls, {
  int maxImages = 30,
  int maxPerImage = 8 * 1024 * 1024,
  int maxTotalBytes = 30 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final out = <String, Uint8List>{};
  var total = 0;
  final client = HttpClient();
  try {
    client.userAgent = kWbUserAgent;
    client.connectionTimeout = timeout;
    for (final url in urls) {
      if (out.length >= maxImages || total >= maxTotalBytes) break;
      final uri = Uri.tryParse(url);
      if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
        continue;
      }
      try {
        final request = await client.getUrl(uri).timeout(timeout);
        final response = await request.close().timeout(timeout);
        if (response.statusCode != 200) continue;
        final builder = BytesBuilder(copy: false);
        var tooBig = false;
        await for (final chunk in response) {
          builder.add(chunk);
          if (builder.length > maxPerImage ||
              total + builder.length > maxTotalBytes) {
            tooBig = true;
            break;
          }
        }
        if (tooBig) continue;
        final bytes = builder.takeBytes();
        // 按 magic bytes 校验是图片（jpg/png/gif/webp），非图片直接丢。
        if (!_looksLikeImage(bytes)) continue;
        out[url] = bytes;
        total += bytes.length;
      } catch (_) {
        continue; // 单张失败不拖垮整篇
      }
    }
  } finally {
    client.close(force: true);
  }
  return out;
}

bool _looksLikeImage(Uint8List b) {
  if (b.length < 12) return false;
  if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true; // jpg
  if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return true;
  if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return true; // gif
  if (b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return true; // webp
  }
  return false;
}
