/// 书架分类卡长按管理：修改名称 / 移动到。
///
/// 分类不是独立实体：改动逐本走 `setPersonalization`（含同步日志），
/// 空分类（prefs `categories.extra`）同步迁移，与分类管理页同一套语义。
/// 「移动到」= 把该分类及其子分类整体挪到另一个分类下（或移到顶层）。
library;

import '../../../core/widgets/app_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/widgets/app_menu.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../app/providers.dart';
import '../../../domain/entities/book.dart' show ShelfItem;
import '../../settings/category_tree.dart';
import '../shelf_controller.dart';

/// 长按分类卡：弹操作菜单（修改名称 / 移动到）并执行所选动作。
Future<void> manageCategory(
  BuildContext context,
  WidgetRef ref, {
  required String category,
}) async {
  final parent = parentCategoryOf(category);
  final action = await showAppSheet<String>(
    context: context,
    builder: (ctx) => SheetLayout(
      maxHeightFactor: .68,
      header: SheetHeader('分类', icon: Icons.folder_outlined),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppMenuItemButton(
            key: const ValueKey('category-action-add-child'),
            icon: Icons.create_new_folder_outlined,
            label: '新建子分类',
            onTap: () => Navigator.of(ctx).pop('add'),
          ),
          const SizedBox(height: 2),
          AppMenuItemButton(
            key: const ValueKey('category-action-rename'),
            icon: Icons.drive_file_rename_outline,
            label: '修改名称',
            subtitle: category,
            onTap: () => Navigator.of(ctx).pop('rename'),
          ),
          const SizedBox(height: 2),
          AppMenuItemButton(
            key: const ValueKey('category-action-move'),
            icon: Icons.drive_file_move_outline,
            label: '移动到',
            subtitle: parent.isEmpty ? '当前是顶层分类' : '当前在「$parent」下',
            onTap: () => Navigator.of(ctx).pop('move'),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted) return;
  if (action == 'add') {
    final name = await _promptName(
      context,
      title: '新建子分类',
      initial: '',
      helper: '请输入分类名称',
    );
    if (name == null || name.trim().isEmpty || name.contains('/')) return;
    final prefs = await SharedPreferences.getInstance();
    final paths = prefs.getStringList(kExtraCategoriesKey) ?? <String>[];
    final path = '$category/${name.trim()}';
    if (!paths.contains(path)) {
      await prefs.setStringList(kExtraCategoriesKey, [...paths, path]);
    }
  } else if (action == 'rename') {
    await _renameFlow(context, ref, category);
  } else if (action == 'move') {
    await _moveFlow(context, ref, category);
  }
}

Future<void> _renameFlow(
  BuildContext context,
  WidgetRef ref,
  String category,
) async {
  final segments = category.split('/');
  final next = await _promptName(
    context,
    initial: segments.last,
    helper: parentCategoryOf(category).isEmpty
        ? '只能改这一级的名称'
        : '只改这一级名称，「${parentCategoryOf(category)}」保持不变',
  );
  if (next == null || next.isEmpty || !context.mounted) return;
  final target = renameCategorySegment(category, next);
  if (target == category) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final paths = await _allCategoryPaths(ref);
    final conflict = categoryPathConflict(paths, category, target);
    if (conflict != null) {
      messenger.showSnackBar(
        SnackBar(content: Text('已有同名分类「$conflict」，换个名字试试')),
      );
      return;
    }
    final changed = await _applyCategoryPaths(ref, category, target);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          changed > 0 ? '已重命名为「$target」，更新 $changed 本书' : '已重命名为「$target」',
        ),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('重命名失败：$e')));
  }
}

Future<void> _moveFlow(
  BuildContext context,
  WidgetRef ref,
  String category,
) async {
  final paths = await _allCategoryPaths(ref);
  // 可选目标：除自身子树外的所有分类（顶层入口单独给）。
  final candidates =
      paths.where((p) => !categoryUnderPath(p, category)).toList()..sort();
  final currentParent = parentCategoryOf(category);
  if (!context.mounted) return;
  final parent = await showAppSheet<String>(
    context: context,
    builder: (ctx) => SheetLayout(
      maxHeightFactor: .72,
      header: SheetHeader(
        '移动「${category.split('/').last}」到',
        icon: Icons.drive_file_move_outline,
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (currentParent.isNotEmpty) ...[
            AppMenuItemButton(
              key: const ValueKey('category-move-root'),
              icon: Icons.reply_outlined,
              label: '顶层分类',
              subtitle: '移出「$currentParent」',
              onTap: () => Navigator.of(ctx).pop(''),
            ),
            const SizedBox(height: 2),
          ],
          for (final p in candidates) ...[
            AppMenuItemButton(
              key: ValueKey('category-move-$p'),
              icon: Icons.folder_outlined,
              label: p,
              onTap: () => Navigator.of(ctx).pop(p),
            ),
            if (p != candidates.last) const SizedBox(height: 2),
          ],
        ],
      ),
    ),
  );
  if (parent == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  if (parent == currentParent) {
    messenger.showSnackBar(SnackBar(content: Text('「$category」已经在这个分类下了')));
    return;
  }
  try {
    final target = moveCategoryUnder(category, parent);
    final conflict = categoryPathConflict(paths, category, target);
    if (conflict != null) {
      messenger.showSnackBar(SnackBar(content: Text('「$conflict」已存在，无法移动过去')));
      return;
    }
    final changed = await _applyCategoryPaths(ref, category, target);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          parent.isEmpty
              ? '已把「$category」移到顶层${changed > 0 ? '，更新 $changed 本书' : ''}'
              : '已把「$category」移到「$parent」下${changed > 0 ? '，更新 $changed 本书' : ''}',
        ),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('移动失败：$e')));
  }
}

/// 全部分类路径：书的 + prefs 里的空分类。
Future<Set<String>> _allCategoryPaths(WidgetRef ref) async {
  final items = ref.read(shelfItemsProvider).valueOrNull ?? const <ShelfItem>[];
  final prefs = await SharedPreferences.getInstance();
  final extra = prefs.getStringList(kExtraCategoriesKey) ?? const <String>[];
  return {
    for (final item in items)
      if ((item.book.category ?? '').trim().isNotEmpty)
        item.book.category!.trim(),
    ...extra,
  };
}

/// 把 [from] 子树整体改成 [to] 前缀：逐本写书籍分类 + 迁移空分类。
/// 返回更新的书籍本数。
Future<int> _applyCategoryPaths(WidgetRef ref, String from, String to) async {
  final repo = await ref.read(bookRepositoryProvider.future);
  final items = ref.read(shelfItemsProvider).valueOrNull ?? const <ShelfItem>[];
  var changed = 0;
  for (final item in items) {
    final c = item.book.category?.trim() ?? '';
    if (!categoryUnderPath(c, from)) continue;
    await repo.setPersonalization(
      item.book.id,
      category: renameCategoryPath(c, from, to),
    );
    changed++;
  }
  final prefs = await SharedPreferences.getInstance();
  final extra = prefs.getStringList(kExtraCategoriesKey) ?? const <String>[];
  if (extra.any((e) => categoryUnderPath(e, from))) {
    await prefs.setStringList(kExtraCategoriesKey, [
      for (final e in extra)
        if (categoryUnderPath(e, from)) renameCategoryPath(e, from, to) else e,
    ]);
  }
  return changed;
}

Future<String?> _promptName(
  BuildContext context, {
  required String initial,
  required String helper,
  String title = '修改分类名称',
}) {
  return showAppPromptDialog(
    context: context,
    title: title,
    initialValue: initial,
    labelText: '分类名',
    helperText: helper,
    maxLength: 30,
    fieldKey: const ValueKey('category-rename-field'),
    confirmKey: const ValueKey('category-rename-confirm'),
    confirmLabel: '保存',
  );
}
