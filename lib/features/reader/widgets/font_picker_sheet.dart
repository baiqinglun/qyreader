/// 阅读字体选择弹窗：中间弹窗 + 顶部按分类切换 Tab + 分类管理 + 导入/删除。
///
/// 弹窗自身从阅读设置里取主题色，阅读页排版面板与设置页共用同一入口。
library;

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/motion.dart';
import '../fonts/reader_fonts.dart';
import '../reader_settings.dart';

/// 内部「全部」页签标识。
const String _kTabAll = '';

/// 内部「未分类」页签标识（避免与真实分类名冲突）。
const String _kTabUncategorized = '__qy_uncategorized__';

/// 弹出阅读字体选择弹窗（居中弹窗，顶部分类 Tab）。
Future<void> showFontPickerSheet(BuildContext context) {
  return showDialog<void>(
    context: context,
    animationStyle: kSmoothSheetAnimation,
    builder: (_) => const FontPickerSheet(),
  );
}

/// 字体选择弹窗（居中对话框，顶部分类 Tab）。
class FontPickerSheet extends ConsumerStatefulWidget {
  const FontPickerSheet({super.key});

  @override
  ConsumerState<FontPickerSheet> createState() => _FontPickerSheetState();
}

class _FontPickerSheetState extends ConsumerState<FontPickerSheet>
    with TickerProviderStateMixin {
  /// 导入中（避免连点弹出多个文件选择器）。
  bool _busy = false;

  TabController? _tabController;
  List<String> _tabKeys = const <String>[_kTabAll];
  String _activeTabKey = _kTabAll;

  @override
  void dispose() {
    _tabController?.removeListener(_onTabChanged);
    _tabController?.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    final ctrl = _tabController;
    if (ctrl == null || ctrl.index < 0 || ctrl.index >= _tabKeys.length) return;
    _activeTabKey = _tabKeys[ctrl.index];
  }

  List<String> _computeTabKeys(
    List<ReaderFont> fonts,
    List<String> categories,
  ) {
    final hasUncategorized = fonts.any((f) => f.category.isEmpty);
    return <String>[
      _kTabAll,
      ...categories,
      if (categories.isNotEmpty && hasUncategorized) _kTabUncategorized,
    ];
  }

  void _syncTabController(List<String> nextKeys) {
    final same = _tabController != null &&
        _tabKeys.length == nextKeys.length &&
        List.generate(nextKeys.length, (i) => _tabKeys[i] == nextKeys[i])
            .every((v) => v);
    if (same) return;

    final nextIndex = nextKeys.indexOf(_activeTabKey);
    final initialIndex = nextIndex >= 0 ? nextIndex : 0;
    final old = _tabController;
    old?.removeListener(_onTabChanged);
    _tabKeys = nextKeys;
    _activeTabKey = nextKeys[initialIndex];
    _tabController = TabController(
      length: nextKeys.length,
      initialIndex: initialIndex,
      vsync: this,
    )..addListener(_onTabChanged);
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  String _tabLabel(String key) {
    if (key == _kTabAll) return '全部';
    if (key == _kTabUncategorized) return '未分类';
    return key;
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  Future<void> _selectSystem() async {
    await ref
        .read(readingSettingsControllerProvider.notifier)
        .setFontFamily('');
    if (mounted) unawaited(Navigator.of(context).maybePop());
  }

  Future<void> _select(ReaderFont font) async {
    try {
      await ref.read(readerFontsControllerProvider.notifier).ensureLoaded(font);
    } catch (_) {
      // 注册失败：不让设置指向一个排不出来的字体
      _toast('「${font.name}」加载失败，已保留系统字体');
      return;
    }
    await ref
        .read(readingSettingsControllerProvider.notifier)
        .setFontFamily(font.family);
    if (mounted) unawaited(Navigator.of(context).maybePop());
  }

  Future<void> _import() async {
    if (_busy) return;
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['ttf', 'otf', 'ttc'],
      withData: false,
    );
    final path = (picked == null || picked.files.isEmpty)
        ? null
        : picked.files.first.path;
    if (path == null || !mounted) return; // 用户取消
    setState(() => _busy = true);
    final activeCategory =
        (_activeTabKey == _kTabAll || _activeTabKey == _kTabUncategorized)
        ? ''
        : _activeTabKey;
    try {
      final font = await ref
          .read(readerFontsControllerProvider.notifier)
          .importFromFile(path, category: activeCategory);
      await ref
          .read(readingSettingsControllerProvider.notifier)
          .setFontFamily(font.family);
      if (!mounted) return;
      _toast(
        activeCategory.isEmpty
            ? '已导入「${font.name}」并设为阅读字体'
            : '已导入「${font.name}」到「$activeCategory」并设为阅读字体',
      );
      unawaited(Navigator.of(context).maybePop());
    } on FontImportException catch (e) {
      _toast(e.message);
    } catch (e) {
      _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(ReaderFont font) async {
    final ok = await showDialog<bool>(
      context: context,
      animationStyle: kSmoothSheetAnimation,
      builder: (ctx) => AlertDialog(
        title: const Text('删除字体'),
        content: Text('删除「${font.name}」？正在使用时会切回系统默认字体。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final settings = ref.read(readingSettingsControllerProvider);
    if (settings.fontFamily == font.family) {
      await ref
          .read(readingSettingsControllerProvider.notifier)
          .setFontFamily('');
    }
    await ref.read(readerFontsControllerProvider.notifier).deleteFont(font.id);
    _toast('已删除「${font.name}」');
  }

  Future<void> _editFontCategory(ReaderFont font) async {
    final notifier = ref.read(readerFontsControllerProvider.notifier);
    final selected = await _showCategoryPickerDialog(
      context,
      title: '设置字体分类',
      subtitle: font.name,
      currentCategory: font.category,
      existingCategories: notifier.categories,
    );
    if (selected == null || !mounted) return;
    await notifier.setFontCategory(font.id, selected);
    if (!mounted) return;
    _toast(selected.isEmpty ? '已将「${font.name}」移至未分类' : '已将「${font.name}」归入「$selected」');
  }

  Future<void> _manageCategories() async {
    await showDialog<void>(
      context: context,
      animationStyle: kSmoothSheetAnimation,
      builder: (_) => const _FontCategoryManagerDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(readingSettingsControllerProvider);
    final fonts = ref.watch(readerFontsControllerProvider);
    final categories =
        ref.read(readerFontsControllerProvider.notifier).categories;
    final tabKeys = _computeTabKeys(fonts, categories);
    _syncTabController(tabKeys);
    final tabController = _tabController!;

    final theme = settings.theme;
    final fg = theme.chromeForeground;
    final bg = theme.chromeSurface;
    final accent = theme.accent;
    // 字体被删除后设置里还留着 family：按「系统默认」展示，避免出现
    // 一个选不中任何一项的空状态。
    final selectedFamily = findReaderFont(fonts, settings.fontFamily) == null
        ? ''
        : settings.fontFamily;

    final size = MediaQuery.sizeOf(context);
    final dialogWidth = (size.width - 32).clamp(280.0, 440.0);
    final dialogMaxHeight = (size.height * 0.72).clamp(320.0, 560.0);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      backgroundColor: bg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: dialogWidth,
          maxHeight: dialogMaxHeight,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 头部标题 + 管理分类 + 关闭
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '阅读字体',
                      style: TextStyle(
                        color: fg,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('font-manage-categories'),
                    tooltip: '管理分类',
                    onPressed: _manageCategories,
                    icon: Icon(
                      Icons.create_new_folder_outlined,
                      size: 20,
                      color: fg.withValues(alpha: 0.78),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: Icon(
                      Icons.close,
                      size: 20,
                      color: fg.withValues(alpha: 0.7),
                    ),
                  ),
                ],
              ),
            ),
            // 顶部分类 Tab
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: fg.withValues(alpha: 0.1)),
                ),
              ),
              child: TabBar(
                key: const ValueKey('font-category-tabs'),
                controller: tabController,
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelColor: fg,
                unselectedLabelColor: fg.withValues(alpha: 0.55),
                indicatorColor: accent,
                indicatorWeight: 2.5,
                dividerColor: Colors.transparent,
                labelStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
                unselectedLabelStyle: const TextStyle(fontSize: 13),
                labelPadding: const EdgeInsets.symmetric(horizontal: 14),
                tabs: [
                  for (final key in tabKeys) Tab(text: _tabLabel(key)),
                ],
              ),
            ),
            // 每个分类对应的字体列表
            Expanded(
              child: TabBarView(
                controller: tabController,
                children: [
                  for (final key in tabKeys)
                    _buildTabList(
                      key: key,
                      fonts: fonts,
                      fg: fg,
                      accent: accent,
                      selectedFamily: selectedFamily,
                    ),
                ],
              ),
            ),
            Divider(height: 1, color: fg.withValues(alpha: 0.12)),
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                onPressed: _busy ? null : _import,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  foregroundColor: fg,
                ),
                icon: _busy
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: fg,
                        ),
                      )
                    : const Icon(Icons.file_open_outlined, size: 19),
                label: Text(_busy ? '导入中…' : '导入字体文件（TTF / OTF / TTC）'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabList({
    required String key,
    required List<ReaderFont> fonts,
    required Color fg,
    required Color accent,
    required String selectedFamily,
  }) {
    final isAll = key == _kTabAll;
    final filtered = switch (key) {
      _kTabAll => fonts,
      _kTabUncategorized =>
        fonts.where((f) => f.category.isEmpty).toList(growable: false),
      _ => fonts.where((f) => f.category == key).toList(growable: false),
    };

    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
      children: [
        if (isAll)
          _SystemFontTile(
            fg: fg,
            selected: selectedFamily.isEmpty,
            onTap: _selectSystem,
          ),
        for (final font in filtered)
          _FontTile(
            key: ValueKey('${key}_${font.id}'),
            font: font,
            fg: fg,
            accent: accent,
            showCategoryBadge: isAll && font.category.isNotEmpty,
            selected: selectedFamily == font.family,
            onTap: () => _select(font),
            onEditCategory: () => _editFontCategory(font),
            onDelete: () => _delete(font),
          ),
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: Text(
              isAll
                  ? '导入 TTF / OTF / TTC 字体后，正文可以换用你喜欢的字体。'
                      '字体只保存在本机，也可点右上角管理分类。'
                  : '该分类下暂无字体，可点击底部按钮直接导入，'
                      '或在「全部」页签为已有字体设置分类。',
              style: TextStyle(
                color: fg.withValues(alpha: 0.55),
                fontSize: 12,
                height: 1.5,
              ),
            ),
          ),
      ],
    );
  }
}

/// 选择/输入字体分类的弹窗。
Future<String?> _showCategoryPickerDialog(
  BuildContext context, {
  required String title,
  required String subtitle,
  required String currentCategory,
  required List<String> existingCategories,
}) {
  final controller = TextEditingController(text: currentCategory);
  final suggestions = <String>[
    ...existingCategories,
    for (final p in kPresetFontCategories)
      if (!existingCategories.contains(p)) p,
  ];
  return showDialog<String>(
    context: context,
    animationStyle: kSmoothSheetAnimation,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('font-category-input'),
              controller: controller,
              autofocus: true,
              maxLength: 40,
              decoration: const InputDecoration(
                labelText: '分类名称',
                hintText: '留空表示未分类',
                border: OutlineInputBorder(),
                isDense: true,
                counterText: '',
              ),
              onSubmitted: (v) => Navigator.of(ctx).pop(normalizeFontCategory(v)),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ActionChip(
                  label: const Text('未分类'),
                  onPressed: () => Navigator.of(ctx).pop(''),
                ),
                for (final name in suggestions)
                  ActionChip(
                    label: Text(name),
                    onPressed: () => Navigator.of(ctx).pop(name),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(ctx).pop(normalizeFontCategory(controller.text)),
          child: const Text('保存'),
        ),
      ],
    ),
  );
}

/// 字体分类管理弹窗（新建 / 重命名 / 删除）。
class _FontCategoryManagerDialog extends ConsumerStatefulWidget {
  const _FontCategoryManagerDialog();

  @override
  ConsumerState<_FontCategoryManagerDialog> createState() =>
      _FontCategoryManagerDialogState();
}

class _FontCategoryManagerDialogState
    extends ConsumerState<_FontCategoryManagerDialog> {
  final _newController = TextEditingController();

  @override
  void dispose() {
    _newController.dispose();
    super.dispose();
  }

  Future<void> _add(String raw) async {
    final name = normalizeFontCategory(raw);
    if (name.isEmpty) return;
    await ref.read(readerFontsControllerProvider.notifier).addCategory(name);
    _newController.clear();
  }

  Future<void> _rename(String oldName) async {
    final ctrl = TextEditingController(text: oldName);
    final next = await showDialog<String>(
      context: context,
      animationStyle: kSmoothSheetAnimation,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名分类'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(
            labelText: '新分类名称',
            border: OutlineInputBorder(),
            isDense: true,
            counterText: '',
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(normalizeFontCategory(v)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(ctx).pop(normalizeFontCategory(ctrl.text)),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (next == null || next.isEmpty || !mounted) return;
    await ref
        .read(readerFontsControllerProvider.notifier)
        .renameCategory(oldName, next);
  }

  Future<void> _delete(String name) async {
    await ref.read(readerFontsControllerProvider.notifier).deleteCategory(name);
  }

  @override
  Widget build(BuildContext context) {
    final fonts = ref.watch(readerFontsControllerProvider);
    final categories =
        ref.read(readerFontsControllerProvider.notifier).categories;
    final presetsToAdd = [
      for (final p in kPresetFontCategories)
        if (!categories.contains(p)) p,
    ];

    return AlertDialog(
      title: const Text('管理字体分类'),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('font-new-category-input'),
                      controller: _newController,
                      maxLength: 40,
                      decoration: const InputDecoration(
                        hintText: '输入新分类名称',
                        border: OutlineInputBorder(),
                        isDense: true,
                        counterText: '',
                      ),
                      onSubmitted: _add,
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => _add(_newController.text),
                    child: const Text('添加'),
                  ),
                ],
              ),
              if (presetsToAdd.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final name in presetsToAdd)
                      ActionChip(
                        avatar: const Icon(Icons.add, size: 16),
                        label: Text(name),
                        onPressed: () => _add(name),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              if (categories.isEmpty)
                const Text(
                  '暂无自定义分类，可输入名称或点上方推荐标签添加。',
                  style: TextStyle(fontSize: 12),
                )
              else
                for (final cat in categories)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(cat),
                    subtitle: Text(
                      '${fonts.where((f) => f.category == cat).length} 个字体',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '重命名',
                          onPressed: () => _rename(cat),
                          icon: const Icon(Icons.edit_outlined, size: 18),
                        ),
                        IconButton(
                          tooltip: '删除分类',
                          onPressed: () => _delete(cat),
                          icon: const Icon(Icons.delete_outline, size: 18),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('完成'),
        ),
      ],
    );
  }
}

/// 系统默认字体项。
class _SystemFontTile extends StatelessWidget {
  const _SystemFontTile({
    required this.fg,
    required this.selected,
    required this.onTap,
  });

  final Color fg;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _TileFrame(
      fg: fg,
      selected: selected,
      onTap: onTap,
      trailing: null,
      title: '系统默认',
      preview: Text(
        '永字八法 · 山河入梦 Aa 123',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: fg, fontSize: 17),
      ),
    );
  }
}

/// 导入字体项：先注册再渲染预览（预览即实际排版结果）。
class _FontTile extends ConsumerWidget {
  const _FontTile({
    required this.font,
    required this.fg,
    required this.accent,
    required this.showCategoryBadge,
    required this.selected,
    required this.onTap,
    required this.onEditCategory,
    required this.onDelete,
    super.key,
  });

  final ReaderFont font;
  final Color fg;
  final Color accent;
  final bool showCategoryBadge;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onEditCategory;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(readerFontsControllerProvider.notifier);
    // 已注册的字体不要再给新的 Future：FutureBuilder 会先回到 waiting 一帧，
    // 预览就成了「加载中…」闪一下。null = 直接按就绪渲染。
    final ready = notifier.hasLoaded(font);
    final future = ready ? null : notifier.ensureLoaded(font);
    return FutureBuilder<void>(
      future: future,
      builder: (context, _) {
        final loaded = notifier.hasLoaded(font);
        final family = loaded ? font.family : null;
        return _TileFrame(
          fg: fg,
          selected: selected,
          onTap: onTap,
          badge: showCategoryBadge ? font.category : null,
          badgeColor: accent,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: '设置分类',
                visualDensity: VisualDensity.compact,
                onPressed: onEditCategory,
                icon: Icon(
                  Icons.label_outline,
                  size: 19,
                  color: fg.withValues(alpha: 0.6),
                ),
              ),
              IconButton(
                tooltip: '删除字体',
                visualDensity: VisualDensity.compact,
                onPressed: onDelete,
                icon: Icon(
                  Icons.delete_outline,
                  size: 19,
                  color: fg.withValues(alpha: 0.55),
                ),
              ),
            ],
          ),
          title: font.name,
          preview: Text(
            loaded ? '永字八法 · 山河入梦 Aa 123' : '加载中…',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: loaded ? fg : fg.withValues(alpha: 0.45),
              fontSize: 17,
              fontFamily: family,
            ),
          ),
        );
      },
    );
  }
}

/// 行内容（标题 + 分类徽标 + 字体预览 + 选中标记 + 尾部按钮）。
class _TileFrame extends StatelessWidget {
  const _TileFrame({
    required this.fg,
    required this.selected,
    required this.onTap,
    required this.title,
    required this.preview,
    required this.trailing,
    this.badge,
    this.badgeColor,
  });

  final Color fg;
  final bool selected;
  final VoidCallback onTap;
  final String title;
  final Widget preview;
  final Widget? trailing;
  final String? badge;
  final Color? badgeColor;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: fg,
                            fontSize: 13,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (badge != null && badge!.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: (badgeColor ?? fg).withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            badge!,
                            style: TextStyle(
                              color: badgeColor ?? fg,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                      if (selected) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.check, size: 15, color: fg),
                      ],
                    ],
                  ),
                  const SizedBox(height: 5),
                  preview,
                ],
              ),
            ),
            if (trailing != null) trailing!,
          ],
        ),
      ),
    );
  }
}
