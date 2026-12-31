import 'dart:io';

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

  /// 最近在读书脊宽度（24 / 28 / 32 三档，修长自然）。
  static double widthFor(String title) =>
      24.0 + (_title(title).hashCode.abs() % 3) * 4;

  /// 全书架书脊宽度（22 / 26 / 30 / 34 四档，模拟真实书本厚薄）。
  static double shelfWidthFor(String title) =>
      22.0 + (_title(title).hashCode.abs() % 4) * 4;

  /// 自然微倾斜角度（弧度，以书脚为轴心，确定性不抖动）。
  static const List<double> _angles = [
    0.0,
    -0.036,
    0.022,
    0.0,
    -0.020,
    0.042,
    -0.046,
    0.0,
    0.028,
    -0.014,
  ];

  static double _angleFor(int seed) => _angles[(seed ~/ 5) % _angles.length];

  /// 书脊配色：柔和低饱和书布色系，明暗和谐、白字清晰。
  static const List<Color> _palette = [
    Color(0xFF7D3B46), // 暗玫
    Color(0xFF334C6B), // 暮蓝
    Color(0xFF3E6351), // 松绿
    Color(0xFF5E4B72), // 烟紫
    Color(0xFF7D6547), // 胡桃
    Color(0xFF366C66), // 黛青
    Color(0xFF915B3C), // 陶土
    Color(0xFF4C515C), // 岩灰
    Color(0xFF6E435A), // 藕紫
    Color(0xFF3D5E70), // 雾蓝
    Color(0xFF576645), // 苔绿
    Color(0xFF6D453B), // 栗棕
    Color(0xFF48546B), // 靛灰
    Color(0xFF83583B), // 琥珀
  ];

  @override
  Widget build(BuildContext context) {
    final title = _title(book.title);
    final seed = title.hashCode.abs();
    final base = _palette[seed % _palette.length];
    final height = recent
        ? 122.0 + ((seed ~/ 3) % 3) * 8
        : 142.0 + ((seed ~/ 3) % 4) * 8;
    final width = recent ? widthFor(title) : shelfWidthFor(title);
    final angle = recent ? 0.0 : _angleFor(seed);
    final gradient = LinearGradient(
      colors: [
        Color.lerp(base, Colors.black, .20)!,
        base,
        Color.lerp(base, Colors.white, .08)!,
        Color.lerp(base, Colors.black, .16)!,
      ],
      stops: const [0, .18, .55, 1],
    );
    final path = book.coverPath;
    final hasCover = path != null && path.isNotEmpty;
    final scheme = Theme.of(context).colorScheme;
    const radius = BorderRadius.vertical(
      top: Radius.circular(4),
      bottom: Radius.circular(1),
    );
    return BookCoverRectProbe(
      kind: recent ? BookLaunchKind.spine : BookLaunchKind.shelfSpine,
      bookId: book.id,
      gradient: gradient,
      child: Semantics(
        button: true,
        selected: selected,
        label: title,
        child: Transform.rotate(
          angle: angle,
          alignment: Alignment.bottomCenter,
          child: PressableScale(
            onTap: onTap,
            onLongPress: onLongPress,
            child: ExcludeSemantics(
              child: Container(
                width: width,
                height: height,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: radius,
                  gradient: gradient,
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x28000000),
                      blurRadius: 4,
                      offset: Offset(1.5, 1),
                    ),
                  ],
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // 封面窄裁：保留原图比例与色彩，失败时回退到下层书布渐变。
                    if (hasCover)
                      Image.file(
                        File(path),
                        fit: BoxFit.cover,
                        cacheHeight: 360,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    // 轻柔竖向衬底：保留封面色彩，同时保证中间白字清晰易读。
                    if (hasCover && showTitle)
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Color(0x14000000),
                              Color(0x52000000),
                              Color(0x52000000),
                              Color(0x24000000),
                            ],
                            stops: [0, .18, .82, 1],
                          ),
                        ),
                      ),
                    // 克制的实体书脊弧面光影（避免两侧过黑发脏）。
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            Color(0x2C000000),
                            Color(0x1CFFFFFF),
                            Color(0x00FFFFFF),
                            Color(0x00000000),
                            Color(0x26000000),
                            Color(0x14FFFFFF),
                          ],
                          stops: [0, .10, .28, .76, .93, 1],
                        ),
                      ),
                    ),
                    // 极细的上下书脊压槽线，简洁耐看。
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 10,
                      child: Container(
                        height: 0.6,
                        color: const Color(0x38FFFFFF),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 12,
                      child: Container(
                        height: 0.6,
                        color: const Color(0x38FFFFFF),
                      ),
                    ),
                    if (showTitle)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 3,
                          vertical: 18,
                        ),
                        child: SpineTitle(title),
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
                              color: selected!
                                  ? scheme.onPrimary
                                  : scheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 中文按字素竖排，西文整行旋转。单个段落限制长标题的布局成本。
class SpineTitle extends StatelessWidget {
  const SpineTitle(this.title, {this.color = Colors.white, super.key});
  final Color color;
  final String title;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 11.5,
      height: 1.22,
      fontWeight: FontWeight.w500,
      letterSpacing: 0.4,
      color: color.withValues(alpha: 0.96),
      shadows: const [
        Shadow(
          color: Color(0x73000000),
          blurRadius: 3,
          offset: Offset(0, 1),
        ),
      ],
    );
    final text = title.characters
        .take(65)
        .join()
        .replaceAll(RegExp(r'\s+'), ' ');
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final line = MediaQuery.textScalerOf(context).scale(11.5) * 1.22;
        final limit = (constraints.maxHeight / line).floor().clamp(2, 40);
        final chars = text.characters.take(limit + 1).toList();
        if (chars.length > limit) {
          chars.replaceRange(limit - 1, chars.length, ['…']);
        }
        return FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            chars.join('\n'),
            textAlign: TextAlign.center,
            style: style,
          ),
        );
      },
    );
  }
}

final RegExp _cjkPattern = RegExp(
  r'[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\u3040-\u30FF\uAC00-\uD7AF]',
);
