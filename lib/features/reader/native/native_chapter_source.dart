/// 原生文本阅读面的章节文本源。
///
/// 复用 `parseEpub`（与全书检索同一条解析链），拿到每章的纯文本，
/// 供 `NativePaginator` 分页、`NativeReaderView` 渲染。
/// 解析在 isolate 里跑，不阻塞 UI。
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Locator;

import '../../../data/parsers/cbz/cbz_parser.dart';
import '../../../data/parsers/epub/epub_block_style.dart';
import '../../../data/parsers/epub/epub_image_ref.dart';
import '../../../data/parsers/epub/epub_parser.dart';
import '../../../data/parsers/plain_text_parser.dart';
import '../../../core/locator.dart';
import '../../../domain/entities/book.dart';

/// 章内一个排版段落（正文段或标题）。
class NativeParagraph {
  const NativeParagraph({
    required this.text,
    required this.start,
    this.level = 0,
    this.centered = false,
    this.style,
  });

  /// 段落文本（空白已收敛）。
  final String text;

  /// 在章正文里的起始字符偏移（与 [NativeChapter.text] 对齐）。
  final int start;

  /// 标题级别：0 = 正文，1..6 = 标题（数字越小级别越高）。
  final int level;

  /// 原书是否显式居中。
  final bool centered;

  /// 原书样式（精排用）。
  final EpubBlockStyle? style;

  /// 是否标题。
  bool get isHeading => level > 0;
}

/// 一章的正文（原生渲染用）。
///
/// 段落用三个平行数组存（起点/级别/居中），`paragraphs` 惰性生成对象：
/// 一本 770 万字、41 万段的双语诗集，若解析时就为每段建对象，isolate
/// 拷贝足以把真机内存打爆（正文直接出不来）。
class NativeChapter {
  NativeChapter._({
    required this.idx,
    required this.tocIndex,
    required this.title,
    required this.href,
    required String text,
    String? plainText,
    required this.paragraphStarts,
    required this.paragraphLevels,
    required this.paragraphCentered,
    required this.paragraphStyles,
    required this.paragraphStyleIds,
    this.imageOffsets = const <int>[],
    this.imageRefs = const <EpubImageRef>[],
    this.footnotes = const [],
    this.comic = false,
  }) : layoutText = text,
       text = plainText ??
           (text.contains(kImagePlaceholder) ? textWithoutImages(text) : text);

  /// 从解析结果构造（紧凑数组）。
  factory NativeChapter.fromCompact({
    required int idx,
    int? tocIndex,
    required String title,
    required String href,
    required String text,
    String? plainText,
    required List<int> paragraphStarts,
    required List<int> paragraphLevels,
    required List<bool> paragraphCentered,
    List<EpubBlockStyle> paragraphStyles = const <EpubBlockStyle>[],
    List<int> paragraphStyleIds = const <int>[],
    List<int> imageOffsets = const <int>[],
    List<EpubImageRef> imageRefs = const <EpubImageRef>[],
    List<EpubFootnote> footnotes = const [],
    bool comic = false,
  }) {
    // 旧数据/纯文本：没有段落数组时整章作为一段
    if (paragraphStarts.isEmpty && text.trim().isNotEmpty) {
      return NativeChapter._(
        idx: idx,
        tocIndex: tocIndex ?? idx,
        title: title,
        href: href,
        text: text.trim(),
        plainText: plainText,
        paragraphStarts: const <int>[0],
        paragraphLevels: const <int>[0],
        paragraphCentered: const <bool>[false],
        paragraphStyles: const <EpubBlockStyle>[],
        paragraphStyleIds: const <int>[-1],
        imageOffsets: imageOffsets,
        imageRefs: imageRefs,
        footnotes: footnotes,
        comic: comic,
      );
    }
    return NativeChapter._(
      idx: idx,
      tocIndex: tocIndex ?? idx,
      title: title,
      href: href,
      text: text,
      plainText: plainText,
      paragraphStarts: paragraphStarts,
      paragraphLevels: paragraphLevels,
      paragraphCentered: paragraphCentered,
      paragraphStyles: paragraphStyles,
      paragraphStyleIds: paragraphStyleIds,
      imageOffsets: imageOffsets,
      imageRefs: imageRefs,
      footnotes: footnotes,
      comic: comic,
    );
  }

  /// 从块对象构造（测试/工具用）。
  factory NativeChapter.fromBlocks({
    required int idx,
    required String title,
    required String href,
    required List<ParsedBlock> blocks,
    required String fallbackText,
  }) {
    final source = blocks.isNotEmpty
        ? blocks
        : <ParsedBlock>[
            if (fallbackText.trim().isNotEmpty)
              ParsedBlock(text: fallbackText.trim()),
          ];
    final starts = <int>[];
    final levels = <int>[];
    final centered = <bool>[];
    final styles = <EpubBlockStyle>[];
    final styleIds = <int>[];
    final buffer = StringBuffer();
    final blockImages = <EpubImageRef>[];
    int idOf(EpubBlockStyle style) {
      final existing = styles.indexOf(style);
      if (existing >= 0) return existing;
      styles.add(style);
      return styles.length - 1;
    }

    for (final b in source) {
      final text = b.text.trim();
      if (text.isEmpty) continue;
      if (buffer.isNotEmpty) buffer.write(String.fromCharCode(10));
      starts.add(buffer.length);
      levels.add(b.level);
      centered.add(b.centered);
      styleIds.add(b.style == null ? -1 : idOf(b.style!));
      blockImages.addAll(b.images);
      buffer.write(text);
    }
    final refs = pairImageRefs(buffer.toString(), blockImages);
    return NativeChapter.fromCompact(
      idx: idx,
      title: title,
      href: href,
      text: buffer.toString(),
      paragraphStarts: starts,
      paragraphLevels: levels,
      paragraphCentered: centered,
      paragraphStyles: styles,
      paragraphStyleIds: styleIds,
      imageOffsets: [for (final r in refs) r.offset],
      imageRefs: [for (final r in refs) r.ref],
    );
  }

  /// 章序号（0 基，与解析出的 spine 顺序一致）。
  final int idx;

  /// 原书目录序号。原生阅读跳过空章节后，正文序号 idx 可能与它不同。
  final int tocIndex;

  /// 章标题。
  final String title;

  /// zip 内 href（目录跳转按它匹配）。
  final String href;

  /// 正文纯文本（段落之间用换行分隔；标注/TTS/进度都用这个坐标系）。
  final String text;

  /// Visual text and paragraph arrays use a separate image-aware coordinate.
  final String layoutText;

  List<int>? _layoutToText;
  List<int>? _textToLayout;

  void _ensureOffsetMaps() {
    if (_layoutToText != null || layoutText == text) return;
    final forward = List<int>.filled(layoutText.length + 1, text.length);
    final reverse = List<int>.filled(text.length + 1, layoutText.length);
    var j = 0;
    bool white(String c) => c.trim().isEmpty;
    for (var i = 0; i < layoutText.length; i++) {
      final c = layoutText[i];
      while (j < text.length && text[j] != c &&
          c != kImagePlaceholder && !white(c) && white(text[j])) {
        reverse[j++] = i;
      }
      forward[i] = j;
      reverse[j] = i;
      if (j < text.length && c == text[j]) j++;
    }
    forward[layoutText.length] = text.length;
    reverse[text.length] = layoutText.length;
    _layoutToText = forward;
    _textToLayout = reverse;
  }

  int textOffsetOfLayout(int offset) {
    _ensureOffsetMaps();
    return _layoutToText == null ? offset.clamp(0, text.length)
        : _layoutToText![offset.clamp(0, layoutText.length)];
  }

  int layoutOffsetOfText(int offset) {
    _ensureOffsetMaps();
    return _textToLayout == null ? offset.clamp(0, layoutText.length)
        : _textToLayout![offset.clamp(0, text.length)];
  }

  /// 段落起点（相对 [text]，升序）。
  final List<int> paragraphStarts;

  /// 段落标题级别（0 = 正文，1..6 = 标题）。
  final List<int> paragraphLevels;

  /// 段落是否原书居中。
  final List<bool> paragraphCentered;

  /// 原书段落样式表（精排用）。
  final List<EpubBlockStyle> paragraphStyles;

  /// 每段在 [paragraphStyles] 里的下标（-1 = 没有）。
  final List<int> paragraphStyleIds;

  /// 图片占位符在 [text] 里的偏移（升序；与 [imageRefs] 平行）。
  final List<int> imageOffsets;

  /// 图片引用（与 [imageOffsets] 平行）。
  final List<EpubImageRef> imageRefs;
  final List<EpubFootnote> footnotes;

  /// 漫画章（CBZ 整章都是整页图片）：不依赖「精排」开关就按引用预留
  /// 图片行，阅读页据此隐藏 TTS / 标注入口。
  final bool comic;

  List<ChapterImageRef>? _images;

  /// 图片落点（偏移 + 引用，按偏移升序；解析时已配对，直接平行取）。
  List<ChapterImageRef> get images => _images ??= [
    for (
      var i = 0;
      i < imageOffsets.length && i < imageRefs.length;
      i++
    )
      ChapterImageRef(offset: imageOffsets[i], ref: imageRefs[i]),
  ];

  List<NativeParagraph>? _paragraphs;

  /// 分段结构（按需生成；只在当前章排版时用到）。
  List<NativeParagraph> get paragraphs => _paragraphs ??= () {
    final out = <NativeParagraph>[];
    for (var i = 0; i < paragraphStarts.length; i++) {
      final start = paragraphStarts[i];
      final end = i + 1 < paragraphStarts.length
          ? paragraphStarts[i + 1] - 1
          : layoutText.length;
      if (start >= end) continue;
      out.add(
        NativeParagraph(
          text: layoutText.substring(start, end),
          start: start,
          level: i < paragraphLevels.length ? paragraphLevels[i] : 0,
          centered: i < paragraphCentered.length ? paragraphCentered[i] : false,
          style: _styleAt(i),
        ),
      );
    }
    return out;
  }();

  EpubBlockStyle? _styleAt(int index) {
    if (index >= paragraphStyleIds.length) return null;
    final id = paragraphStyleIds[index];
    if (id < 0 || id >= paragraphStyles.length) return null;
    return paragraphStyles[id];
  }
}

/// 章节缓存的键：只认「书源文件」，不认会变化的书籍元数据。
///
/// 直接用 `Book` 当 family key 时，`touchOpened` 改 `lastOpenedAt` 会让
/// 每次打开都变成新 key、重新解析一遍（首次慢、第二次也不该重来）。
/// 同一本书（id/路径/内容哈希/大小/格式不变）始终命中同一份解析结果。
@immutable
class NativeChaptersKey {
  const NativeChaptersKey({
    required this.id,
    required this.path,
    required this.sha256,
    required this.size,
    required this.format,
    required this.title,
  });

  factory NativeChaptersKey.of(Book book) => NativeChaptersKey(
    id: book.id,
    path: book.filePath,
    sha256: book.fileSha256,
    size: book.fileSize,
    format: book.format,
    title: book.title,
  );

  final String id;
  final String path;
  final String sha256;
  final int size;
  final BookFormat format;
  final String title;

  @override
  bool operator ==(Object other) =>
      other is NativeChaptersKey &&
      other.id == id &&
      other.path == path &&
      other.sha256 == sha256 &&
      other.size == size &&
      other.format == format;

  @override
  int get hashCode => Object.hash(id, path, sha256, size, format);
}

/// 单次解析上限：大书（几十 MB）在手机上解析可达数十秒，超时给重试入口，
/// 而不是让「正在打开…」无限转。
const Duration _kNativeParseTimeout = Duration(seconds: 60);

/// 按书源提供章节文本（同一文件只解析一次，之后走缓存）。
final nativeChaptersProvider =
    FutureProvider.family<List<NativeChapter>, NativeChaptersKey>((
      ref,
      key,
    ) async {
      final file = File(key.path);
      if (!await file.exists()) {
        throw StateError('书籍文件不存在');
      }
      final bytes = await file.readAsBytes();
      if (key.format == BookFormat.pdf) {
        throw StateError('暂不支持 PDF 阅读');
      }
      if (key.format == BookFormat.cbz) {
        final cbz = await CbzArchive.open(key.path);
        if (cbz == null) throw StateError('无法读取 CBZ 压缩包');
        final pages = cbz.imagePages();
        if (pages.isEmpty) throw StateError('压缩包里没有图片');
        cbz.close();
        return [buildComicChapters(pages: pages, title: key.title)];
      }
      if (key.format != BookFormat.epub) {
        final plain = await splitPlainTextInIsolate(
          bytes,
          title: key.title,
          markdown: key.format == BookFormat.md,
        ).timeout(_kNativeParseTimeout);
        return [
          for (final c in plain)
            NativeChapter.fromCompact(
              idx: c.idx,
              title: c.title,
              href: c.href,
              text: c.text,
              paragraphStarts: c.paragraphStarts,
              paragraphLevels: c.paragraphLevels,
              paragraphCentered: c.paragraphCentered,
            ),
        ];
      }
      final parsed = await parseEpubInIsolate(
        bytes,
        key.title,
      ).timeout(_kNativeParseTimeout);
      final out = <NativeChapter>[];
      for (final c in parsed.chapters) {
        final chapter = NativeChapter.fromCompact(
          idx: out.length,
          tocIndex: c.idx,
          title: c.title.isEmpty ? '第 ${out.length + 1} 章' : c.title,
          href: c.href,
          text: c.layoutText.isEmpty ? c.bodyText : c.layoutText,
          plainText: c.bodyText,
          paragraphStarts: c.paragraphStarts,
          paragraphLevels: c.paragraphLevels,
          paragraphCentered: c.paragraphCentered,
          paragraphStyles: c.paragraphStyles,
          paragraphStyleIds: c.paragraphStyleIds,
          imageOffsets: c.imageOffsets,
          imageRefs: c.imageRefs,
          footnotes: c.footnotes,
        );
        if (chapter.layoutText.trim().isEmpty) continue; // 跳过空占位章节
        out.add(chapter);
      }
      return out;
    });

/// 目录可包含空章节，且同一个 XHTML 可能对应多个标题。
/// 优先按原目录序号和路径匹配，旧版目录与解析结果不一致时回退到路径。
NativeChapter? nativeChapterForToc(
  List<NativeChapter> chapters,
  BookChapter entry,
) {
  NativeChapter? firstMatch;
  for (final chapter in chapters) {
    if (chapter.href != entry.href) continue;
    if (chapter.tocIndex == entry.idx) return chapter;
    firstMatch ??= chapter;
  }
  return firstMatch;
}

/// CBZ 漫画章：每张图片页折成一个占位段（满宽图片行），整本单章。
///
/// 占位符保留在纯文本坐标里（plainText = layoutText），所以进度偏移
/// 每页推进 2 字符、书签可落在某一页上；段落全部居中（跳过首行缩进）。
/// 段落 style 为 null：漫画不参与精排的原书样式。
NativeChapter buildComicChapters({
  required List<String> pages,
  required String title,
}) {
  final buffer = StringBuffer();
  final starts = <int>[];
  final refs = <EpubImageRef>[];
  for (final src in pages) {
    if (buffer.isNotEmpty) buffer.write('\n');
    starts.add(buffer.length);
    buffer.write(kImagePlaceholder);
    refs.add(EpubImageRef(src: src, widthPct: 1.0));
  }
  return NativeChapter.fromCompact(
    idx: 0,
    title: title,
    href: 'cbz://pages',
    text: buffer.toString(),
    plainText: buffer.toString(),
    paragraphStarts: starts,
    paragraphLevels: List<int>.filled(pages.length, 0),
    paragraphCentered: List<bool>.filled(pages.length, true),
    imageOffsets: starts,
    imageRefs: refs,
    comic: true,
  );
}

/// 是否是前置页（扉页/版权/书名页/目录等）。
bool isFrontMatterTitle(String title) {
  final t = title.toLowerCase().replaceAll(' ', '');
  const keys = [
    '扉页',
    '版权',
    '书名页',
    '封面',
    '目录',
    '插图',
    'cover',
    'copyright',
    'titlepage',
  ];
  return keys.any(t.contains);
}

/// 新书打开时的起始章：跳过前置页与占位页，落在有正文的章节。
///
/// 很多 EPUB 的第 1 章是「扉页」「版权页」甚至只有「未知」两个字；直接
/// 打开会像"没有内容"。这里跳过标题像前置页的章节，并跳过正文过短
/// （<40 字）的占位章；整本都短（诗集）时退回第一个非前置页。
int firstReadableChapterIndex(List<NativeChapter> chapters) {
  int? firstNonFront;
  for (var i = 0; i < chapters.length; i++) {
    final c = chapters[i];
    if (_looksLikeFrontMatter(c, i)) continue;
    firstNonFront ??= i;
    if (c.text.length >= 40) return i;
  }
  return firstNonFront ?? 0;
}

/// 前置页判定：标题像前置页，或**前几章的正文开头**是版权/目录等标记。
///
/// 有的书章标题是「第 1 章」而不是「版权信息」，但正文开头就是版权页
/// （实测《大学问》第 1 章 4 万字全是版权/CIP）；只按标题判断会漏掉。
bool _looksLikeFrontMatter(NativeChapter c, int index) {
  // 长章节不能整章跳过：单文件 EPUB 里「版权信息」那一章往往把前几章
  // 正文也塞在同一个文件里，跳掉会丢内容。
  if (c.text.length > 5000) return false;
  if (isFrontMatterTitle(c.title)) return true;
  if (index > 2) return false;
  final head = c.text.trimLeft();
  final probe = head.length > 80 ? head.substring(0, 80) : head;
  const markers = ['版权信息', '图书在版编目', 'CIP', 'ISBN', '目录', '扉页', '书名页'];
  return markers.any(probe.contains);
}

/// 阅读进度恢复：优先匹配章节索引与文件路径，处理一个文件包含多章的 EPUB。
int nativeInitialChapterIndex(List<NativeChapter> chapters, Locator? locator) {
  if (chapters.isEmpty) return 0;
  if (locator != null) {
    final matched = nativeChapterForLocator(chapters, locator);
    if (matched != null) return chapters.indexOf(matched);
    final index = locator.chapterIndex;
    if (index != null) return index.clamp(0, chapters.length - 1);
  }
  return firstReadableChapterIndex(chapters);
}

/// 标注 / 书签的 locator → 原生章。
///
/// 先看章索引：calibre 这类「一份 XHTML 拆多章」的书，多个 [NativeChapter]
/// 共用同一个 href，只按 href 找会永远落在该文件的第一章——新划线于是画到
/// 别的章、看起来「划线后没有标注色块」（v2.13.2 修）。索引与 href 对得上
/// 才用索引；旧数据（索引是重切章节前的）退回按 href 找第一章，再退索引。
NativeChapter? nativeChapterForLocator(
  List<NativeChapter> chapters,
  Locator loc,
) {
  final idx = loc.chapterIndex;
  final href = loc.href;
  final indexValid = idx != null && idx >= 0 && idx < chapters.length;
  if (indexValid && (href == null || chapters[idx].href == href)) {
    return chapters[idx];
  }
  if (href != null) {
    for (final c in chapters) {
      if (c.href == href) return c;
    }
  }
  return indexValid ? chapters[idx] : null;
}
