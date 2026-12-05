/// EPUB 正文里的图片引用（精排图片排版用）。
///
/// 解析 XHTML 时把 `<img>` 折算成一个占位符字符（[kImagePlaceholder]）
/// 写进正文文本，同时记下这份引用；排版时按占位符位置预留图片行，
/// 渲染时在占位行上把真实图片画出来。
library;

/// 图片占位符：OBJECT REPLACEMENT CHARACTER（U+FFFC）。
///
/// 不是空白字符，不会被 [-collapseWhitespace] 收敛掉；检索/TTS/进度
/// 坐标系都把它当普通字符对待（无字形、无读音）。
const String kImagePlaceholder = '\uFFFC';

/// 一张正文图片的引用。
class EpubImageRef {
  const EpubImageRef({required this.src, this.widthPx, this.heightPx, this.widthPct});

  /// 图片在 zip 内的路径（相对 XHTML 文档解析后的绝对路径）。
  ///
  /// 外链（http/https）与无法解析的引用不会生成引用对象。
  final String src;

  /// 原书声明的显示宽度（px；width 属性 / CSS width）。
  final double? widthPx;

  /// 原书声明的显示宽度占版心宽度的比例（CSS `width: 100%` → 1.0）。
  final double? widthPct;

  /// 原书声明的显示高度（px）。
  final double? heightPx;

  @override
  bool operator ==(Object other) =>
      other is EpubImageRef &&
      other.src == src &&
      other.widthPx == widthPx &&
      other.widthPct == widthPct &&
      other.heightPx == heightPx;

  @override
  int get hashCode => Object.hash(src, widthPx, widthPct, heightPx);

  @override
  String toString() =>
      'EpubImageRef($src, w: $widthPx, pct: $widthPct, h: $heightPx)';
}

/// 一张图在章正文里的落点（章节坐标系）。
class ChapterImageRef {
  const ChapterImageRef({required this.offset, required this.ref});

  /// 占位符在章正文（`NativeChapter.text`）里的字符偏移。
  final int offset;

  /// 图片引用。
  final EpubImageRef ref;
}

/// 把「含占位符的正文文本」与「按出现顺序排列的引用」配对。
///
/// 占位符经过空白收敛、扫描行合并、标签残片清洗后位置可能整体平移，
/// 但字符本身始终保留，所以最后统一扫一遍文本、按出现顺序配对最稳。
/// 占位符数量与引用数量不一致时（清洗吃掉了占位符等边缘情况），按
/// 能配上的部分输出，不抛错。
List<ChapterImageRef> pairImageRefs(String text, List<EpubImageRef> refs) {
  if (refs.isEmpty || text.isEmpty) return const <ChapterImageRef>[];
  final out = <ChapterImageRef>[];
  var pos = 0;
  for (final ref in refs) {
    final at = text.indexOf(kImagePlaceholder, pos);
    if (at < 0) break;
    out.add(ChapterImageRef(offset: at, ref: ref));
    pos = at + 1;
  }
  return out;
}

/// Image placeholders belong only to layout, never to saved locators or FTS.
String textWithoutImages(String layoutText) => layoutText
    .split('\n')
    .map((line) => line.replaceAll(kImagePlaceholder, '')
        .replaceAll(RegExp(r'\s+'), ' ').trim())
    .where((line) => line.isNotEmpty)
    .join('\n');
