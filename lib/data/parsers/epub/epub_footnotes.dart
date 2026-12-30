part of 'epub_parser.dart';

/// 引用区间与目标均为纯正文 UTF-16 偏移。目标章使用解析序号，可能包含空章。
class EpubFootnote {
  const EpubFootnote(
    this.start,
    this.end,
    this.targetIndex,
    this.offset,
    this.body,
  );
  final int start;
  final int end;
  final int targetIndex;
  final int offset;
  final String body;
}

typedef _Key = (String, String);
typedef _Anchor = ({int block, int offset, bool semantic, String body});
typedef _Link = ({int block, int start, String label, _Key key, bool explicit});

bool _hasNoteRole(XmlElement el, RegExp pattern) {
  for (final attr in el.attributes) {
    if (const {'type', 'role', 'class'}.contains(attr.name.local) &&
        pattern.hasMatch(attr.value)) {
      return true;
    }
  }
  return false;
}

final _referenceRole = RegExp(
  r'(^|\s)(doc-noteref|noteref|footnote[-_]?ref|endnote[-_]?ref|fnref|duokan-footnote)($|\s)',
  caseSensitive: false,
);
final _targetRole = RegExp(
  r'(^|\s)(doc-)?(footnote|endnote|rearnote|note|fn)($|\s)',
  caseSensitive: false,
);
final _noteId = RegExp(
  r'^(footnote|endnote|note|fn|ftn|注)[-_]?\d',
  caseSensitive: false,
);
final _marker = RegExp(r'^[\[（(【〔［]?注?[0-9①-⑳⁰¹²³⁴-⁹*†‡]+[\]）)】〕］]?$');
final _backlink = RegExp(r'backlink|backref', caseSensitive: false);

String _noteText(XmlElement element) {
  final text = StringBuffer();
  void visit(XmlNode node) {
    if (node is XmlText) text.write(node.value);
    if (node is! XmlElement || _hasNoteRole(node, _backlink)) return;
    for (final child in node.children) {
      visit(child);
    }
  }
  visit(element);
  return _collapseWhitespace(text.toString());
}

class _DocumentNotes {
  _DocumentNotes(this.path);
  final String path;
  final anchors = <String, _Anchor>{};
  final links = <_Link>[];

  String? _id(XmlElement el) =>
      el.getAttribute('id') ??
      (el.name.local == 'a' ? el.getAttribute('name') : null);

  void anchor(XmlElement el, int block) {
    final id = _id(el);
    if (id == null || id.isEmpty || anchors.containsKey(id)) return;
    final semantic = _hasNoteRole(el, _targetRole);
    if (_blockTags.contains(el.name.local) && el.innerText.trim().isEmpty) {
      return;
    }
    var paragraphs = semantic
        ? el
              .findAllElements('p')
              .map(_noteText)
              .where((s) => s.isNotEmpty)
              .join('\n')
        : '';
    if (semantic && paragraphs.isEmpty) paragraphs = _noteText(el);
    anchors[id] = (
      block: block,
      offset: 0,
      semantic: semantic,
      body: paragraphs,
    );
  }

  void inline(XmlElement el, int block, StringBuffer buf, int start) {
    final id = _id(el);
    final anchor = anchors[id];
    final href = el.name.local == 'a' ? el.getAttribute('href')?.trim() : null;
    if (anchor == null && href == null) return;
    final raw = buf.toString();
    final prefix = _collapseWhitespace(
      raw.substring(0, start).replaceAll(kImagePlaceholder, ''),
    );
    final normalized = _collapseWhitespace(raw.replaceAll(kImagePlaceholder, ''));
    var offset = prefix.length;
    if (offset < normalized.length && normalized[offset] == ' ') offset++;
    if (anchor != null && anchor.block == block) {
      anchors[id!] = (
        block: block,
        offset: offset,
        semantic: anchor.semantic,
        body: anchor.body,
      );
    }
    if (href == null ||
        !href.contains('#') ||
        href.startsWith('/') ||
        href.contains('\\') ||
        href.contains('?') ||
        href.contains(':')) {
      return;
    }
    final String fragment;
    final String file;
    try {
      fragment = Uri.decodeComponent(href.substring(href.indexOf('#') + 1));
      file = Uri.decodeComponent(_stripFragment(href));
    } on FormatException {
      return;
    } on ArgumentError {
      return;
    }
    if (fragment.isEmpty || file.startsWith('/') || file.contains(':')) return;
    final label = normalized.substring(offset);
    if (label.isEmpty || _hasNoteRole(el, _backlink)) return;
    final parent = el.parentElement;
    final marked =
        _hasNoteRole(el, _referenceRole) ||
        (parent != null && _hasNoteRole(parent, _referenceRole));
    final numeric = _marker.hasMatch(label);
    final raised =
        parent?.name.local == 'sup' || el.findElements('sup').isNotEmpty;
    links.add((
      block: block,
      start: offset,
      label: label,
      key: (file.isEmpty ? path : _joinPath(_parentDir(path), file), fragment),
      explicit: marked || (numeric && (raised || _noteId.hasMatch(fragment))),
    ));
  }
}

/// 只为带锚点或引用的块记录元数据。切章、续章均会保留块身份。
class _FootnoteIndex {
  final _anchors = <_Key, (_TextBlock, _Anchor)>{};
  final _links = <(_TextBlock, _Link)>[];
  final _wanted = <_TextBlock>{};
  final _positions = <_TextBlock, (int, int)>{};

  void collect(_DocumentNotes doc, List<_TextBlock> blocks) {
    for (final entry in doc.anchors.entries) {
      final a = entry.value;
      if (a.block >= blocks.length) continue;
      final block = blocks[a.block];
      _anchors[(doc.path, entry.key)] = (block, a);
      _wanted.add(block);
    }
    for (final link in doc.links) {
      if (link.block >= blocks.length) continue;
      _links.add((blocks[link.block], link));
      _wanted.add(blocks[link.block]);
    }
  }

  Set<String> extraPaths(Set<String> docs, Set<String> known) => {
    for (final (_, link) in _links)
      if (link.explicit &&
          docs.contains(link.key.$1) &&
          !known.contains(link.key.$1))
        link.key.$1,
  };

  bool hasTarget(String path) =>
      _links.any((e) => e.$2.key.$1 == path && _anchors.containsKey(e.$2.key));

  String _plain(_TextBlock block) =>
      _collapseWhitespace(block.text.replaceAll(kImagePlaceholder, ''));

  void place(List<_TextBlock> blocks, int chapter, String plain) {
    if (_links.isEmpty || !blocks.any(_wanted.contains)) return;
    // 硬换行合并只在块间插入空格或换行，按顺序定位避免重复段落串位。
    var cursor = 0;
    for (final block in blocks) {
      final text = _plain(block);
      if (text.isEmpty) continue;
      final start = plain.indexOf(text, cursor);
      if (start < 0) continue;
      if (_wanted.contains(block)) _positions[block] = (chapter, start);
      cursor = start + text.length;
    }
  }

  void resolve(List<ParsedChapter> chapters) {
    final byChapter = <int, List<EpubFootnote>>{};
    for (final (block, link) in _links) {
      final target = _anchors[link.key];
      final source = _positions[block];
      if (target == null || source == null) continue;
      final (dest, anchor) = target;
      final position = _positions[dest];
      if (position == null || (!link.explicit && !anchor.semantic)) continue;
      final start = source.$2 + link.start;
      if (!chapters[source.$1].bodyText.startsWith(link.label, start)) continue;
      final text = _plain(dest);
      if (anchor.offset >= text.length) continue;
      final body = anchor.body.isEmpty
          ? text.substring(anchor.offset).trim()
          : anchor.body;
      if (body.isEmpty) continue;
      (byChapter[source.$1] ??= []).add(
        EpubFootnote(
          start,
          start + link.label.length,
          position.$1,
          position.$2 + anchor.offset,
          body,
        ),
      );
    }
    for (final entry in byChapter.entries) {
      chapters[entry.key] = chapters[entry.key].copyWith(
        footnotes: entry.value,
      );
    }
  }
}
