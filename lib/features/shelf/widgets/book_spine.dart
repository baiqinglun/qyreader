import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../app/transitions/book_open_transition.dart';
import '../../../core/widgets/pressable_scale.dart';
import '../../../domain/entities/book.dart';

/// 最近在读与全书架共用的包封书脊。
class BookSpine extends StatelessWidget {
  const BookSpine({
    required this.book,
    required this.onTap,
    required this.onLongPress,
    this.recent = false,
    this.showTitle = true,
    this.selected,
    super.key,
  });

  final Book book;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final bool recent;
  final bool showTitle;
  final bool? selected;

  static String _title(String raw) => raw.trim().isEmpty ? '无题' : raw.trim();

  /// 按全书字数估算厚度，尚未解析的书沿用书名决定的稳定宽度。
  static double widthFor(Book book, {bool recent = false}) {
    final band = switch (book.wordCount) {
      <= 0 => _title(book.title).hashCode.abs() % (recent ? 3 : 4),
      < 100000 => 0,
      < 210000 => 1,
      < 400000 => 2,
      _ => 3,
    };
    return recent ? 24.0 + math.min(band, 2) * 4 : 22.0 + band * 4;
  }

  // 书头最大横移 166 × sin(.007) ≈ 1.16dp，向内倾斜的两本书仍留有缝隙。
  static const _angles = [0.0, -.007, .003, 0.0, -.004, .007, 0.0];

  static const _palette = [
    Color(0xFF823D3C), // 朱砂
    Color(0xFF273F57), // 藏蓝
    Color(0xFFE6D8B9), // 亚麻
    Color(0xFF46503F), // 苔绿
    Color(0xFF93462D), // 陶土
    Color(0xFF285B5A), // 黛青
    Color(0xFFDDB675), // 麦黄
    Color(0xFF34373E), // 墨灰
    Color(0xFFD8DAD1), // 素纸
    Color(0xFF37596F), // 靛青
    Color(0xFF335447), // 松绿
    Color(0xFF693732), // 栗棕
    Color(0xFFB8CFCA), // 青瓷
    Color(0xFF634355), // 藕紫
  ];

  static final _whitespaceRe = RegExp(r'\s+');

  static const _radius = BorderRadius.vertical(
    top: Radius.elliptical(2.2, 1.6),
    bottom: Radius.circular(.9),
  );

  @override
  Widget build(BuildContext context) {
    final title = _title(book.title);
    final seed = title.hashCode.abs();
    final base = _palette[seed % _palette.length];
    final light = base.computeLuminance() > .4;
    final ink = light ? const Color(0xFF302A23) : const Color(0xFFFFF2D5);
    final height = recent
        ? 122.0 + ((seed ~/ 3) % 3) * 8
        : 142.0 + ((seed ~/ 3) % 4) * 8;
    final width = widthFor(book, recent: recent);
    final angle = recent ? 0.0 : _angles[(seed ~/ 5) % _angles.length];
    final gradient = LinearGradient(
      colors: [base, Color.lerp(base, Colors.black, .09)!],
    );
    final path = book.coverPath;
    final hasCover = path != null && path.isNotEmpty;
    final scheme = Theme.of(context).colorScheme;
    final titleTop = selected == null ? 14.0 : 24.0;
    const titleBottom = 22.0;

    Widget content = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: _radius,
        gradient: gradient,
        boxShadow: const [
          BoxShadow(
            color: Color(0x52160E07),
            blurRadius: 2.0,
            offset: Offset(1.0, .8),
          ),
        ],
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 靠近装订边取样，避开封面中央的大字。解码失败时露出下层书布。
          if (hasCover)
            ClipRRect(
              borderRadius: _radius,
              clipBehavior: Clip.hardEdge,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.file(
                    File(path),
                    fit: BoxFit.cover,
                    alignment: const Alignment(-.85, 0),
                    cacheHeight: 360,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                  if (showTitle)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            base.withAlpha(30),
                            base.withAlpha(215),
                            base.withAlpha(215),
                            base.withAlpha(30),
                          ],
                          stops: const [0, .13, .84, 1],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          CustomPaint(
            painter: _BindingPainter(
              light: light,
              trim: showTitle ? (seed ~/ 17) % 3 : null,
            ),
          ),
          if (showTitle)
            Padding(
              padding: EdgeInsets.fromLTRB(3, titleTop, 3, titleBottom),
              child: SpineTitle(
                title,
                color: ink,
                maxHeight: height - titleTop - titleBottom,
              ),
            ),
          if (selected != null)
            Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: CircleAvatar(
                  radius: 9,
                  backgroundColor: selected!
                      ? scheme.primary
                      : scheme.surface,
                  child: Icon(
                    selected! ? Icons.check : Icons.circle_outlined,
                    size: 14,
                    color: selected! ? scheme.onPrimary : scheme.onSurface,
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    content = PressableScale(
      onTap: onTap,
      onLongPress: onLongPress,
      child: ExcludeSemantics(child: content),
    );

    if (angle != 0.0) {
      content = Transform.rotate(
        angle: angle,
        alignment: Alignment.bottomCenter,
        child: content,
      );
    }

    return BookCoverRectProbe(
      kind: recent ? BookLaunchKind.spine : BookLaunchKind.shelfSpine,
      bookId: book.id,
      gradient: gradient,
      child: Semantics(
        button: true,
        selected: selected,
        label: title,
        child: content,
      ),
    );
  }
}

/// 书布和包边共用同一光源，压在封面图上方、书名下方。
///
/// 静态纤维纹理 + 圆弧明暗 + 首尾压边按 `(width, height, light)` 缓存为
/// 2x 离屏纹理图，滚动时每本只做一次 `drawImageRect`，避免逐帧重绘数百条细线。
class _BindingPainter extends CustomPainter {
  const _BindingPainter({required this.light, required this.trim});

  final bool light;
  final int? trim;

  // 一次生成最大书脊范围内的经纬丝，所有尺寸共用，超出部分在烘焙纹理时裁掉。
  static final _fibres = _makeFibres();

  static Float32List _makeFibres() {
    final random = math.Random(17);
    final points = <double>[];
    for (double x = .3; x < 34; x += .55 + random.nextDouble() * .42) {
      points.addAll([x, 0, x, 166]);
    }
    for (double y = .3; y < 166; y += .6 + random.nextDouble() * .55) {
      points.addAll([0, y, 34, y]);
    }
    return Float32List.fromList(points);
  }

  static const _curve = LinearGradient(
    colors: [
      Color(0x830E0805),
      Color(0x38FFF4DF),
      Color(0x350C0600),
      Color(0x35FFF9ED),
      Color(0x00FFF9ED),
      Color(0x00000000),
      Color(0x420E0805),
      Color(0x710E0805),
      Color(0x16FFF5DE),
      Color(0x790E0805),
    ],
    stops: [0, .04, .075, .15, .38, .62, .88, .93, .96, 1],
  );
  static const _ends = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      Color(0x590E0805),
      Color(0x55FFF4DE),
      Color(0x00000000),
      Color(0x00000000),
      Color(0x250E0805),
      Color(0xA60E0805),
    ],
    stops: [0, .007, .027, .93, .984, 1],
  );

  static const double _textureScale = 2.0;
  static final Map<int, ui.Image> _textureCache = <int, ui.Image>{};

  static ui.Image _textureFor(Size size, bool light) {
    final w = size.width.round().clamp(1, 200);
    final h = size.height.round().clamp(1, 400);
    final key = (w << 12) | (h << 1) | (light ? 1 : 0);
    final cached = _textureCache[key];
    if (cached != null) return cached;

    final pw = (w * _textureScale).round();
    final ph = (h * _textureScale).round();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(_textureScale);
    final rect = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    final rrect = BookSpine._radius.toRRect(rect);
    canvas.clipRRect(rrect);

    final paint = Paint()
      ..color = light ? const Color(0x0E0F0800) : const Color(0x10FFF5DC)
      ..strokeWidth = .25;
    canvas.drawRawPoints(ui.PointMode.lines, _fibres, paint);
    paint.color = Colors.white;
    canvas.drawRect(rect, paint..shader = _curve.createShader(rect));
    canvas.drawRect(rect, paint..shader = _ends.createShader(rect));

    final picture = recorder.endRecording();
    final image = picture.toImageSync(pw, ph);
    picture.dispose();
    if (_textureCache.length < 64) {
      _textureCache[key] = image;
    }
    return image;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final texture = _textureFor(size, light);
    final src = Rect.fromLTWH(
      0,
      0,
      texture.width.toDouble(),
      texture.height.toDouble(),
    );
    final paint = Paint()..filterQuality = FilterQuality.low;
    canvas.drawImageRect(texture, src, rect, paint);

    // 素装、烫印菱花、双线三种装帧。隐藏书名时只保留材质。
    if (trim == null || trim == 0) return;
    paint
      ..color = light ? const Color(0xBD623D1C) : const Color(0xDBEFC98A)
      ..strokeWidth = .55;
    final cx = size.width / 2;
    final y = size.height - 12;
    if (trim == 1) {
      canvas.drawPath(
        Path()
          ..moveTo(cx, y - 3.4)
          ..lineTo(cx + 2.2, y)
          ..lineTo(cx, y + 3.4)
          ..lineTo(cx - 2.2, y)
          ..close(),
        paint,
      );
      canvas.drawCircle(Offset(cx - 4.5, y), .7, paint);
      canvas.drawCircle(Offset(cx + 4.5, y), .7, paint);
    } else {
      for (final dy in [8.0, y, y + 2]) {
        canvas.drawLine(Offset(3, dy), Offset(size.width - 3, dy), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_BindingPainter oldDelegate) =>
      oldDelegate.light != light || oldDelegate.trim != trim;
}

/// 中文按字素竖排，西文整行旋转。单个段落限制长标题的布局成本。
class SpineTitle extends StatelessWidget {
  const SpineTitle(
    this.title, {
    this.color = Colors.white,
    this.maxHeight,
    super.key,
  });
  final Color color;
  final String title;

  /// 已知可用高度时直接排字，跳过 [LayoutBuilder] 开销。
  final double? maxHeight;

  @override
  Widget build(BuildContext context) {
    final darkInk = color.computeLuminance() < .4;
    final style = TextStyle(
      fontSize: 11.5,
      height: 1.22,
      fontWeight: FontWeight.w500,
      letterSpacing: .3,
      color: color,
      shadows: [
        Shadow(
          color: darkInk ? const Color(0x80FFFFFF) : const Color(0x99000000),
          offset: Offset(0, darkInk ? .45 : -.45),
        ),
      ],
    );
    final text = title.characters
        .take(65)
        .join()
        .replaceAll(BookSpine._whitespaceRe, ' ');
    if (!_cjkPattern.hasMatch(text)) {
      return Center(
        child: RotatedBox(
          quarterTurns: 1,
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
      );
    }

    final fontSize = MediaQuery.textScalerOf(context).scale(11.5);
    final graphemes = text.characters;

    Widget layoutFor(double height) {
      final count = graphemes.length;
      // 长标题先收紧行距，仍放不下才截断。短标题仅在空间充足时疏排。
      final spacing =
          (height / (fontSize * math.max(count, 1))).clamp(
            1.1,
            count <= 4 ? 1.55 : 1.22,
          );
      // 差一点能排下完整书名时，由下方 FittedBox 缩小约一成。
      final limit = (height / fontSize).floor().clamp(2, 40);
      final chars = graphemes.take(limit + 1).toList();
      if (chars.length > limit) {
        chars.replaceRange(limit - 1, chars.length, ['…']);
      }
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          chars.join('\n'),
          textAlign: TextAlign.center,
          style: style.copyWith(height: spacing),
        ),
      );
    }

    final knownHeight = maxHeight;
    if (knownHeight != null) {
      return Center(child: layoutFor(knownHeight));
    }
    return LayoutBuilder(
      builder: (context, constraints) => layoutFor(constraints.maxHeight),
    );
  }
}

final RegExp _cjkPattern = RegExp(
  r'[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\u3040-\u30FF\uAC00-\uD7AF]',
);
