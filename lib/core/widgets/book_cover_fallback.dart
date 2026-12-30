import 'package:flutter/material.dart';

/// 无封面或图片损坏时排出书名，纯封面视图也能识别书籍。
class BookCoverFallback extends StatelessWidget {
  const BookCoverFallback(this.title, {super.key});
  final String title;

  static const _inks = [
    Color(0xFF315867),
    Color(0xFF46547C),
    Color(0xFF78503D),
    Color(0xFF445E51),
    Color(0xFF764753),
    Color(0xFF5E5171),
  ];

  @override
  Widget build(BuildContext context) {
    final ink = _inks[title.hashCode % _inks.length];
    const paper = Color(0xFFFFF5DD);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Color.lerp(ink, Colors.black, .32)!,
            ink,
            Color.lerp(ink, Colors.white, .13)!,
            ink,
          ],
          stops: const [0, .07, .10, .14],
        ),
      ),
      child: FittedBox(
        fit: BoxFit.contain,
        child: SizedBox(
          width: 112,
          height: 160,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(19, 36, 10, 14),
            child: Column(
              children: [
                const Spacer(),
                RichText(
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  text: TextSpan(
                    text: title.trim().isEmpty ? '无题' : title,
                    style: Theme.of(context).textTheme.titleMedium!.copyWith(
                      fontSize: 16,
                      height: 1.38,
                      letterSpacing: 1,
                      color: paper,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Spacer(flex: 2),
                Container(color: paper, width: 24, height: 1),
                const SizedBox(height: 8),
                const Icon(Icons.menu_book_outlined, size: 16, color: paper),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
