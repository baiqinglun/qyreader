/// OPDS 1.2 (Atom XML)、OpenSearch Description XML 与 OPDS 2.0 (JSON) 解析器。
///
/// 纯函数实现，无网络与 UI 依赖，便于单元测试。
library;

import 'dart:convert';

import 'package:xml/xml.dart';

import 'opds_models.dart';

/// 解析 OPDS 响应体（自动识别 Atom XML 与 OPDS 2.0 JSON）。
OpdsFeed parseOpdsFeed(String body, {required String baseUrl, String? contentType}) {
  final trimmed = body.trimLeft();
  final ct = (contentType ?? '').toLowerCase();
  if (ct.contains('json') || trimmed.startsWith('{')) {
    return parseOpds2Json(body, baseUrl: baseUrl);
  }
  return parseOpdsAtomXml(body, baseUrl: baseUrl);
}

/// 解析 OPDS 1.2 Atom XML Feed。
OpdsFeed parseOpdsAtomXml(String xmlText, {required String baseUrl}) {
  final doc = XmlDocument.parse(xmlText);
  final feed = doc.rootElement;
  final baseUri = Uri.tryParse(baseUrl);

  final title = _firstChildText(feed, 'title') ?? 'OPDS 书源';
  final subtitle = _firstChildText(feed, 'subtitle');

  String? nextUrl;
  String? searchUrl;
  var searchIsOpenSearchDesc = false;

  for (final link in _directChildren(feed, 'link')) {
    final href = link.getAttribute('href')?.trim();
    if (href == null || href.isEmpty) continue;
    final resolved = _resolveUrl(baseUri, href);
    final rel = (link.getAttribute('rel') ?? '').trim().toLowerCase();
    final type = (link.getAttribute('type') ?? '').trim().toLowerCase();

    if (rel == 'next' && nextUrl == null) {
      nextUrl = resolved;
    } else if (rel == 'search') {
      if (type.contains('opensearchdescription+xml')) {
        searchUrl = resolved;
        searchIsOpenSearchDesc = true;
      } else if (searchUrl == null) {
        searchUrl = resolved;
        searchIsOpenSearchDesc = false;
      }
    }
  }

  final entries = <OpdsEntry>[];
  for (final entry in _directChildren(feed, 'entry')) {
    final parsed = _parseAtomEntry(entry, baseUri);
    if (parsed != null) entries.add(parsed);
  }

  return OpdsFeed(
    title: title,
    url: baseUrl,
    subtitle: subtitle,
    entries: entries,
    nextUrl: nextUrl,
    searchUrl: searchUrl,
    searchIsOpenSearchDesc: searchIsOpenSearchDesc,
  );
}

OpdsEntry? _parseAtomEntry(XmlElement entry, Uri? baseUri) {
  final title = _firstChildText(entry, 'title')?.trim() ?? '';
  if (title.isEmpty) return null;

  final id = _firstChildText(entry, 'id')?.trim() ?? title;
  final updated = _firstChildText(entry, 'updated')?.trim();
  final publisher = _firstChildText(entry, 'publisher')?.trim();
  final language = _firstChildText(entry, 'language')?.trim();

  final rawSummary =
      _firstChildText(entry, 'content') ?? _firstChildText(entry, 'summary');
  final summary = _cleanSummary(rawSummary);

  final authors = <String>[];
  for (final author in _directChildren(entry, 'author')) {
    final name = _firstChildText(author, 'name')?.trim();
    if (name != null && name.isNotEmpty && !authors.contains(name)) {
      authors.add(name);
    }
  }

  final categories = <String>[];
  for (final cat in _directChildren(entry, 'category')) {
    final label =
        (cat.getAttribute('label') ?? cat.getAttribute('term'))?.trim();
    if (label != null && label.isNotEmpty && !categories.contains(label)) {
      categories.add(label);
    }
  }

  String? coverUrl;
  String? thumbnailUrl;
  String? navigationUrl;
  final acquisitions = <OpdsLink>[];

  for (final link in _directChildren(entry, 'link')) {
    final rawHref = link.getAttribute('href')?.trim();
    if (rawHref == null || rawHref.isEmpty) continue;
    final resolved = _resolveUrl(baseUri, rawHref);
    final rel = link.getAttribute('rel')?.trim();
    final relLower = (rel ?? '').toLowerCase();
    final type = link.getAttribute('type')?.trim();
    final typeLower = (type ?? '').toLowerCase();
    final linkTitle = link.getAttribute('title')?.trim();

    if (relLower == 'http://opds-spec.org/image/thumbnail' ||
        relLower == 'x-stanza-cover-image-thumbnail') {
      thumbnailUrl ??= resolved;
      continue;
    }
    if (relLower == 'http://opds-spec.org/image' ||
        relLower == 'x-stanza-cover-image') {
      coverUrl ??= resolved;
      continue;
    }

    final opdsLink = OpdsLink(
      href: resolved,
      rel: rel,
      type: type,
      title: linkTitle,
    );

    if (opdsLink.isAcquisition) {
      acquisitions.add(opdsLink);
      continue;
    }

    if (typeLower.contains('application/atom+xml') ||
        typeLower.contains('application/opds+json') ||
        relLower == 'subsection' ||
        relLower == 'http://opds-spec.org/sort/new' ||
        relLower == 'http://opds-spec.org/sort/popular' ||
        relLower == 'http://opds-spec.org/featured' ||
        relLower == 'http://opds-spec.org/recommended' ||
        relLower == 'http://opds-spec.org/crawlable') {
      navigationUrl ??= resolved;
      continue;
    }

    // 没有显式 type/rel 匹配且不是 image/alternate 时，作为导航候选回退
    if (navigationUrl == null &&
        (relLower.isEmpty || relLower == 'alternate') &&
        !typeLower.startsWith('image/')) {
      navigationUrl = resolved;
    }
  }

  return OpdsEntry(
    id: id,
    title: title,
    authors: authors,
    summary: summary,
    publisher: publisher,
    language: language,
    updated: updated,
    categories: categories,
    coverUrl: coverUrl,
    thumbnailUrl: thumbnailUrl,
    navigationUrl: navigationUrl,
    acquisitionLinks: acquisitions,
  );
}

/// 解析 OpenSearch Description XML，返回可用于搜索的 URL 模板（含 `{searchTerms}`）。
String? parseOpenSearchTemplate(String xmlText, {required String baseUrl}) {
  final doc = XmlDocument.parse(xmlText);
  final root = doc.rootElement;
  final baseUri = Uri.tryParse(baseUrl);

  String? fallback;
  for (final urlEl in _directChildren(root, 'Url')) {
    final template = urlEl.getAttribute('template')?.trim();
    if (template == null || template.isEmpty) continue;
    final type = (urlEl.getAttribute('type') ?? '').toLowerCase();
    final resolved = _resolveUrl(baseUri, template);
    if (type.contains('application/atom+xml') && type.contains('opds-catalog')) {
      return resolved;
    }
    if (type.contains('application/atom+xml') ||
        type.contains('application/opds+json')) {
      fallback ??= resolved;
    } else {
      fallback ??= resolved;
    }
  }
  return fallback;
}

/// 将搜索词代入搜索模板（支持 OpenSearch `{searchTerms}` 与 OPDS 2.0 `{?query}`）。
String expandSearchTemplate(String template, String query) {
  final trimmed = query.trim();
  final encoded = Uri.encodeQueryComponent(trimmed);

  // OpenSearch 风格：...{searchTerms}...（兼容 {searchTerms?}）
  if (template.contains('{searchTerms}') || template.contains('{searchTerms?}')) {
    return template
        .replaceAll('{searchTerms}', encoded)
        .replaceAll('{searchTerms?}', encoded)
        .replaceAll(RegExp(r'\{[^}]+\}'), '');
  }

  // RFC 6570 / OPDS 2.0 简单模板：{?query} 或 {?q,lang}
  final queryMatch = RegExp(r'\{\?([^}]+)\}').firstMatch(template);
  if (queryMatch != null) {
    final params = queryMatch.group(1)!.split(',').map((s) => s.trim()).toList();
    final key = params.contains('query') ? 'query' : params.first;
    final prefix = template.substring(0, queryMatch.start);
    final sep = prefix.contains('?') ? '&' : '?';
    return template.replaceRange(
      queryMatch.start,
      queryMatch.end,
      '$sep$key=$encoded',
    );
  }

  // 没有占位符时，按常见约定追加 ?q=
  final uri = Uri.tryParse(template);
  if (uri == null) return template;
  final nextParams = Map<String, String>.from(uri.queryParameters);
  nextParams['query'] = trimmed;
  return uri.replace(queryParameters: nextParams).toString();
}

/// 解析 OPDS 2.0 JSON Feed。
OpdsFeed parseOpds2Json(String jsonText, {required String baseUrl}) {
  final decoded = jsonDecode(jsonText);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('OPDS 2.0 JSON 顶层必须是对象');
  }
  final baseUri = Uri.tryParse(baseUrl);
  final metadata = decoded['metadata'];
  final metaMap = metadata is Map<String, dynamic> ? metadata : const {};

  final title = _localizedString(metaMap['title']) ?? 'OPDS 书源';
  final subtitle = _localizedString(metaMap['subtitle']);

  String? nextUrl;
  String? searchUrl;
  final feedLinks = decoded['links'];
  if (feedLinks is List) {
    for (final raw in feedLinks) {
      if (raw is! Map<String, dynamic>) continue;
      final href = (raw['href'] as String?)?.trim();
      if (href == null || href.isEmpty) continue;
      final rel = (raw['rel'] as String?)?.trim().toLowerCase() ?? '';
      final resolved = _resolveUrl(baseUri, href);
      if (rel == 'next' && nextUrl == null) {
        nextUrl = resolved;
      } else if (rel == 'search' && searchUrl == null) {
        searchUrl = resolved;
      }
    }
  }

  final entries = <OpdsEntry>[];

  // navigation 条目
  final navigation = decoded['navigation'];
  if (navigation is List) {
    for (var i = 0; i < navigation.length; i++) {
      final raw = navigation[i];
      if (raw is! Map<String, dynamic>) continue;
      final href = (raw['href'] as String?)?.trim();
      final navTitle = (raw['title'] as String?)?.trim();
      if (href == null || href.isEmpty || navTitle == null || navTitle.isEmpty) {
        continue;
      }
      entries.add(
        OpdsEntry(
          id: 'nav:$i:$href',
          title: navTitle,
          navigationUrl: _resolveUrl(baseUri, href),
        ),
      );
    }
  }

  // publications 条目
  final publications = decoded['publications'];
  if (publications is List) {
    for (var i = 0; i < publications.length; i++) {
      final raw = publications[i];
      if (raw is! Map<String, dynamic>) continue;
      final pubMeta = raw['metadata'];
      final pm = pubMeta is Map<String, dynamic> ? pubMeta : const {};
      final pubTitle = _localizedString(pm['title'])?.trim() ?? '';
      if (pubTitle.isEmpty) continue;

      final authors = _extractOpds2Contributors(pm['author']);
      final categories = _extractOpds2Subjects(pm['subject']);
      final publisher = _localizedString(pm['publisher']);
      final language = _localizedString(pm['language']);
      final summary = _cleanSummary(_localizedString(pm['description']));
      final id = (pm['identifier'] as String?)?.trim() ?? 'pub:$i:$pubTitle';

      String? coverUrl;
      String? thumbnailUrl;
      final images = raw['images'];
      if (images is List) {
        for (final img in images) {
          if (img is! Map<String, dynamic>) continue;
          final href = (img['href'] as String?)?.trim();
          if (href == null || href.isEmpty) continue;
          final resolved = _resolveUrl(baseUri, href);
          final width = (img['width'] as num?)?.toInt();
          if (width != null && width <= 300) {
            thumbnailUrl ??= resolved;
          } else {
            coverUrl ??= resolved;
          }
        }
      }

      final acquisitions = <OpdsLink>[];
      final links = raw['links'];
      if (links is List) {
        for (final l in links) {
          if (l is! Map<String, dynamic>) continue;
          final href = (l['href'] as String?)?.trim();
          if (href == null || href.isEmpty) continue;
          final rel = (l['rel'] as String?)?.trim();
          final type = (l['type'] as String?)?.trim();
          final linkTitle = (l['title'] as String?)?.trim();
          final link = OpdsLink(
            href: _resolveUrl(baseUri, href),
            rel: rel,
            type: type,
            title: linkTitle,
          );
          if (link.isAcquisition) {
            acquisitions.add(link);
          }
        }
      }

      entries.add(
        OpdsEntry(
          id: id,
          title: pubTitle,
          authors: authors,
          summary: summary,
          publisher: publisher,
          language: language,
          categories: categories,
          coverUrl: coverUrl,
          thumbnailUrl: thumbnailUrl,
          acquisitionLinks: acquisitions,
        ),
      );
    }
  }

  return OpdsFeed(
    title: title,
    url: baseUrl,
    subtitle: subtitle,
    entries: entries,
    nextUrl: nextUrl,
    searchUrl: searchUrl,
    searchIsOpenSearchDesc: false,
  );
}

Iterable<XmlElement> _directChildren(XmlElement parent, String localName) =>
    parent.childElements.where((el) => el.localName == localName);

String? _firstChildText(XmlElement parent, String localName) {
  for (final el in parent.childElements) {
    if (el.localName == localName) {
      final text = el.innerText.trim();
      if (text.isNotEmpty) return text;
    }
  }
  return null;
}

String _resolveUrl(Uri? baseUri, String rawHref) {
  final trimmed = rawHref.trim();
  if (trimmed.contains('{') && trimmed.contains('}')) {
    // 保留 URI 模板占位符不被 percent-encode
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (baseUri == null) return trimmed;
    final placeholderMap = <String, String>{};
    var idx = 0;
    final safe = trimmed.replaceAllMapped(RegExp(r'\{[^}]+\}'), (m) {
      final token = '__OPDS_TPL_${idx++}__';
      placeholderMap[token] = m.group(0)!;
      return token;
    });
    var resolved = baseUri.resolve(safe).toString();
    placeholderMap.forEach((token, original) {
      resolved = resolved.replaceAll(token, original);
    });
    return resolved;
  }
  final parsed = Uri.tryParse(trimmed);
  if (parsed != null && parsed.hasScheme) return trimmed;
  if (baseUri == null) return trimmed;
  try {
    return baseUri.resolve(trimmed).toString();
  } catch (_) {
    return trimmed;
  }
}

/// 清理 Atom summary / content 中常见的 HTML 标签与实体。
String? _cleanSummary(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.isEmpty) return null;
  // 常见块级标签转换行
  s = s.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
  s = s.replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n\n');
  // 去除其余标签
  s = s.replaceAll(RegExp(r'<[^>]*>'), '');
  // 常见实体解码
  s = s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&nbsp;', ' ');
  s = s.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  return s.isEmpty ? null : s;
}

String? _localizedString(Object? value) {
  if (value is String) {
    final t = value.trim();
    return t.isEmpty ? null : t;
  }
  if (value is List && value.isNotEmpty) {
    return _localizedString(value.first);
  }
  if (value is Map) {
    for (final key in const ['zh', 'zh-CN', 'zh-Hans', 'en']) {
      if (value[key] is String) return (value[key] as String).trim();
    }
    for (final v in value.values) {
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
  }
  return null;
}

List<String> _extractOpds2Contributors(Object? raw) {
  final result = <String>[];
  if (raw is String && raw.trim().isNotEmpty) {
    result.add(raw.trim());
  } else if (raw is Map<String, dynamic>) {
    final name = _localizedString(raw['name']);
    if (name != null) result.add(name);
  } else if (raw is List) {
    for (final item in raw) {
      for (final name in _extractOpds2Contributors(item)) {
        if (!result.contains(name)) result.add(name);
      }
    }
  }
  return result;
}

List<String> _extractOpds2Subjects(Object? raw) {
  final result = <String>[];
  if (raw is String && raw.trim().isNotEmpty) {
    result.add(raw.trim());
  } else if (raw is Map<String, dynamic>) {
    final name = _localizedString(raw['name']) ?? _localizedString(raw['code']);
    if (name != null) result.add(name);
  } else if (raw is List) {
    for (final item in raw) {
      for (final name in _extractOpds2Subjects(item)) {
        if (!result.contains(name)) result.add(name);
      }
    }
  }
  return result;
}
