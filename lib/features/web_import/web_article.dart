/// 网页正文抽取（简化版 readability）：HTML → 标题 / 作者 / 内容块序列。
///
/// 打分策略与 Arc90 readability 同源：给每个 `<p>` 的父 / 祖父容器加分，
/// 选总分最高的容器作为正文根，再按文档顺序收集段落、标题与图片。
/// 这是启发式算法：导航、评论、侧栏等噪音靠「先删再选」压低权重，
/// 不追求对每个站点都完美，抽不出来时调用方保留回退（整页文本）。
library;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// 网页里的一张图（绝对 URL）。
class WebImage {
  const WebImage({required this.url, this.alt = ''});

  /// 绝对 URL（http/https）。
  final String url;

  /// alt 文本（可空）。
  final String alt;
}

/// 正文块：段落 / 标题 / 图片。
class WebBlock {
  const WebBlock.text(String text) : this._('text', text, 0, null);

  const WebBlock.heading(String text, int level)
    : this._('heading', text, level, null);

  const WebBlock.image(WebImage image) : this._('image', '', 0, image);

  const WebBlock._(this.type, this.text, this.level, this.image);

  /// `text` / `heading` / `image`。
  final String type;
  final String text;
  final int level;
  final WebImage? image;

  bool get isImage => type == 'image';
  bool get isHeading => type == 'heading';
}

/// 抽取结果。
class WebArticle {
  const WebArticle({
    required this.title,
    required this.sourceUrl,
    this.author,
    this.blocks = const [],
  });

  /// 标题（og:title / <title> / 首个 h1）。
  final String title;

  /// 作者（meta author，可空）。
  final String? author;

  /// 来源页 URL。
  final String sourceUrl;

  /// 正文块。
  final List<WebBlock> blocks;

  /// 正文总字数（不含图片）。
  int get textLength => blocks.fold<int>(
    0,
    (sum, b) => sum + (b.isImage ? 0 : b.text.length),
  );

  /// 文中全部图片（按出现顺序去重）。
  List<WebImage> get images {
    final out = <WebImage>[];
    final seen = <String>{};
    for (final b in blocks) {
      final img = b.image;
      if (img == null) continue;
      if (!seen.add(img.url)) continue;
      out.add(img);
    }
    return out;
  }
}

/// 噪音容器的 class/id 关键词（命中即整棵删掉）。
final RegExp _noisePattern = RegExp(
  r'ad[s]?[-_]|advert|banner|promo|sponsor|comment|sidebar|share|social|'
  r'menu|nav|footer|header|breadcrumb|pagination|pager|related|recommend|'
  r'login|signup|subscribe|paywall|cookie|toolbar|widget|meta\b',
  caseSensitive: false,
);

/// 从 HTML 字符串抽取正文。
WebArticle extractWebArticle(String html, Uri sourceUri) {
  final document = html_parser.parse(html);
  final root = document.documentElement;
  final title = _pickTitle(document, root);
  final author = _pickMeta(root, ['author']);
  if (root == null) {
    return WebArticle(title: title, sourceUrl: sourceUri.toString());
  }

  // 1) 噪音清理：脚本样式与显然不是正文的容器。
  for (final tag in const [
    'script',
    'style',
    'noscript',
    'iframe',
    'svg',
    'form',
    'button',
    'nav',
    'aside',
    'footer',
    'video',
    'audio',
    'object',
    'embed',
    'input',
    'select',
    'textarea',
    'label',
  ]) {
    root.querySelectorAll(tag).forEach((el) => el.remove());
  }
  for (final el in root.querySelectorAll('[class],[id]')) {
    final key =
        '${el.className} ${el.id}'.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (key.isEmpty) continue;
    if (_noisePattern.hasMatch(key)) el.remove();
  }

  final body = document.body ?? root;

  // 2) 给候选容器打分：每个 <p> 的文本长度给父级 +1/3 权、祖父 +1/3。
  final scores = <dom.Element, double>{};
  void bump(dom.Element? e, double v) {
    if (e == null) return;
    scores[e] = (scores[e] ?? 0) + v;
  }

  for (final p in body.querySelectorAll('p')) {
    final text = _collapse(p.text);
    if (text.length < 20) continue;
    final weight = (text.length / 100).clamp(1.0, 3.0).toDouble();
    bump(p.parent, weight);
    bump(p.parent?.parent, weight / 2);
  }

  // 3) 选正文根：<article> 打 1.5 倍系数；分数并列时取 DOM 靠前的。
  dom.Element? best;
  var bestScore = 0.0;
  for (final entry in scores.entries) {
    final name = (entry.key.localName ?? '').toLowerCase();
    var score = entry.value;
    if (name == 'article' || name == 'main') score *= 1.5;
    if (score > bestScore) {
      best = entry.key;
      bestScore = score;
    }
  }
  final container = best ?? body;

  // 4) 按文档顺序收集内容块。
  final blocks = <WebBlock>[];
  void walk(dom.Element element) {
    for (final child in element.children) {
      final name = (child.localName ?? '').toLowerCase();
      if (name == 'p' ||
          name == 'blockquote' ||
          name == 'dd' ||
          name == 'dt') {
        final img = _firstImage(child, sourceUri);
        final text = _collapse(child.text);
        if (img != null && text.isEmpty) {
          blocks.add(WebBlock.image(img));
        } else if (text.isNotEmpty) {
          blocks.add(WebBlock.text(text));
        }
        continue;
      }
      final headingLevel = _headingLevel(name);
      if (headingLevel > 0) {
        final text = _collapse(child.text);
        if (text.isNotEmpty) blocks.add(WebBlock.heading(text, headingLevel));
        continue;
      }
      if (name == 'ul' || name == 'ol') {
        for (final li in child.children) {
          final text = _collapse(li.text);
          if (text.isNotEmpty) blocks.add(WebBlock.text('· $text'));
        }
        continue;
      }
      if (name == 'img') {
        final img = _imageOf(child, sourceUri);
        if (img != null) blocks.add(WebBlock.image(img));
        continue;
      }
      if (name == 'br' || name == 'hr') continue;
      walk(child);
    }
  }

  walk(container);
  if (blocks.isEmpty) {
    // 回退：整页按 <p> 收一遍（宁多勿空）。
    for (final p in body.querySelectorAll('p')) {
      final text = _collapse(p.text);
      if (text.length >= 2) blocks.add(WebBlock.text(text));
    }
  }
  return WebArticle(
    title: title,
    author: author,
    sourceUrl: sourceUri.toString(),
    blocks: blocks,
  );
}

/// 标题：og:title → <title>（去掉站点后缀）→ 首个 h1 → 「未命名文章」。
String _pickTitle(dom.Document document, dom.Element? root) {
  final og = _pickMeta(root, ['og:title', 'twitter:title']);
  if (og != null && og.isNotEmpty) return og;
  final titleTag = document.head?.querySelector('title')?.text.trim() ?? '';
  if (titleTag.isNotEmpty) {
    // 常见「文章标题 - 站点名」形态：按分隔符去掉最后一段（只去掉一次）。
    final m = RegExp(r'^(.+?)\s*[-–—|·]\s*[^-–—|·]+$').firstMatch(titleTag);
    if (m != null && m.group(1)!.trim().length >= 4) return m.group(1)!.trim();
    return titleTag;
  }
  final h1 = document.body?.querySelector('h1')?.text.trim() ?? '';
  return h1.isNotEmpty ? h1 : '未命名文章';
}

String? _pickMeta(dom.Element? root, List<String> keys) {
  if (root == null) return null;
  for (final key in keys) {
    for (final meta in root.querySelectorAll('meta')) {
      final name =
          meta.attributes['property'] ??
          meta.attributes['name'] ??
          meta.attributes['itemprop'] ??
          '';
      if (name.toLowerCase() == key.toLowerCase()) {
        final content = (meta.attributes['content'] ?? '').trim();
        if (content.isNotEmpty) return content;
      }
    }
  }
  return null;
}

int _headingLevel(String name) =>
    name.length == 2 && name.startsWith('h') && _digitOf(name[1]) != null
    ? _digitOf(name[1])!
    : 0;

int? _digitOf(String c) {
  final v = c.codeUnitAt(0) - 0x30;
  return v >= 1 && v <= 6 ? v : null;
}

String _collapse(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

WebImage? _firstImage(dom.Element element, Uri base) {
  for (final img in element.querySelectorAll('img')) {
    final image = _imageOf(img, base);
    if (image != null) return image;
  }
  return null;
}

WebImage? _imageOf(dom.Element img, Uri base) {
  final raw =
      img.attributes['src'] ??
      img.attributes['data-src'] ??
      img.attributes['data-original'] ??
      '';
  if (raw.isEmpty || raw.startsWith('data:')) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  final resolved = base.resolveUri(uri);
  if (resolved.scheme != 'http' && resolved.scheme != 'https') return null;
  // 太小的图标（文件名带 icon / logo / avatar）不要。
  final path = resolved.path.toLowerCase();
  if (path.contains('icon') || path.contains('logo') || path.contains('avatar')) {
    return null;
  }
  return WebImage(url: resolved.toString(), alt: (img.attributes['alt'] ?? '').trim());
}
