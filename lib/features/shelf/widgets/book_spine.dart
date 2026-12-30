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
    this.selected,
    super.key,
  });

  final Book book;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final bool recent;
  final bool? selected;

  static String _title(String raw) => raw.trim().isEmpty ? '无题' : raw.trim();
  static double widthFor(String title) =>
      30 + (_title(title).hashCode.abs() % 3) * 4;

  /// 书脊配色：深色系，明暗主题下白字都清晰。
  static const List<Color> _palette = [
    Color(0xFF8C2F39), // 酒红
    Color(0xFF2F4A6D), // 藏蓝
    Color(0xFF3F6B4E), // 墨绿
    Color(0xFF6B4A7A), // 紫
    Color(0xFF8A6A3B), // 褐金
    Color(0xFF2E7D6B), // 青
    Color(0xFFB5651D), // 赭
    Color(0xFF4A4A55), // 石墨
    Color(0xFF7A3B5E), // 绛
    Color(0xFF35617A), // 灰蓝
    Color(0xFF5C6B3C), // 橄榄
    Color(0xFF6E3B2F), // 砖
    Color(0xFF44506B), // 靛
    Color(0xFF9A5B34), // 铜
  ];

  @override
  Widget build(BuildContext context) {
    final title = _title(book.title);
    final seed = title.hashCode.abs();
    final base = _palette[seed % _palette.length];
    final height = (recent ? 128.0 : 150.0) + ((seed ~/ 3) % 3) * 10;
    final gradient = LinearGradient(
      colors: [
        Color.lerp(base, Colors.black, .34)!,
        base,
        Color.lerp(base, Colors.white, .12)!,
      ],
      stops: const [0, .42, 1],
    );
    final path = book.coverPath;
    final scheme = Theme.of(context).colorScheme;
    const radius = BorderRadius.vertical(top: Radius.circular(2.5));
    return BookCoverRectProbe(
      kind: recent ? BookLaunchKind.spine : BookLaunchKind.shelfSpine,
      bookId: book.id,
      gradient: gradient,
      child: Semantics(
        button: true,
        selected: selected,
        label: title,
        child: PressableScale(
          onTap: onTap,
          onLongPress: onLongPress,
          child: ExcludeSemantics(
            child: Container(
              width: recent ? widthFor(title) : 44,
              height: height,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: radius,
                gradient: gradient,
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x42000000),
                    blurRadius: 3,
                    offset: Offset(1, 1),
                  ),
                ],
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // 中央窄裁保留原图比例。读图失败时露出下层布面渐变。
                  if (path != null && path.isNotEmpty)
                    Image.file(
                      File(path),
                      fit: BoxFit.cover,
                      cacheHeight: 360,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  // 两端保留原画，中间压暗以衬托白字。
                  if (path != null && path.isNotEmpty)
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0x18000000),
                            Color(0xA0000000),
                            Color(0xA0000000),
                            Color(0x30000000),
                          ],
                          stops: [0, .14, .86, 1],
                        ),
                      ),
                    ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Color(0x80000000),
                          Color(0x55FFFFFF),
                          Color(0x00FFFFFF),
                          Color(0x00000000),
                          Color(0x78000000),
                          Color(0x33FFFFFF),
                        ],
                        stops: [0, .09, .29, .69, .94, 1],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 10,
                    ),
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        border: Border.symmetric(
                          horizontal: BorderSide(color: Color(0x8CFFEFCE)),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: SpineTitle(title),
                      ),
                    ),
                  ),
                  if (selected != null)
                    Align(
                      alignment: Alignment.topCenter,
                      child: CircleAvatar(
                        radius: 10,
                        backgroundColor: selected!
                            ? scheme.primary
                            : scheme.surface,
                        child: Icon(
                          selected! ? Icons.check : Icons.circle_outlined,
                          size: 16,
                          color: selected!
                              ? scheme.onPrimary
                              : scheme.onSurface,
                        ),
                      ),
                    ),
                ],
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
      fontSize: 12,
      height: 1.14,
      fontWeight: FontWeight.w600,
      color: color,
      shadows: const [
        Shadow(color: Colors.black, blurRadius: 2, offset: Offset(0, 1)),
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
        final line = MediaQuery.textScalerOf(context).scale(12) * 1.14;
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
