/// OPDS HTTP 客户端：拉取目录、解析 OpenSearch、下载封面与电子书文件。
///
/// 安全约束：
/// - 仅允许 http/https 协议；
/// - Basic Auth 凭据仅在同源（scheme + host + port 一致）请求中附带，
///   重定向到第三方域名时自动剥离 Authorization 头；
/// - 下载文件名做安全清洗并限制白名单扩展名，防止路径穿越。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'opds_models.dart';
import 'opds_parser.dart';

/// OPDS 网络请求或解析失败异常（携带可直接展示给用户的中文说明）。
class OpdsException implements Exception {
  const OpdsException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 校验并规范化用户输入的 OPDS 地址。
///
/// 返回错误提示文案；合法时返回 null。
String? validateOpdsUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '请输入 OPDS 地址';
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return '请输入完整的 http:// 或 https:// 地址';
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    return '仅支持 http:// 或 https:// 协议';
  }
  return null;
}

/// 判断两个 URI 是否同源（scheme + host + port）。
bool isSameOrigin(Uri a, Uri b) {
  int effectivePort(Uri u) {
    if (u.hasPort) return u.port;
    return u.scheme.toLowerCase() == 'https' ? 443 : 80;
  }

  return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
      a.host.toLowerCase() == b.host.toLowerCase() &&
      effectivePort(a) == effectivePort(b);
}

/// 根据 HTTP 响应头、链接与书名推断安全的本地文件名。
String resolveDownloadFileName({
  required String bookTitle,
  required OpdsLink link,
  String? contentDisposition,
  String? contentType,
}) {
  String? fromHeader;
  if (contentDisposition != null && contentDisposition.isNotEmpty) {
    // 优先匹配 RFC 5987 filename*=UTF-8''...
    final star = RegExp(
      r'''filename\*\s*=\s*(?:UTF-8|utf-8)''([^;\r\n]+)''',
    ).firstMatch(contentDisposition);
    if (star != null) {
      try {
        fromHeader = Uri.decodeComponent(star.group(1)!.trim());
      } catch (_) {
        fromHeader = star.group(1)!.trim();
      }
    } else {
      final plain = RegExp(
        r'''filename\s*=\s*(?:"([^"]+)"|([^;\r\n]+))''',
      ).firstMatch(contentDisposition);
      final raw = (plain?.group(1) ?? plain?.group(2))?.trim();
      if (raw != null && raw.isNotEmpty) fromHeader = raw;
    }
  }

  final rawName = (fromHeader != null && fromHeader.isNotEmpty)
      ? fromHeader
      : bookTitle.trim();
  final baseName = p.basename(rawName.isEmpty ? 'opds_book' : rawName);

  // 清洗非法文件名字符
  var sanitized = baseName
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
      .trim();
  if (sanitized.isEmpty || sanitized == '.' || sanitized == '..') {
    sanitized = 'opds_book';
  }

  const allowedExts = {'.epub', '.azw3', '.azw', '.mobi', '.txt', '.md', '.markdown'};
  final currentExt = p.extension(sanitized).toLowerCase();
  if (allowedExts.contains(currentExt)) {
    return sanitized;
  }

  // 推断扩展名
  String? ext = link.extension;
  if (ext == null || !allowedExts.contains(ext)) {
    final ct = (contentType ?? '').toLowerCase();
    if (ct.contains('epub')) {
      ext = '.epub';
    } else if (ct.contains('mobipocket')) {
      ext = '.mobi';
    } else if (ct.contains('amazon')) {
      ext = '.azw3';
    } else if (ct.contains('markdown')) {
      ext = '.md';
    } else if (ct.contains('text/plain')) {
      ext = '.txt';
    }
  }
  if (ext == null || !allowedExts.contains(ext)) {
    ext = '.epub';
  }

  final stem = currentExt.isEmpty ? sanitized : p.basenameWithoutExtension(sanitized);
  final safeStem = stem.length > 80 ? stem.substring(0, 80) : stem;
  return '$safeStem$ext';
}

/// OPDS HTTP 客户端。
class OpdsClient {
  OpdsClient({
    required this.baseUrl,
    this.username,
    this.password,
    HttpClient? httpClient,
    this.timeout = const Duration(seconds: 25),
    this.downloadTimeout = const Duration(minutes: 3),
  }) : _baseUri = Uri.parse(baseUrl),
       _http = httpClient ?? HttpClient() {
    _http.connectionTimeout = timeout;
  }

  final String baseUrl;
  final String? username;
  final String? password;
  final Duration timeout;
  final Duration downloadTimeout;
  final Uri _baseUri;
  final HttpClient _http;
  bool _closed = false;

  String? get _authHeaderValue {
    final u = username?.trim() ?? '';
    final pwd = password ?? '';
    if (u.isEmpty && pwd.isEmpty) return null;
    final token = base64Encode(utf8.encode('$u:$pwd'));
    return 'Basic $token';
  }

  /// 释放底层连接池。
  void close({bool force = false}) {
    if (_closed) return;
    _closed = true;
    _http.close(force: force);
  }

  /// 拉取并解析一个 OPDS Feed 页面。
  Future<OpdsFeed> fetchFeed(String url) async {
    final (response, finalUri) = await _getWithRedirects(
      url,
      accept:
          'application/atom+xml;profile=opds-catalog, application/opds+json, application/atom+xml, application/xml, application/json, */*',
      timeout: timeout,
    );
    _checkStatus(response.statusCode, finalUri);
    final body = await _readBodyString(response, timeout: timeout);
    final contentType = response.headers.contentType?.toString();
    try {
      return parseOpdsFeed(
        body,
        baseUrl: finalUri.toString(),
        contentType: contentType,
      );
    } on FormatException catch (e) {
      throw OpdsException('OPDS 目录解析失败：${e.message}');
    } catch (e) {
      throw OpdsException('OPDS 目录解析失败，请确认该地址是有效的 OPDS 服务');
    }
  }

  /// 解析搜索模板：如果是 OpenSearch 描述 XML 会自动再拉一次并提取 `<Url template="..."/>`。
  Future<String?> resolveSearchTemplate(OpdsFeed feed) async {
    final searchUrl = feed.searchUrl;
    if (searchUrl == null || searchUrl.isEmpty) return null;
    if (!feed.searchIsOpenSearchDesc) return searchUrl;
    try {
      final (response, finalUri) = await _getWithRedirects(
        searchUrl,
        accept: 'application/opensearchdescription+xml, application/xml, */*',
        timeout: timeout,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      final body = await _readBodyString(response, timeout: timeout);
      return parseOpenSearchTemplate(body, baseUrl: finalUri.toString());
    } catch (_) {
      return null;
    }
  }

  /// 执行关键词搜索。
  Future<OpdsFeed> search(String searchTemplate, String query) {
    final target = expandSearchTemplate(searchTemplate, query);
    return fetchFeed(target);
  }

  /// 下载封面图字节（供缩略图/详情展示使用，自动携带同源认证）。
  Future<List<int>?> fetchImageBytes(String url, {int maxBytes = 5 * 1024 * 1024}) async {
    try {
      final (response, _) = await _getWithRedirects(
        url,
        accept: 'image/*, */*',
        timeout: const Duration(seconds: 15),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        return null;
      }
      if (response.contentLength > maxBytes) {
        await response.drain<void>();
        return null;
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        bytes.addAll(chunk);
        if (bytes.length > maxBytes) return null;
      }
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  /// 流式下载书籍到临时目录，返回临时文件路径。
  ///
  /// 调用方导入完成后应负责删除返回的临时文件。
  Future<String> downloadBook({
    required OpdsEntry entry,
    required OpdsLink link,
    void Function(int received, int total)? onProgress,
    Directory? targetDir,
  }) async {
    final (response, finalUri) = await _getWithRedirects(
      link.href,
      accept:
          '${link.type ?? 'application/octet-stream'}, application/epub+zip, */*',
      timeout: downloadTimeout,
    );
    _checkStatus(response.statusCode, finalUri);

    final disposition = response.headers.value('content-disposition');
    final contentType = response.headers.contentType?.toString();
    final fileName = resolveDownloadFileName(
      bookTitle: entry.title,
      link: link,
      contentDisposition: disposition,
      contentType: contentType,
    );

    final dir = targetDir ?? await getTemporaryDirectory();
    final opdsDir = Directory(p.join(dir.path, 'qyreader_opds'));
    if (!await opdsDir.exists()) {
      await opdsDir.create(recursive: true);
    }
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final outFile = File(p.join(opdsDir.path, '${stamp}_$fileName'));
    final sink = outFile.openWrite();
    final total = response.contentLength;
    var received = 0;

    try {
      await for (final chunk in response.timeout(downloadTimeout)) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      if (received == 0) {
        if (await outFile.exists()) await outFile.delete();
        throw const OpdsException('下载的文件为空');
      }
      return outFile.path;
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      if (await outFile.exists()) {
        try {
          await outFile.delete();
        } catch (_) {}
      }
      if (e is OpdsException) rethrow;
      if (e is TimeoutException) {
        throw const OpdsException('下载超时，请稍后重试');
      }
      throw OpdsException('下载失败：$e');
    }
  }

  Future<(HttpClientResponse, Uri)> _getWithRedirects(
    String rawUrl, {
    required String accept,
    required Duration timeout,
    int maxRedirects = 5,
  }) async {
    final parsed = Uri.tryParse(rawUrl);
    if (parsed == null ||
        !parsed.hasScheme ||
        (parsed.scheme.toLowerCase() != 'http' &&
            parsed.scheme.toLowerCase() != 'https')) {
      throw const OpdsException('无效的请求地址');
    }
    var current = parsed;

    final auth = _authHeaderValue;
    for (var hop = 0; hop <= maxRedirects; hop++) {
      final HttpClientRequest request;
      try {
        request = await _http.getUrl(current).timeout(timeout);
      } on SocketException catch (e) {
        throw OpdsException('无法连接服务器：${e.message}');
      } on TimeoutException {
        throw const OpdsException('连接服务器超时');
      } on HandshakeException catch (e) {
        throw OpdsException('HTTPS 握手失败：${e.message}');
      }

      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, accept);
      request.headers.set(HttpHeaders.userAgentHeader, 'QYReader-OPDS/1.0');
      if (auth != null && isSameOrigin(_baseUri, current)) {
        request.headers.set(HttpHeaders.authorizationHeader, auth);
      }

      final HttpClientResponse response;
      try {
        response = await request.close().timeout(timeout);
      } on SocketException catch (e) {
        throw OpdsException('网络读取失败：${e.message}');
      } on TimeoutException {
        throw const OpdsException('服务器响应超时');
      } on HandshakeException catch (e) {
        throw OpdsException('HTTPS 握手失败：${e.message}');
      }

      final code = response.statusCode;
      if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null || location.isEmpty) {
          throw OpdsException('重定向缺少目标地址（HTTP $code）', statusCode: code);
        }
        current = current.resolve(location);
        if (current.scheme.toLowerCase() != 'http' &&
            current.scheme.toLowerCase() != 'https') {
          throw const OpdsException('重定向目标协议不受支持');
        }
        continue;
      }

      return (response, current);
    }

    throw const OpdsException('重定向次数过多');
  }

  void _checkStatus(int statusCode, Uri uri) {
    if (statusCode >= 200 && statusCode < 300) return;
    if (statusCode == 401 || statusCode == 403) {
      throw OpdsException('认证失败（HTTP $statusCode），请检查用户名或密码', statusCode: statusCode);
    }
    if (statusCode == 404) {
      throw const OpdsException('未找到对应资源（HTTP 404）', statusCode: 404);
    }
    if (statusCode >= 500) {
      throw OpdsException('OPDS 服务器错误（HTTP $statusCode）', statusCode: statusCode);
    }
    throw OpdsException('请求失败（HTTP $statusCode）', statusCode: statusCode);
  }

  Future<String> _readBodyString(
    HttpClientResponse response, {
    required Duration timeout,
  }) async {
    final bytes = <int>[];
    await for (final chunk in response.timeout(timeout)) {
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }
}
