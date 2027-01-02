/// 书架页：网格布局 + 空态 + 导入入口。
library;

import '../../app/theme/motion.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/widgets/app_menu.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_progress.dart';
import 'widgets/category_actions.dart';

import '../../app/providers.dart';
import '../../app/router.dart';
import '../../app/transitions/book_open_transition.dart';
import '../../core/widgets/app_search_field.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/skeleton.dart';
import '../../domain/entities/book.dart';
import '../../features/reader/fonts/reader_fonts.dart';
import '../../features/reader/reader_themes.dart';
import '../../features/reader/tts/audio_library.dart';
import '../../features/settings/appearance_provider.dart';
import '../../features/settings/category_tree.dart';
import '../../features/settings/reading_data_export.dart';
import '../../features/settings/reading_data_import.dart';
import '../../features/web_import/web_import_sheet.dart';
import '../tags/tag_library.dart';
import 'import_history.dart';
import 'shelf_controller.dart';
import 'shelf_filter.dart';
import 'shelf_prefs.dart';
import 'widgets/book_actions_sheet.dart';
import 'widgets/douban_cover_sheet.dart';
import 'widgets/local_cover_sheet.dart';
import 'widgets/book_file_share.dart';
import 'widgets/batch_actions.dart';
import 'widgets/import_result_dialog.dart';
import 'widgets/overwrite_import_dialog.dart';
import 'widgets/recent_shelf.dart';
import 'widgets/shelf_filter_sheet.dart';
import 'widgets/shelf_flow.dart';
import 'widgets/shelf_settings_sheet.dart';
import 'widgets/sync_sheet.dart';

/// 首页：书架。
class ShelfPage extends ConsumerStatefulWidget {
  const ShelfPage({this.active = true, super.key});

  final bool active;

  @override
  ConsumerState<ShelfPage> createState() => _ShelfPageState();
}

class _ShelfPageState extends ConsumerState<ShelfPage> {
  /// 书架搜索词（空 = 不搜索）。
  String _query = '';

  /// 星级 / 标签筛选（与搜索叠加）。
  ShelfFilter _filter = const ShelfFilter();

  /// 多选模式与已选书籍 id。
  bool _selectionMode = false;
  final Set<String> _selectedBookIds = {};
  bool _batchBusy = false;

  /// 右上角快捷同步进行中（按钮显示小菊花，防重复点击）。
  bool _syncing = false;
  bool _customView = false;
  String _tabGroup = 'category';
  String? _selectedTab;
  final Map<String, GlobalKey> _tabKeys = {};

  Future<void> _loadTabGroup() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(
        () => _tabGroup = prefs.getString('shelf.tabGroup') ?? 'category',
      );
    }
  }

  void _selectShelfTab(String? value) {
    setState(() {
      _selectedTab = value;
      _customView = value == '\u0000custom';
    });
    if (_shelfScroll.hasClients) _shelfScroll.jumpTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _tabKeys[value ?? '\u0000root']?.currentContext;
      if (target != null) {
        unawaited(
          Scrollable.ensureVisible(
            target,
            duration: const Duration(milliseconds: 200),
            alignment: 0.5,
          ),
        );
      }
    });
  }

  Future<void> _chooseTabGroup() async {
    const labels = {
      'category': '分类',
      'tag': '标签',
      'rating': '评分',
      'status': '阅读状态',
    };
    final choice = await showAppOptionDialog<String>(
      context: context,
      title: '选择页签分组',
      selectedValue: _tabGroup,
      options: [
        for (final entry in labels.entries)
          AppMenuOption<String>(
            value: entry.key,
            label: entry.value,
            selected: entry.key == _tabGroup,
          ),
      ],
    );
    if (choice == null || !mounted) return;
    setState(() {
      _tabGroup = choice;
      _selectedTab = null;
      _customView = false;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('shelf.tabGroup', choice);
  }

  String _customCategory = '';
  ShelfFilter _customFilter = const ShelfFilter();

  Future<void> _loadCustomView() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final json =
          jsonDecode(prefs.getString('shelf.customView') ?? '{}')
              as Map<String, dynamic>;
      final statuses = (json['statuses'] as List? ?? [])
          .whereType<String>()
          .toSet();
      if (mounted) {
        setState(() {
          _customCategory = json['category'] as String? ?? '';
          _customFilter = ShelfFilter(
            minRating: (json['rating'] as int?) ?? 0,
            tags: (json['tags'] as List? ?? []).whereType<String>().toSet(),
            statuses: BookReadStatus.values
                .where((v) => statuses.contains(v.name))
                .toSet(),
          );
        });
      }
    } catch (_) {}
  }

  Future<void> _configureCustomView(List<ShelfItem> items) async {
    final categories = shelfCategories(items);
    var category = categories.contains(_customCategory) ? _customCategory : '';
    final chosen = await showDialog<String>(
      context: context,
      animationStyle: kSmoothSheetAnimation,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('选择分类'),
          content: AppDropdownFormField<String>(
            value: category,
            labelText: '分类',
            options: [
              const AppMenuOption(value: '', label: '全部分类'),
              for (final c in categories) AppMenuOption(value: c, label: c),
            ],
            onChanged: (value) => update(() => category = value ?? ''),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, category),
              child: const Text('下一步'),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    final tags = ref.read(tagSummariesProvider).map((t) => t.name).toList();
    final filter = await showShelfFilterSheet(
      context,
      initial: _customFilter,
      tags: tags,
    );
    if (filter == null || !mounted) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'shelf.customView',
      jsonEncode({
        'category': chosen,
        'rating': filter.minRating,
        'tags': filter.tags.toList(),
        'statuses': filter.statuses.map((s) => s.name).toList(),
      }),
    );
    if (mounted) {
      setState(() {
        _customCategory = chosen;
        _customFilter = filter;
      });
    }
  }

  final TextEditingController _searchController = TextEditingController();

  /// 首屏 / 分类共用的滚动位：进分类前记住首屏位置，返回时恢复到原处。
  final ScrollController _shelfScroll = ScrollController();

  List<String> _extraPaths = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadCategories());
    unawaited(_loadCustomView());
    unawaited(_loadTabGroup());
  }

  Future<void> _loadCategories() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(
        () =>
            _extraPaths = prefs.getStringList(kExtraCategoriesKey) ?? const [],
      );
    }
  }

  /// 进入分类前的首屏滚动位置（返回首屏时恢复到这里）。
  double _shelfRootOffset = 0;

  @override
  void dispose() {
    _searchController.dispose();
    _shelfScroll.dispose();
    super.dispose();
  }

  /// 分类筛选切换：进分类记住首屏位置（分类页从顶部开始），
  /// 返回首屏恢复到进入前的位置。jumpTo 在内容重排的同一帧生效，
  /// 不会闪一帧旧位置。
  void _onCategoryFilterChanged(String? prev, String next) {
    if (prev == null || prev == next || !_shelfScroll.hasClients) return;
    if (prev.isEmpty) {
      _shelfRootOffset = _shelfScroll.offset;
      _shelfScroll.jumpTo(0);
    } else if (next.isEmpty) {
      _shelfScroll.jumpTo(_shelfRootOffset);
    } else {
      _shelfScroll.jumpTo(0);
    }
  }

  /// 右上角「同步」按钮：不打开面板，直接同步一次并给出结果提示。
  Future<void> _quickSync() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final repo = await ref.read(syncRepositoryProvider.future);
      final result = await repo.syncNow();
      // 字体 / 音频 / 主题也参与同步：拉回来的资源立刻出现在列表里（不用重启）
      unawaited(ref.read(readerFontsControllerProvider.notifier).reload());
      unawaited(ref.read(audioLibraryControllerProvider.notifier).reload());
      unawaited(ref.read(readerThemesControllerProvider.notifier).reload());
      messenger.showSnackBar(
        SnackBar(content: Text(syncResultSummary(result))),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('同步失败：$e')));
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(shelfItemsProvider);
    final importing = ref.watch(importControllerProvider) is ImportLoading;
    final rawFilter = ref.watch(shelfCategoryFilterProvider);
    final categories = items.valueOrNull == null
        ? _extraPaths
        : [...shelfCategories(items.valueOrNull!), ..._extraPaths];
    final filter = rawFilter == kFavoritesShelf
        ? rawFilter
        : _effectiveCategory(rawFilter, categories);
    final allItems = items.valueOrNull ?? <ShelfItem>[];
    final tabs = <String>[
      '\u0000all',
      ...switch (_tabGroup) {
        'tag' => ref.watch(tagSummariesProvider).map((t) => t.name),
        'rating' => ['未评分', '1 星', '2 星', '3 星', '4 星', '5 星'],
        'status' => BookReadStatus.values.map((s) => s.label),
        _ => {...categories}.where((c) => c.isNotEmpty),
      },
      '\u0000custom',
    ];
    final counts = <String, int>{'\u0000all': allItems.length};
    void count(String key) => counts[key] = (counts[key] ?? 0) + 1;
    for (final item in allItems) {
      final book = item.book;
      switch (_tabGroup) {
        case 'tag':
          book.tags.toSet().forEach(count);
        case 'rating':
          count((book.rating ?? 0) == 0 ? '未评分' : '${book.rating} 星');
        case 'status':
          count(book.readStatus.label);
        default:
          for (
            var path = book.category?.trim() ?? '';
            path.isNotEmpty;
            path = parentCategoryOf(path)
          ) {
            count(path);
          }
      }
    }
    String tabLabel(String? value) => switch (value) {
      null => '书架',
      '\u0000all' => '全部',
      '\u0000custom' => '自定义',
      _ => value,
    };
    final selectedTab = tabs.contains(_selectedTab) ? _selectedTab : null;
    bool matchesTab(ShelfItem item) {
      if (selectedTab == null ||
          selectedTab == '\u0000custom' ||
          selectedTab == '\u0000all') {
        return true;
      }
      final book = item.book;
      return switch (_tabGroup) {
        'tag' => book.tags.contains(selectedTab),
        'rating' =>
          (book.rating ?? 0) ==
              (selectedTab == '未评分'
                  ? 0
                  : int.parse(selectedTab.substring(0, 1))),
        'status' => book.readStatus.label == selectedTab,
        _ => categoryUnderPath(book.category?.trim() ?? '', selectedTab),
      };
    }

    final scheme = Theme.of(context).colorScheme;
    final ink = scheme.primary;
    final wash = scheme.onSurface.withValues(alpha: 0.055);
    Widget pill(String? value) {
      final selected = selectedTab == value;
      return Semantics(
        selected: selected,
        child: Padding(
          padding: const EdgeInsets.only(right: 7),
          child: TextButton(
            key: _tabKeys.putIfAbsent(value ?? '\u0000root', GlobalKey.new),
            onPressed: () => _selectShelfTab(value),
            style: TextButton.styleFrom(
              backgroundColor: selected ? ink : wash,
              foregroundColor: selected ? scheme.onPrimary : scheme.onSurface,
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 13),
              shape: const StadiumBorder(),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(tabLabel(value)),
                if (value != null && value != '\u0000custom') ...[
                  const SizedBox(width: 5),
                  Opacity(opacity: .78, child: Text('${counts[value] ?? 0}')),
                ],
              ],
            ),
          ),
        ),
      );
    }

    ref.listen<String>(shelfCategoryFilterProvider, _onCategoryFilterChanged);
    ref.listen<ImportState>(importControllerProvider, (prev, next) {
      final messenger = ScaffoldMessenger.of(context);
      // 选择器导入：弹「导入完成」弹窗（成功 / 重复 / 失败 + 逐文件记录）。
      // 打开方式导入不经过这里（records 为空），仍用原来的 SnackBar。
      final records = switch (next) {
        ImportDone(:final records) => records,
        ImportError(:final records) => records,
        _ => const <ImportRecord>[],
      };
      if (records.isNotEmpty) {
        unawaited(showImportResultDialog(context, batch: records));
        ref.read(importControllerProvider.notifier).consume();
        return;
      }
      if (next case ImportDone(:final books, :final failures)) {
        final base = books.length == 1
            ? '已导入《${books.first.title}》'
            : '已导入 ${books.length} 本书';
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              failures.isEmpty ? base : '$base，${failures.length} 本失败',
            ),
          ),
        );
        ref.read(importControllerProvider.notifier).consume();
      } else if (next case ImportError(:final message)) {
        messenger.showSnackBar(SnackBar(content: Text(message)));
        ref.read(importControllerProvider.notifier).consume();
      }
    });

    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        toolbarHeight: 66,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 26,
          fontWeight: FontWeight.w800,
        ),
        // 多选：左上角关闭；分类：标题换成分类名，左上角返回书架首屏。
        leading: _selectionMode
            ? IconButton(
                tooltip: '退出多选',
                onPressed: _exitSelection,
                icon: const Icon(Icons.close),
              )
            : filter.isEmpty
            ? null
            : IconButton(
                tooltip: '返回书架',
                onPressed: () => ref
                    .read(shelfCategoryFilterProvider.notifier)
                    .set(parentCategoryOf(filter)),
                icon: const Icon(Icons.arrow_back),
              ),
        title: Text(
          _selectionMode
              ? '已选择 ${_selectedBookIds.length} 本'
              : (filter.isEmpty
                    ? '书架'
                    : filter == kFavoritesShelf
                    ? '收藏'
                    : filter),
        ),
        // 右上角：直接同步 / 亮暗切换 / 「⋯」菜单（书架设置 + 导入）。
        actions: _selectionMode
            ? const [SizedBox(width: 8)]
            : [
                Container(
                  margin: const EdgeInsets.only(right: 12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).cardColor,
                    borderRadius: BorderRadius.circular(30),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x09000000),
                        blurRadius: 15,
                        offset: Offset(0, 5),
                      ),
                    ],
                  ),
                  child: IconTheme(
                    data: IconThemeData(color: ink, size: 21),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (filter.isEmpty && allItems.isNotEmpty)
                          IconButton(
                            tooltip: '导入书籍',
                            onPressed: importing
                                ? null
                                : () => ref
                                      .read(importControllerProvider.notifier)
                                      .importFromPicker(),
                            icon: const Icon(Icons.add_rounded),
                          ),
                        IconButton(
                          key: const ValueKey('shelf-sync-button'),
                          tooltip: _syncing ? '正在同步' : '同步',
                          onPressed: _syncing ? null : _quickSync,
                          icon: _syncing
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.cloud_sync_outlined),
                        ),
                        IconButton(
                          key: const ValueKey('shelf-theme-mode-button'),
                          tooltip:
                              Theme.of(context).brightness == Brightness.dark
                              ? '切换为亮色'
                              : '切换为暗色',
                          onPressed: () => ref
                              .read(appThemeModeControllerProvider.notifier)
                              .toggle(Theme.of(context).brightness),
                          icon: Icon(
                            Theme.of(context).brightness == Brightness.dark
                                ? Icons.light_mode_outlined
                                : Icons.dark_mode_outlined,
                          ),
                        ),
                        AppPopupMenuButton<String>(
                          tooltip: '更多',
                          icon: const Icon(Icons.more_horiz),
                          onSelected: (value) {
                            if (value == 'import') {
                              ref
                                  .read(importControllerProvider.notifier)
                                  .importFromPicker();
                            } else if (value == 'opds') {
                              context.push(kOpdsPath);
                            } else if (value == 'webImport') {
                              unawaited(showWebImportSheet(context));
                            } else if (value == 'importHistory') {
                              unawaited(showImportResultDialog(context));
                            } else if (value == 'shelfSettings') {
                              unawaited(showShelfSettingsSheet(context));
                            } else if (value == 'select') {
                              _enterSelection();
                            }
                          },
                          items: [
                            const AppMenuOption<String>(
                              value: 'select',
                              label: '多选',
                              icon: Icons.checklist,
                            ),
                            const AppMenuOption<String>(
                              key: ValueKey('shelf-import-history'),
                              value: 'importHistory',
                              label: '导入记录',
                              icon: Icons.history,
                            ),
                            const AppMenuOption<String>(
                              value: 'shelfSettings',
                              label: '书架设置',
                              icon: Icons.tune,
                            ),
                            const AppMenuOption<String>(
                              key: ValueKey('shelf-opds'),
                              value: 'opds',
                              label: 'OPDS 书源',
                              icon: Icons.public_outlined,
                            ),
                            const AppMenuOption<String>(
                              key: ValueKey('shelf-web-import'),
                              value: 'webImport',
                              label: '导入网页文章',
                              icon: Icons.article_outlined,
                            ),
                            AppMenuOption<String>(
                              value: 'import',
                              label: '导入书籍',
                              icon: Icons.file_upload_outlined,
                              enabled: !importing,
                              dividerBefore: true,
                              trailing: importing
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : null,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
        bottom: _selectionMode
            ? null
            : PreferredSize(
                preferredSize: Size.fromHeight(
                  AppSearchField.heightOf(context) + (importing ? 13 : 10),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (importing) const AppProgressBar(minHeight: 3),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: AppSearchField(
                              controller: _searchController,
                              hint: '书名、作者、标签',
                              onChanged: (value) {
                                if (_shelfScroll.hasClients) {
                                  _shelfScroll.jumpTo(0);
                                }
                                setState(() => _query = value.trim());
                              },
                            ),
                          ),
                          const SizedBox(width: 6),
                          SizedBox(
                            width: 48,
                            height: 48,
                            child: Badge(
                              isLabelVisible: _filter.active,
                              smallSize: 8,
                              child: IconButton(
                                key: const ValueKey('shelf-filter-button'),
                                tooltip: '筛选',
                                onPressed: _openShelfFilter,
                                style: IconButton.styleFrom(
                                  backgroundColor: _filter.active
                                      ? scheme.primaryContainer
                                      : Theme.of(context).cardColor,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(24),
                                  ),
                                ),
                                icon: Icon(
                                  Icons.filter_list,
                                  size: 20,
                                  color: _filter.active
                                      ? scheme.onPrimaryContainer
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
      ),
      body: Column(
        children: [
          if (!_selectionMode && filter.isEmpty)
            Row(
              children: [
                const SizedBox(width: 16),
                pill(null),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [for (final value in tabs) pill(value)],
                    ),
                  ),
                ),
                if (_customView && MediaQuery.sizeOf(context).width < 360)
                  IconButton(
                    tooltip: '设置筛选',
                    onPressed: () => _configureCustomView(allItems),
                    icon: const Icon(Icons.tune),
                  )
                else if (_customView)
                  TextButton.icon(
                    onPressed: () => _configureCustomView(allItems),
                    icon: const Icon(Icons.tune),
                    label: const Text('设置筛选'),
                  ),
                IconButton(
                  tooltip: '展开书架页签',
                  icon: const Icon(Icons.expand_more),
                  onPressed: () {
                    showAppSheet<void>(
                      context: context,
                      builder: (sheetContext) => SheetLayout(
                        maxHeightFactor: .62,
                        header: const SheetHeader(
                          '书架页签',
                          icon: Icons.view_column_outlined,
                        ),
                        body: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            AppMenuItemButton(
                              key: const ValueKey('shelf-tab-group-button'),
                              icon: Icons.tune,
                              label: '页签分组',
                              subtitle: switch (_tabGroup) {
                                'tag' => '标签',
                                'rating' => '评分',
                                'status' => '阅读状态',
                                _ => '分类',
                              },
                              trailing: const Icon(
                                Icons.chevron_right_rounded,
                                size: 20,
                              ),
                              onTap: () {
                                Navigator.pop(sheetContext);
                                unawaited(_chooseTabGroup());
                              },
                            ),
                            const SizedBox(height: 14),
                            const SheetSectionHeader('切换页签'),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final value in <String?>[null, ...tabs])
                                  AppFilterChip(
                                    key: ValueKey(
                                      'shelf-tab-${value ?? '__root__'}',
                                    ),
                                    label: tabLabel(value),
                                    selected: selectedTab == value,
                                    onTap: () {
                                      Navigator.pop(sheetContext);
                                      _selectShelfTab(value);
                                    },
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          Expanded(
            child: items.when(
              loading: () => const _SkeletonGrid(),
              error: (error, stack) => EmptyState(
                icon: Icons.error_outline,
                title: '书架加载失败',
                message: '暂时无法读取书架，请重试。',
                actionLabel: '重试',
                onAction: () => ref.invalidate(shelfItemsProvider),
              ),
              data: (list) => list.isEmpty && _extraPaths.isEmpty
                  ? EmptyState(
                      icon: Icons.auto_stories_outlined,
                      title: '书架空空如也',
                      actionIcon: Icons.add_rounded,
                      message: '导入 EPUB / AZW3 / MOBI / TXT / Markdown，开始阅读之旅',
                      actionLabel: '选择文件（可多选）',
                      onAction: importing
                          ? null
                          : () => ref
                                .read(importControllerProvider.notifier)
                                .importFromPicker(),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) => _BookShelf(
                        availableWidth: constraints.maxWidth,
                        active: widget.active,
                        items: _customView
                            ? list
                                  .where(
                                    (item) =>
                                        (_customCategory.isEmpty ||
                                            categoryUnderPath(
                                              item.book.category?.trim() ?? '',
                                              _customCategory,
                                            )) &&
                                        _customFilter.matches(item.book),
                                  )
                                  .toList()
                            : selectedTab == null
                            ? list
                            : list.where(matchesTab).toList(),
                        customView: _customView || selectedTab != null,
                        extraPaths: _extraPaths,
                        onManageCategory: (category) async {
                          await manageCategory(
                            context,
                            ref,
                            category: category,
                          );
                          await _loadCategories();
                        },
                        controller: _shelfScroll,
                        filter: filter,
                        query: _query,
                        shelfFilter: _filter,
                        onClearFilter: () =>
                            setState(() => _filter = const ShelfFilter()),
                        selectionMode: _selectionMode,
                        selectedBookIds: _selectedBookIds,
                        onToggleSelect: _toggleSelect,
                        onExitSelection: _exitSelection,
                      ),
                    ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: _selectionMode
          ? _SelectionBar(
              count: _selectedBookIds.length,
              busy: _batchBusy,
              onShare: _shareSelected,
              onDelete: _deleteSelected,
              onAddTags: _addTagsSelected,
              onMoveToShelf: _moveSelectedToShelf,
            )
          : null,
    );
  }

  /// 打开筛选弹层；返回 null 表示取消。
  Future<void> _openShelfFilter() async {
    final tags = ref
        .read(tagSummariesProvider)
        .map((t) => t.name)
        .toList(growable: false);
    final result = await showShelfFilterSheet(
      context,
      initial: _filter,
      tags: tags,
    );
    if (result == null || !mounted) return;
    setState(() => _filter = result);
  }

  void _enterSelection() {
    setState(() {
      _selectionMode = true;
      _selectedBookIds.clear();
    });
  }

  void _exitSelection() {
    setState(() {
      _selectionMode = false;
      _selectedBookIds.clear();
      _batchBusy = false;
    });
  }

  void _toggleSelect(ShelfItem item) {
    setState(() {
      if (!_selectedBookIds.add(item.book.id)) {
        _selectedBookIds.remove(item.book.id);
      }
    });
  }

  List<ShelfItem> _selectedItems() {
    final all = ref.read(shelfItemsProvider).valueOrNull ?? const <ShelfItem>[];
    return [
      for (final item in all)
        if (_selectedBookIds.contains(item.book.id)) item,
    ];
  }

  Future<void> _shareSelected() async {
    final selected = _selectedItems();
    if (selected.isEmpty || _batchBusy) return;
    await shareOrExportBooks(context, ref, [
      for (final item in selected) item.book,
    ]);
  }

  Future<void> _deleteSelected() async {
    final selected = _selectedItems();
    if (selected.isEmpty || _batchBusy) return;
    final choice = await showBatchDeleteDialog(context, count: selected.length);
    if (choice == null || !mounted) return;
    setState(() => _batchBusy = true);
    final messenger = ScaffoldMessenger.of(context);
    var deleted = 0;
    var failed = 0;
    try {
      final repo = await ref.read(bookRepositoryProvider.future);
      final deleteAll = choice == BatchDeleteMode.all;
      for (final item in selected) {
        try {
          await repo.deleteBook(item.book.id, deleteAnnotations: deleteAll);
          deleted++;
          // 仅「删除全部」清理云端分片/书源/封面；保留笔记时保留云端分片。
          if (deleteAll) {
            try {
              final sync = await ref.read(syncRepositoryProvider.future);
              await sync.deleteCloudBook(
                item.book.id,
                fileSha256: item.book.fileSha256,
              );
            } catch (_) {
              // 云端清理失败不影响本地删除，下次同步墓碑会再试。
            }
          }
        } catch (_) {
          failed++;
        }
      }
      if (!mounted) return;
      _exitSelection();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            failed == 0 ? '已删除 $deleted 本书' : '已删除 $deleted 本，$failed 本失败',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  Future<void> _addTagsSelected() async {
    final selected = _selectedItems();
    if (selected.isEmpty || _batchBusy) return;
    final knownTags = ref
        .read(tagSummariesProvider)
        .map((t) => t.name)
        .toList(growable: false);
    final tags = await showBatchTagSheet(
      context,
      count: selected.length,
      knownTags: knownTags,
    );
    if (tags == null || tags.isEmpty || !mounted) return;
    setState(() => _batchBusy = true);
    final messenger = ScaffoldMessenger.of(context);
    var updated = 0;
    var failed = 0;
    try {
      final repo = await ref.read(bookRepositoryProvider.future);
      for (final item in selected) {
        final merged = [...item.book.tags];
        for (final tag in tags) {
          if (!merged.contains(tag)) merged.add(tag);
        }
        try {
          await repo.setPersonalization(item.book.id, tags: merged);
          updated++;
        } catch (_) {
          failed++;
        }
      }
      for (final tag in tags) {
        await ref.read(tagLibraryControllerProvider.notifier).add(tag);
      }
      if (!mounted) return;
      _exitSelection();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            failed == 0
                ? '已为 $updated 本书添加标签：${tags.join('、')}'
                : '已更新 $updated 本，$failed 本失败',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  Future<void> _moveSelectedToShelf() async {
    final selected = _selectedItems();
    if (selected.isEmpty || _batchBusy) return;
    final all = ref.read(shelfItemsProvider).valueOrNull ?? const <ShelfItem>[];
    final target = await showBatchShelfSheet(
      context,
      count: selected.length,
      shelves: shelfCategories(all),
    );
    if (target == null || !mounted) return;
    setState(() => _batchBusy = true);
    final messenger = ScaffoldMessenger.of(context);
    var updated = 0;
    var failed = 0;
    try {
      final repo = await ref.read(bookRepositoryProvider.future);
      for (final item in selected) {
        try {
          await repo.setPersonalization(item.book.id, category: target);
          updated++;
        } catch (_) {
          failed++;
        }
      }
      if (!mounted) return;
      _exitSelection();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            failed == 0
                ? (target.isEmpty
                      ? '已把 $updated 本书移出分组'
                      : '已把 $updated 本书添加到「$target」')
                : '已更新 $updated 本，$failed 本失败',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }
}

/// 书架内容：顶部「最近在读」竖排架 + 分类和书混排的一屏。
///
/// 竖排架可以收起（默认显示，偏好落 prefs）；收起后留一行小入口，
/// 避免用户收起后找不到恢复的地方。竖排架只显示打开过的书，
/// 一本都没读过时整段不出现。
class _BookShelf extends ConsumerWidget {
  const _BookShelf({
    required this.availableWidth,
    required this.active,
    required this.items,
    required this.customView,
    required this.extraPaths,
    required this.onManageCategory,
    required this.controller,
    required this.filter,
    required this.query,
    required this.shelfFilter,
    required this.onClearFilter,
    required this.selectionMode,
    required this.selectedBookIds,
    required this.onToggleSelect,
    required this.onExitSelection,
  });

  final List<ShelfItem> items;
  final double availableWidth;
  final bool active;
  final bool customView;
  final List<String> extraPaths;
  final ValueChanged<String> onManageCategory;

  /// 首屏 / 分类共用的滚动位（ShelfPage 持有：分类切换时记忆 / 恢复位置）。
  final ScrollController controller;

  /// 正在看的分类（'' = 书架首屏：分类格 + 没有分类的书）。
  final String filter;

  /// 书架搜索词（空 = 不搜索；搜索时只摆命中的书，不摆分类）。
  final String query;

  /// 星级 / 标签筛选（与搜索叠加）。
  final ShelfFilter shelfFilter;

  /// 清除筛选条件。
  final VoidCallback onClearFilter;

  /// 多选模式。
  final bool selectionMode;

  /// 已选中的书籍 id。
  final Set<String> selectedBookIds;

  /// 切换一本书的选中状态。
  final ValueChanged<ShelfItem> onToggleSelect;

  /// 退出多选。
  final VoidCallback onExitSelection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewMode = ref.watch(shelfViewModeControllerProvider);
    final prefs = ref.watch(shelfPrefsControllerProvider);
    final sorted = sortShelfItems(
      items,
      field: prefs.sortField,
      ascending: prefs.sortAscending,
    );
    // 多选只在「当前目录」里选：根目录 = 没有分类的书；分类里 = 该分类的书。
    final selectionScoped = customView
        ? sorted
        : filter == kFavoritesShelf
        ? sorted.where((i) => i.book.isFavorite).toList()
        : filter.isEmpty
        ? rootShelfItems(sorted)
        : filterShelfByCategory(sorted, filter);
    final scoped = selectionMode
        ? selectionScoped
        : (filter == kFavoritesShelf
              ? sorted.where((i) => i.book.isFavorite).toList()
              : filter.isEmpty
              ? sorted
              : sorted
                    .where(
                      (item) => categoryUnderPath(
                        item.book.category?.trim() ?? '',
                        filter,
                      ),
                    )
                    .toList());
    final searching = query.isNotEmpty;
    final filtering = shelfFilter.active;
    // 筛选、搜索或多选时压平成书格：分类卡不参与筛选结果，多选时
    // 也直接铺开所有书（分类里的书也能一起选）。
    final flatMode =
        searching ||
        filtering ||
        selectionMode ||
        customView ||
        filter == kFavoritesShelf ||
        viewMode == ShelfViewMode.spine;
    final lowerQuery = query.toLowerCase();
    final matches = <ShelfItem>[
      for (final item in scoped)
        if ((!searching ||
                item.book.title.toLowerCase().contains(lowerQuery) ||
                (item.book.author ?? '').toLowerCase().contains(lowerQuery) ||
                item.book.tags.any(
                  (tag) => tag.toLowerCase().contains(lowerQuery),
                )) &&
            shelfFilter.matches(item.book))
          item,
    ];
    // 首屏是「分类格 + 没有分类的书」混排；点进分类后只摆这个分类的书。
    final cells = flatMode
        ? <ShelfCell>[for (final book in matches) ShelfBookCell(book)]
        : filter.isEmpty
        ? shelfCells(sorted, extraPaths: extraPaths)
        : shelfCells(sorted, parent: filter, extraPaths: extraPaths);
    // 「最近在读」只在书架首屏、且没在搜索 / 筛选时出现。
    // 展示几本按屏幕宽度算：能摆几本摆几本，放不满时整排居中。
    final recent = !flatMode && filter.isEmpty
        ? recentShelfVisibleItems(recentlyReadItems(items), availableWidth)
        : const <ShelfItem>[];
    final recentVisible = ref.watch(recentShelfVisibleProvider);
    final hasRecent = recent.isNotEmpty;
    // 一格多宽按屏宽算：默认手机上 3 个一行、平板自动加列；书架设置里
    // 也可以固定成 3/4/5 格。
    final columns = shelfColumns(availableWidth - 32, columns: prefs.columns);

    return PopScope(
      // 多选时系统返回键先退出多选；分类里再退回首屏。
      canPop: !active || (!selectionMode && filter.isEmpty),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !active) return;
        if (selectionMode) {
          onExitSelection();
        } else {
          ref
              .read(shelfCategoryFilterProvider.notifier)
              .set(parentCategoryOf(filter));
        }
      },
      child: CustomScrollView(
        key: const PageStorageKey('shelf-scroll'),
        controller: controller,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          if ((searching || filtering) && matches.isNotEmpty && !selectionMode)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '找到 ${matches.length} 本书',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                    if (filtering)
                      TextButton.icon(
                        key: const ValueKey('shelf-filter-clear'),
                        onPressed: onClearFilter,
                        icon: const Icon(Icons.close, size: 16),
                        label: const Text('清除筛选'),
                      ),
                  ],
                ),
              ),
            ),
          if (hasRecent)
            SliverToBoxAdapter(
              // 独立图层：竖向滚动时最近在读整条只需要平移，不必每帧重画
              // 书脊渐变 / 投影（书多时这是滑动掉帧的来源之一）。
              child: RepaintBoundary(
                child: recentVisible
                    ? RecentShelf(
                        items: recent,
                        onOpen: (book) => _openBook(
                          context,
                          ref,
                          book.id,
                          kind: BookLaunchKind.spine,
                          coverPath: book.coverPath,
                        ),
                        onManage: (book) => _manageBook(context, ref, book),
                        onHide: () => ref
                            .read(recentShelfVisibleProvider.notifier)
                            .set(false),
                      )
                    : CollapsedRecentShelf(
                        count: recent.length,
                        onShow: () => ref
                            .read(recentShelfVisibleProvider.notifier)
                            .set(true),
                      ),
              ),
            ),
          if (flatMode && matches.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(32, 40, 32, 96),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        filtering ? Icons.filter_alt_off : Icons.search_off,
                        size: 40,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        searching && filtering
                            ? '没有找到同时符合搜索与筛选的书'
                            : searching
                            ? '没有找到「$query」'
                            : '没有符合筛选条件的书',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (filtering) ...[
                        const SizedBox(height: 8),
                        TextButton.icon(
                          key: const ValueKey('shelf-filter-clear'),
                          onPressed: onClearFilter,
                          icon: const Icon(Icons.refresh, size: 18),
                          label: const Text('清除筛选'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(16, hasRecent ? 8 : 16, 16, 96),
              sliver: ShelfFlow(
                cells: cells,
                mode: viewMode,
                columns: columns,
                coverRadius: prefs.coverRadius.toDouble(),
                plankStyle: prefs.plankStyle,
                showProgress: prefs.showGridProgress,
                showTitle: prefs.showGridTitle,
                showSpineTitle: prefs.showSpineTitle,
                showRating: prefs.showRating,
                showTags: prefs.showTags,
                showDescription: prefs.showDescription,
                descriptionLines: prefs.descriptionLines,
                showReview: prefs.showReview,
                reviewLines: prefs.reviewLines,
                selectionMode: selectionMode,
                selectedBookIds: selectedBookIds,
                onToggleSelect: onToggleSelect,
                onOpenBook: (item) => _openBook(
                  context,
                  ref,
                  item.book.id,
                  kind: viewMode == ShelfViewMode.spine
                      ? BookLaunchKind.shelfSpine
                      : BookLaunchKind.card,
                  coverPath: item.book.coverPath,
                ),
                onManageBook: (item) => _manageBook(context, ref, item.book),
                onManageCategory: (category) {
                  if (category != kFavoritesShelf) onManageCategory(category);
                },
                onOpenCategory: (category) => ref
                    .read(shelfCategoryFilterProvider.notifier)
                    .set(category),
              ),
            ),
        ],
      ),
    );
  }

  /// 长按书籍：先弹操作菜单（继续阅读 / 编辑信息 / 覆盖导入 / 置顶 / 删除），
  /// 编辑进书籍详情页，删除走「笔记处置」确认。
  Future<void> _manageBook(
    BuildContext context,
    WidgetRef ref,
    Book book,
  ) async {
    final action = await showBookActionsSheet(context, book: book);
    if (action == null || !context.mounted) return;
    switch (action) {
      case BookShelfAction.continueReading:
        if (context.mounted) _openBook(context, ref, book.id);
      case BookShelfAction.edit:
        if (context.mounted) {
          unawaited(context.push(bookDetailPath(book.id)));
        }
      case BookShelfAction.doubanCover:
        await showDoubanCoverSheet(context, ref, book);
      case BookShelfAction.localCover:
        await showLocalCoverPicker(context, ref, book);
      case BookShelfAction.overwriteImport:
        await startOverwriteImport(context, ref, book);
      case BookShelfAction.exportData:
        await exportBookReadingData(context, ref, book);
      case BookShelfAction.importData:
        await importBookReadingData(context, ref, book);
      case BookShelfAction.moveToShelf:
        final repo = await ref.read(bookRepositoryProvider.future);
        final shelf = await repo.watchShelf().first;
        if (!context.mounted) return;
        final target = await showMoveToShelfSheet(
          context,
          book: book,
          shelves: shelfCategories(shelf),
        );
        if (target == null || !context.mounted) return;
        await repo.setPersonalization(
          book.id,
          // 空串 = 清除分类；null 现在表示「不改」，不能用来移出书架。
          category: target.isEmpty ? '' : target,
        );
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(target.isEmpty ? '已移出书架' : '已移动到「$target」')),
        );
      case BookShelfAction.shareBook:
        await shareOrExportBooks(context, ref, [book]);
      case BookShelfAction.favorite:
        final repo = await ref.read(bookRepositoryProvider.future);
        await repo.setFavorite(book.id, !book.isFavorite);
      case BookShelfAction.pin:
        final repo = await ref.read(bookRepositoryProvider.future);
        await repo.setPinned(book.id, book.pinnedAt == null);
      case BookShelfAction.clearCache:
        // 清缓存 = 先确保书源文件在同步库（没备份就立即上传），再删本地。
        // 正文/进度/标注都在数据库里，阅读不受影响；下次打开自动拉回文件。
        // 封面保留（清缓存不动封面，删除书时才删封面）。
        final sync = await ref.read(syncRepositoryProvider.future);
        final f = File(book.filePath);
        final hadLocal = await f.exists();
        final cleared = await sync.clearLocalBookCache(book.id);
        if (!context.mounted) return;
        if (!cleared) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('同步库中没有这本书的备份，清除失败')));
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(hadLocal ? '已清除本地缓存，阅读时会自动从同步库拉回' : '本地缓存已是清除状态'),
          ),
        );
      case BookShelfAction.delete:
        await confirmDeleteBook(context, ref, book: book);
    }
  }

  void _openBook(
    BuildContext context,
    WidgetRef ref,
    String bookId, {
    BookLaunchKind kind = BookLaunchKind.card,
    String? coverPath,
  }) {
    // 打开书：更新 last_opened_at（异步落库），并进入阅读器占位页。
    unawaited(
      ref
          .read(bookRepositoryProvider.future)
          .then((r) => r.touchOpened(bookId)),
    );
    // 从分类里打开书：阅读器退出后保留当前分类筛选，回到该分类页。
    // extra 带上来源：阅读路由据此播放「书封从书架升起」的转场。
    unawaited(
      context.push(
        readerPath(bookId),
        extra: BookLaunch(
          bookId: bookId,
          kind: kind,
          // 点击瞬间的位置兜底（正常退出时用书架的实时位置）
          rect: BookCoverRegistry.spotOf(kind, bookId)?.rect,
          coverPath: coverPath,
          radius: kind == BookLaunchKind.card ? 12 : 2.5,
        ),
      ),
    );
  }
}

/// 多选底部操作条：删除 / 加标签 / 移动到分组。
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.count,
    required this.busy,
    required this.onDelete,
    required this.onShare,
    required this.onAddTags,
    required this.onMoveToShelf,
  });

  final int count;
  final bool busy;
  final VoidCallback onDelete;
  final VoidCallback onShare;
  final VoidCallback onAddTags;
  final VoidCallback onMoveToShelf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = count > 0 && !busy;
    Widget action({
      required Key key,
      required IconData icon,
      required String label,
      required VoidCallback onPressed,
      Color? color,
    }) {
      return Expanded(
        child: TextButton(
          key: key,
          onPressed: enabled ? onPressed : null,
          style: TextButton.styleFrom(
            foregroundColor: color,
            padding: const EdgeInsets.symmetric(vertical: 8),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22),
              const SizedBox(height: 3),
              Text(label, style: const TextStyle(fontSize: 12)),
            ],
          ),
        ),
      );
    }

    return Material(
      color: scheme.surface,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 62,
          child: busy
              ? const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                )
              : Row(
                  children: [
                    action(
                      key: const ValueKey('batch-share-button'),
                      icon: Icons.share_outlined,
                      label: '分享',
                      onPressed: onShare,
                    ),
                    action(
                      key: const ValueKey('batch-delete-button'),
                      icon: Icons.delete_outline,
                      label: '删除',
                      color: scheme.error,
                      onPressed: onDelete,
                    ),
                    action(
                      key: const ValueKey('batch-tag-button'),
                      icon: Icons.sell_outlined,
                      label: '加标签',
                      onPressed: onAddTags,
                    ),
                    action(
                      key: const ValueKey('batch-shelf-button'),
                      icon: Icons.folder_outlined,
                      label: '分组',
                      onPressed: onMoveToShelf,
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _SkeletonGrid extends StatelessWidget {
  const _SkeletonGrid();

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      padding: const EdgeInsets.all(16),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 0.72,
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
      ),
      itemCount: 9,
      itemBuilder: (context, index) => const SkeletonBox(
        width: double.infinity,
        height: double.infinity,
        borderRadius: 12,
      ),
    );
  }
}

/// 当前生效的筛选分类：选中项已不存在（被改名/删光）时回退到首屏。
String _effectiveCategory(String raw, List<String> categories) {
  if (raw.isEmpty) return '';
  return categories.any((c) => c == raw || c.startsWith('$raw/')) ? raw : '';
}
