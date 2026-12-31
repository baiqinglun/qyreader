/// OPDS 协议数据模型（兼容 OPDS 1.2 Atom XML 与 OPDS 2.0 JSON）。
library;

/// 一个已保存的 OPDS 服务源配置（密码单独存 flutter_secure_storage）。
class OpdsServer {
  const OpdsServer({
    required this.id,
    required this.name,
    required this.url,
    this.username,
    this.hasPassword = false,
    this.addedAt = 0,
  });

  /// 唯一标识（UUID）。
  final String id;

  /// 用户自定义显示名称。
  final String name;

  /// OPDS 根目录入口地址（http:// 或 https://）。
  final String url;

  /// 可选 Basic Auth 用户名。
  final String? username;

  /// 是否在安全存储中保存了密码。
  final bool hasPassword;

  /// 添加时间戳（epoch ms）。
  final int addedAt;

  /// 是否配置了认证信息。
  bool get hasAuth =>
      (username != null && username!.trim().isNotEmpty) || hasPassword;

  OpdsServer copyWith({
    String? id,
    String? name,
    String? url,
    String? username,
    bool clearUsername = false,
    bool? hasPassword,
    int? addedAt,
  }) {
    return OpdsServer(
      id: id ?? this.id,
      name: name ?? this.name,
      url: url ?? this.url,
      username: clearUsername ? null : (username ?? this.username),
      hasPassword: hasPassword ?? this.hasPassword,
      addedAt: addedAt ?? this.addedAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'url': url,
    if (username != null && username!.trim().isNotEmpty)
      'username': username!.trim(),
    'hasPassword': hasPassword,
    'addedAt': addedAt,
  };

  factory OpdsServer.fromJson(Map<String, dynamic> json) {
    final rawUsername = (json['username'] as String?)?.trim();
    return OpdsServer(
      id: (json['id'] as String?)?.trim() ?? '',
      name: (json['name'] as String?)?.trim() ?? '未命名书源',
      url: (json['url'] as String?)?.trim() ?? '',
      username: (rawUsername == null || rawUsername.isEmpty)
          ? null
          : rawUsername,
      hasPassword: json['hasPassword'] as bool? ?? false,
      addedAt: (json['addedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 链接语义类型。
enum OpdsLinkKind {
  /// 导航到子目录 / 分组 / 榜单。
  navigation,

  /// 下载电子书文件（acquisition）。
  acquisition,

  /// 封面或缩略图。
  image,

  /// 下一页分页链接。
  next,

  /// 上一页分页链接。
  previous,

  /// 搜索入口（OpenSearch 描述文件或内联模板）。
  search,

  /// 其他未分类链接。
  other,
}

/// OPDS 条目或 Feed 中的一条链接。
class OpdsLink {
  const OpdsLink({
    required this.href,
    this.rel,
    this.type,
    this.title,
    this.templated = false,
  });

  /// 已基于 Feed URL 解析过的绝对地址（模板链接可能包含 `{searchTerms}`）。
  final String href;

  /// rel 属性（如 `next`、`http://opds-spec.org/acquisition` 等）。
  final String? rel;

  /// MIME 类型（如 `application/epub+zip`）。
  final String? type;

  /// 可选标题。
  final String? title;

  /// 是否为 URI 模板（OPDS 2.0 `{?query}` 或 OpenSearch `{searchTerms}`）。
  final bool templated;

  /// 规范化后的 MIME（去掉 `; charset=...` 等参数，全小写）。
  String get mimeBase {
    final raw = type?.trim().toLowerCase() ?? '';
    final semi = raw.indexOf(';');
    return semi >= 0 ? raw.substring(0, semi).trim() : raw;
  }

  /// 是否为电子书下载链接。
  bool get isAcquisition {
    final r = (rel ?? '').toLowerCase();
    final t = (type ?? '').toLowerCase();
    if (r.startsWith('http://opds-spec.org/acquisition')) return true;
    if (t.contains('application/atom+xml') || t.contains('application/opds+json')) {
      return false;
    }
    if (r == 'alternate' || r == 'related' || r == 'self' || r == 'start' || r == 'next' || r == 'previous') {
      return false;
    }
    return inferredFormat != null;
  }

  /// 是否为受本阅读器支持的电子书格式。
  bool get isSupportedBookFormat => switch (inferredFormat) {
    'EPUB' || 'MOBI' || 'AZW3' || 'AZW' || 'TXT' || 'MD' => true,
    _ => false,
  };

  /// 根据 MIME 或 URL 推断书籍格式标签（大写），无法判断返回 null。
  String? get inferredFormat {
    final mime = mimeBase;
    if (mime == 'application/epub+zip' || mime == 'application/epub') {
      return 'EPUB';
    }
    if (mime == 'application/x-mobipocket-ebook' ||
        mime == 'application/x-mobi8-ebook') {
      return 'MOBI';
    }
    if (mime == 'application/vnd.amazon.ebook' ||
        mime == 'application/vnd.amazon.mobi8-ebook') {
      return 'AZW3';
    }
    if (mime == 'text/plain') return 'TXT';
    if (mime == 'text/markdown' || mime == 'text/x-markdown') return 'MD';
    if (mime == 'application/pdf') return 'PDF';
    if (mime == 'application/x-cbz' || mime == 'application/vnd.comicbook+zip') {
      return 'CBZ';
    }
    if (mime == 'application/x-fb2+xml' || mime == 'text/fb2+xml') {
      return 'FB2';
    }

    final uri = Uri.tryParse(href);
    final path = (uri?.path ?? href).toLowerCase();
    if (path.endsWith('.epub')) return 'EPUB';
    if (path.endsWith('.azw3')) return 'AZW3';
    if (path.endsWith('.azw')) return 'AZW';
    if (path.endsWith('.mobi')) return 'MOBI';
    if (path.endsWith('.txt')) return 'TXT';
    if (path.endsWith('.md') || path.endsWith('.markdown')) return 'MD';
    if (path.endsWith('.pdf')) return 'PDF';
    if (path.endsWith('.cbz')) return 'CBZ';
    if (path.endsWith('.fb2')) return 'FB2';
    return null;
  }

  /// 该格式在默认展示与下载时的优先级（越小越靠前）。
  int get formatPriority => switch (inferredFormat) {
    'EPUB' => 0,
    'AZW3' => 1,
    'MOBI' => 2,
    'AZW' => 3,
    'TXT' => 4,
    'MD' => 5,
    _ => 9,
  };

  /// 文件扩展名（含点，如 `.epub`）。
  String? get extension => switch (inferredFormat) {
    'EPUB' => '.epub',
    'AZW3' => '.azw3',
    'AZW' => '.azw',
    'MOBI' => '.mobi',
    'TXT' => '.txt',
    'MD' => '.md',
    'PDF' => '.pdf',
    'CBZ' => '.cbz',
    'FB2' => '.fb2',
    _ => null,
  };
}

/// 一条 OPDS 条目（可能是子目录，也可能是一本可下载的书）。
class OpdsEntry {
  const OpdsEntry({
    required this.id,
    required this.title,
    this.authors = const [],
    this.summary,
    this.publisher,
    this.language,
    this.updated,
    this.categories = const [],
    this.coverUrl,
    this.thumbnailUrl,
    this.navigationUrl,
    this.acquisitionLinks = const [],
  });

  final String id;
  final String title;
  final List<String> authors;
  final String? summary;
  final String? publisher;
  final String? language;
  final String? updated;
  final List<String> categories;
  final String? coverUrl;
  final String? thumbnailUrl;
  final String? navigationUrl;
  final List<OpdsLink> acquisitionLinks;

  /// 是否是可下载的书籍条目。
  bool get isBook => acquisitionLinks.isNotEmpty;

  /// 是否是导航目录条目。
  bool get isNavigation => !isBook && navigationUrl != null;

  /// 优先展示的封面地址。
  String? get displayCoverUrl => thumbnailUrl ?? coverUrl;

  /// 详情面板展示的高清封面地址。
  String? get detailCoverUrl => coverUrl ?? thumbnailUrl;

  /// 合并后的作者文案。
  String get authorText => authors.join('、');

  /// 受支持的下载链接，按优先级排序（EPUB 优先）。
  List<OpdsLink> get sortedAcquisitionLinks {
    final copy = List<OpdsLink>.from(acquisitionLinks);
    copy.sort((a, b) => a.formatPriority.compareTo(b.formatPriority));
    return copy;
  }

  /// 仅 QYReader 可直接导入阅读的链接。
  List<OpdsLink> get supportedAcquisitionLinks =>
      sortedAcquisitionLinks.where((l) => l.isSupportedBookFormat).toList();
}

/// 一次 Feed 请求解析出来的目录页。
class OpdsFeed {
  const OpdsFeed({
    required this.title,
    required this.url,
    this.subtitle,
    this.entries = const [],
    this.nextUrl,
    this.searchUrl,
    this.searchIsOpenSearchDesc = false,
  });

  final String title;
  final String url;
  final String? subtitle;
  final List<OpdsEntry> entries;
  final String? nextUrl;

  /// 搜索入口地址：可能是 OpenSearch 描述文件 XML，也可能直接是带占位符的模板。
  final String? searchUrl;

  /// true 表示 [searchUrl] 指向 `application/opensearchdescription+xml`。
  final bool searchIsOpenSearchDesc;

  /// 是否存在搜索能力。
  bool get hasSearch => searchUrl != null && searchUrl!.isNotEmpty;

  /// 分离出导航目录条目。
  List<OpdsEntry> get navigationEntries =>
      entries.where((e) => e.isNavigation).toList();

  /// 分离出书籍条目。
  List<OpdsEntry> get bookEntries => entries.where((e) => e.isBook).toList();
}
