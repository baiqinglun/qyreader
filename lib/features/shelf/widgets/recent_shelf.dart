/// 顶部竖排书架：最近在读的书以「书脊」形式立在一块木质架板上。
///
/// 展示几本由屏幕宽度决定：能摆几本摆几本，最多把架板横向填满；
/// 书少时整排居中。不再横向滚动，也不再有固定本数上限。
library;

import 'package:flutter/material.dart';

import '../../../domain/entities/book.dart';
import 'book_spine.dart';

double recentShelfSpineWidth(ShelfItem item) =>
    BookSpine.widthFor(item.book, recent: true);

/// 最近在读的展示书目：按屏幕宽度从前往后取，放不下就停。
///
/// 左右各留 20dp、书间 3dp；取到下一本会超出可用宽度就停，不裁半本书。
/// 极窄屏至少保留第一本，避免整条架空掉。
List<ShelfItem> recentShelfVisibleItems(List<ShelfItem> items, double width) {
  if (items.isEmpty) return const <ShelfItem>[];
  const double sidePadding = 20;
  const double gap = 3;
  final available = width - sidePadding * 2;
  final visible = <ShelfItem>[];
  var used = 0.0;
  for (final item in items) {
    final spine = recentShelfSpineWidth(item);
    final next = visible.isEmpty ? spine : used + gap + spine;
    if (next > available) break;
    visible.add(item);
    used = next;
  }
  if (visible.isEmpty) visible.add(items.first);
  return visible;
}

/// 最近在读（已按最近打开倒序；调用方已按屏幕宽度裁过）。
class RecentShelf extends StatelessWidget {
  const RecentShelf({
    required this.items,
    required this.onOpen,
    required this.onManage,
    required this.onHide,
    super.key,
  });

  /// 当前屏幕放得下的最近在读（顺序不变）。
  final List<ShelfItem> items;

  /// 点书脊打开书籍。
  final void Function(Book book) onOpen;

  /// 长按书脊编辑（评分/标签/置顶）。
  final void Function(Book book) onManage;

  /// 收起竖排架。
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 6, 0),
          child: Row(
            children: [
              Icon(
                Icons.auto_stories_outlined,
                size: 15,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Text('最近在读', style: theme.textTheme.titleSmall),
              const SizedBox(width: 6),
              Text(
                '${items.length} 本',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '隐藏最近在读',
                visualDensity: VisualDensity.compact,
                onPressed: onHide,
                icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 20),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 176,
          child: Stack(
            children: [
              // 木质架板：整条铺满，书脊全部立在它上沿
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _ShelfBoard(),
              ),
              Positioned.fill(
                // 底部让出架板高度，书脊脚正好落在架板上沿
                bottom: 11,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (var i = 0; i < items.length; i++) ...[
                          if (i > 0) const SizedBox(width: 3),
                          BookSpine(
                            book: items[i].book,
                            recent: true,
                            onTap: () => onOpen(items[i].book),
                            onLongPress: () => onManage(items[i].book),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 收起后的入口条：一行小按钮，点一下恢复竖排架。
class CollapsedRecentShelf extends StatelessWidget {
  const CollapsedRecentShelf({
    required this.count,
    required this.onShow,
    super.key,
  });

  /// 最近在读本数。
  final int count;

  /// 展开竖排架。
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: onShow,
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            textStyle: const TextStyle(fontSize: 12.5),
          ),
          icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
          label: Text('最近在读 · $count 本'),
        ),
      ),
    );
  }
}

/// 木质架板（顶部亮线 + 木色渐变 + 底部投影）。
class _ShelfBoard extends StatelessWidget {
  const _ShelfBoard();

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: 12,
      margin: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(3),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF6E4A2C), Color(0xFF32200F)]
              : const [Color(0xFFB98A55), Color(0xFF6F4A28)],
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 6,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: Container(
          height: 1.2,
          color: Colors.white.withValues(alpha: 0.28),
        ),
      ),
    );
  }
}
