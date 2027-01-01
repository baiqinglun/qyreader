/// 书架筛选弹层：最低星级 + 标签 + 阅读状态，点「应用」返回筛选条件。
library;

import 'package:flutter/material.dart';

import '../../../core/widgets/app_sheet.dart';
import '../../../domain/entities/book.dart';
import '../shelf_filter.dart';

/// 打开筛选弹层；取消返回 null。
Future<ShelfFilter?> showShelfFilterSheet(
  BuildContext context, {
  required ShelfFilter initial,
  required List<String> tags,
}) {
  return showAppSheet<ShelfFilter>(
    context: context,
    builder: (_) => _ShelfFilterSheet(initial: initial, tags: tags),
  );
}

class _ShelfFilterSheet extends StatefulWidget {
  const _ShelfFilterSheet({required this.initial, required this.tags});

  final ShelfFilter initial;
  final List<String> tags;

  @override
  State<_ShelfFilterSheet> createState() => _ShelfFilterSheetState();
}

class _ShelfFilterSheetState extends State<_ShelfFilterSheet> {
  late int _minRating;
  late Set<String> _tags;
  late Set<BookReadStatus> _statuses;

  @override
  void initState() {
    super.initState();
    _minRating = widget.initial.minRating;
    _tags = {...widget.initial.tags};
    _statuses = {...widget.initial.statuses};
  }

  void _reset() {
    setState(() {
      _minRating = 0;
      _tags = {};
      _statuses = {};
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tags = [...widget.tags]..sort();
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return SheetLayout(
      maxHeightFactor: .78,
      header: SheetHeader(
        '筛选',
        icon: Icons.filter_list_rounded,
        trailing: TextButton(
          key: const ValueKey('shelf-filter-reset'),
          onPressed: _reset,
          child: const Text('重置'),
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SheetSectionHeader('最低星级'),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var rating = 0; rating <= 5; rating++)
                AppFilterChip(
                  key: ValueKey('shelf-filter-rating-$rating'),
                  label: rating == 0 ? '不限' : '$rating 星+',
                  selected: _minRating == rating,
                  onTap: () => setState(() => _minRating = rating),
                ),
            ],
          ),
          const SizedBox(height: 20),
          const SheetSectionHeader('阅读状态（任一）'),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final status in BookReadStatus.values)
                AppFilterChip(
                  key: ValueKey('shelf-filter-status-${status.name}'),
                  label: status.label,
                  selected: _statuses.contains(status),
                  onTap: () => setState(() {
                    if (!_statuses.remove(status)) _statuses.add(status);
                  }),
                ),
            ],
          ),
          const SizedBox(height: 20),
          SheetSectionHeader(
            '标签（任一）',
            trailing: tags.isEmpty
                ? null
                : Text('${tags.length} 个', style: hintStyle),
          ),
          const SizedBox(height: 10),
          if (tags.isEmpty)
            Text('还没有标签，可以在编辑书籍时添加', style: hintStyle)
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final tag in tags)
                  AppFilterChip(
                    key: ValueKey('shelf-filter-tag-$tag'),
                    label: tag,
                    selected: _tags.contains(tag),
                    onTap: () => setState(() {
                      if (!_tags.remove(tag)) _tags.add(tag);
                    }),
                  ),
              ],
            ),
        ],
      ),
      footer: SheetFooter(
        leading: TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        children: [
          FilledButton(
            key: const ValueKey('shelf-filter-apply'),
            style: FilledButton.styleFrom(minimumSize: const Size(96, 44)),
            onPressed: () => Navigator.of(context).pop(
              ShelfFilter(
                minRating: _minRating,
                tags: _tags,
                statuses: _statuses,
              ),
            ),
            child: const Text('应用'),
          ),
        ],
      ),
    );
  }
}
