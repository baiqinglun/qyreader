/// 双书对照阅读：两本书并排（宽屏）/ 上下（窄屏）各自独立翻页。
///
/// 入口在阅读页顶栏「更多 → 双书对照」；推入本页后当前书在左（上），
/// 另一本书经选书弹层挑选，可随时「换书」。每个窗格是独立的
/// [NativeReaderView]：各自的章节源、图片库、进度落库与阅读会话计时；
/// 不提供选区/标注/朗读（那些跟主阅读页走），拖中间分隔条可调两侧比例。
/// 页面自身用 suppress 盖住全局听书悬浮条。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Locator;
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/providers.dart';
import '../../../app/router.dart' show readerPath;
import '../../../core/locator.dart';
import '../../../core/widgets/app_menu.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../domain/entities/book.dart';
import '../../../domain/repositories/progress_repository.dart';
import '../../home/widgets/global_tts_bar.dart';
import '../../shelf/shelf_controller.dart';
import '../../stats/stats_prefs.dart';
import '../native/native_chapter_source.dart';
import '../native/native_images.dart';
import '../native/native_reader_view.dart';
import '../page_layout.dart';
import '../reader_controller.dart' show pickInitialLocator;
import '../reader_settings.dart';
import '../reading_session_tracker.dart';

/// 双书对照阅读页。
class ParallelReadPage extends ConsumerStatefulWidget {
  /// 构造（[initialOtherBookId] 为空时首帧自动弹选书）。
  const ParallelReadPage({
    required this.primaryBookId,
    this.initialOtherBookId,
    super.key,
  });

  /// 主书（阅读页当前这本书）。
  final String primaryBookId;

  /// 对照书的初始 id。
  final String? initialOtherBookId;

  @override
  ConsumerState<ParallelReadPage> createState() => _ParallelReadPageState();
}

class _ParallelReadPageState extends ConsumerState<ParallelReadPage> {
  /// 左（上）侧占比 0.22..0.78。
  double _fraction = 0.5;

  String _otherId = '';

  @override
  void initState() {
    super.initState();
    _otherId = widget.initialOtherBookId ?? '';
    TtsBarOverlay.suppress();
    if (_otherId.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_pickOther());
      });
    }
  }

  @override
  void dispose() {
    TtsBarOverlay.unsuppress();
    super.dispose();
  }

  Future<void> _pickOther() async {
    final picked = await showParallelBookPicker(
      context,
      ref,
      exclude: {widget.primaryBookId, if (_otherId.isNotEmpty) _otherId},
    );
    if (!mounted) return;
    if (picked == null) {
      // 从没选过对照书就取消：留在本页没有意义，返回阅读页。
      if (_otherId.isEmpty) context.pop();
      return;
    }
    setState(() => _otherId = picked);
  }

  void _onDividerDrag(DragUpdateDetails d, Axis axis) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final size = axis == Axis.horizontal ? box.size.width : box.size.height;
    if (size <= 0) return;
    final local = axis == Axis.horizontal ? d.localPosition.dx : d.localPosition.dy;
    setState(() {
      _fraction = (local / size).clamp(0.22, 0.78);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(readingSettingsControllerProvider).theme;
    return Scaffold(
      backgroundColor: theme.background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final horizontal = box.maxWidth >= 700;
            final left = (_fraction * 100).round();
            final divider = _PaneDivider(
              key: const ValueKey('parallel-divider'),
              horizontal: horizontal,
              onDrag: _onDividerDrag,
            );
            final primary = _Pane(
              bookId: widget.primaryBookId,
              onSwitch: null,
            );
            final other = _Pane(
              key: ValueKey('pane-other-$_otherId'),
              bookId: _otherId,
              onSwitch: _pickOther,
            );
            if (horizontal) {
              return Row(
                children: [
                  Expanded(flex: left, child: primary),
                  divider,
                  Expanded(flex: 100 - left, child: other),
                ],
              );
            }
            return Column(
              children: [
                Expanded(flex: left, child: primary),
                divider,
                Expanded(flex: 100 - left, child: other),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 可拖动的分隔条：细线 + 中央把手。
class _PaneDivider extends StatelessWidget {
  const _PaneDivider({
    super.key,
    required this.horizontal,
    required this.onDrag,
  });

  final bool horizontal;
  final void Function(DragUpdateDetails, Axis) onDrag;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final axis = horizontal ? Axis.horizontal : Axis.vertical;
    final child = Container(
      width: horizontal ? 12 : double.infinity,
      height: horizontal ? double.infinity : 12,
      color: theme.dividerColor.withValues(alpha: 0.35),
      alignment: Alignment.center,
      child: Container(
        width: horizontal ? 3 : 34,
        height: horizontal ? 34 : 3,
        decoration: BoxDecoration(
          color: theme.colorScheme.outline.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: horizontal
          ? (d) => onDrag(d, axis)
          : null,
      onVerticalDragUpdate: horizontal ? null : (d) => onDrag(d, axis),
      child: child,
    );
  }
}

/// 对照阅读的一个窗格：独立装书、独立进度、独立计时。
class _Pane extends ConsumerStatefulWidget {
  const _Pane({super.key, required this.bookId, required this.onSwitch});

  /// 书籍 id（空 = 还没选对照书）。
  final String bookId;

  /// 「换书」回调（null = 不显示换书按钮，即主书窗格）。
  final Future<void> Function()? onSwitch;

  @override
  ConsumerState<_Pane> createState() => _PaneState();
}

class _PaneState extends ConsumerState<_Pane> {
  Book? _book;
  String? _error;

  Locator? _startLocator;
  bool _initialised = false;
  int _initChapter = 0;
  int _initOffset = 0;

  double _bookPercent = 0;
  int _page = 0;
  int _pages = 0;

  ReadingSessionTracker? _tracker;
  Timer? _saveDebounce;
  Locator? _lastLocator;

  /// dispose 后不再碰 ref：进度仓储在装载时缓存住。
  ProgressRepository? _progressRepo;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (widget.bookId.isEmpty) return;
    try {
      final bookRepo = await ref.read(bookRepositoryProvider.future);
      final book = await bookRepo.getById(widget.bookId);
      if (!mounted) return;
      if (book == null) {
        setState(() => _error = '书籍不存在或已被删除');
        return;
      }
      await bookRepo.touchOpened(widget.bookId);
      final progressRepo = await ref.read(progressRepositoryProvider.future);
      _progressRepo = progressRepo;
      final progress = await progressRepo.getProgress(widget.bookId);
      if (!mounted) return;
      setState(() {
        _book = book;
        _startLocator = pickInitialLocator(progress);
      });
      // 阅读会话计时：对照窗格在前台就算在读（页内没有听书）。
      try {
        final statsRepo = await ref
            .read(statsRepositoryProvider.future)
            .timeout(const Duration(seconds: 4));
        final prefs = await SharedPreferences.getInstance();
        final cap = prefs.getInt(kPageCapPrefsKey) ?? kDefaultPageCapMinutes;
        _tracker = ReadingSessionTracker(
          repository: statsRepo,
          bookId: widget.bookId,
          wordCount: book.wordCount,
          pageCapMinutes: cap,
        )..start();
      } catch (_) {
        // 统计不可用不影响对照阅读
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    final locator = _lastLocator;
    if (locator != null) {
      unawaited(_saveNow(locator));
    }
    final tracker = _tracker;
    _tracker = null;
    if (tracker != null) {
      unawaited(tracker.flush());
      tracker.dispose();
    }
    super.dispose();
  }

  void _onPosition(NativePosition p) {
    final book = _book;
    if (book == null || !mounted) return;
    final chapters = ref
        .read(nativeChaptersProvider(NativeChaptersKey.of(book)))
        .value;
    final href =
        chapters != null &&
            p.chapterIndex >= 0 &&
            p.chapterIndex < chapters.length
        ? chapters[p.chapterIndex].href
        : null;
    final locator = Locator(
      href: href,
      chapterIndex: p.chapterIndex,
      offset: p.offset,
      page: p.page,
      pages: p.pages,
      percent: p.percent,
      pos: p.percent,
    );
    _lastLocator = locator;
    _tracker?.onPercent(p.percent);
    setState(() {
      _bookPercent = p.percent;
      _page = p.page;
      _pages = p.pages;
    });
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 800), () {
      unawaited(_saveNow(locator));
    });
  }

  Future<void> _saveNow(Locator locator) async {
    final repo = _progressRepo;
    if (repo == null) return;
    try {
      final percent = (locator.percent ?? locator.pos ?? 0.0)
          .toDouble()
          .clamp(0.0, 1.0);
      await repo.saveProgress(
        bookId: widget.bookId,
        locator: locatorToJson(locator),
        percent: percent,
      );
    } catch (_) {
      // 落库失败不打断阅读
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.bookId.isEmpty) {
      return _PaneMessage(
        icon: Icons.view_column_outlined,
        text: '还没选择对照书籍',
        action: widget.onSwitch == null
            ? null
            : (label: '选择书籍', onTap: () => unawaited(widget.onSwitch!())),
      );
    }
    final book = _book;
    if (_error != null) {
      return _PaneMessage(icon: Icons.error_outline, text: _error!);
    }
    if (book == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final settings = ref.watch(readingSettingsControllerProvider);
    final theme = settings.theme;
    final pageLayout = ref.watch(pageLayoutControllerProvider);
    final key = NativeChaptersKey.of(book);
    final chaptersAsync = ref.watch(nativeChaptersProvider(key));
    final imagesAsync = ref.watch(nativeImageLibraryProvider(key));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: theme.chromeSurface,
          child: SizedBox(
            height: 40,
            child: Row(
              children: [
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    book.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.chromeForeground,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  _pages > 0 ? '$_page/$_pages' : '',
                  style: TextStyle(
                    color: theme.chromeForeground.withValues(alpha: 0.6),
                    fontSize: 12,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: '打开整本书',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => unawaited(context.push(readerPath(book.id))),
                  icon: Icon(
                    Icons.open_in_new_rounded,
                    size: 18,
                    color: theme.chromeForeground,
                  ),
                ),
                if (widget.onSwitch != null)
                  IconButton(
                    tooltip: '换一本书',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => unawaited(widget.onSwitch!()),
                    icon: Icon(
                      Icons.swap_horiz_rounded,
                      size: 18,
                      color: theme.chromeForeground,
                    ),
                  ),
                const SizedBox(width: 4),
              ],
            ),
          ),
        ),
        Expanded(
          child: chaptersAsync.when(
            loading: () => const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            error: (e, _) => _PaneMessage(
              icon: Icons.error_outline,
              text: '正文解析失败：$e',
              action: (
                label: '重新加载',
                onTap: () =>
                    ref.invalidate(nativeChaptersProvider(key)),
              ),
            ),
            data: (chapters) {
              if (!_initialised) {
                _initialised = true;
                _initChapter = nativeInitialChapterIndex(chapters, _startLocator);
                _initOffset = (_startLocator?.offset ?? 0).clamp(0, 1 << 30);
              }
              return NativeReaderView(
                chapters: chapters,
                images: imagesAsync.value,
                settings: settings,
                pageLayout: pageLayout,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                theme: theme,
                bookPercent: _bookPercent.clamp(0.0, 1.0),
                initialChapterIndex: _initChapter,
                initialOffset: _initOffset,
                onPosition: _onPosition,
                onCenterTap: () {},
              );
            },
          ),
        ),
      ],
    );
  }
}

typedef _PaneAction = ({String label, VoidCallback onTap});

/// 窗格的占位/错误态。
class _PaneMessage extends StatelessWidget {
  const _PaneMessage({required this.icon, required this.text, this.action});

  final IconData icon;
  final String text;
  final _PaneAction? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: theme.colorScheme.outline),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                fontSize: 13,
              ),
            ),
          ),
          if (action != null) ...[
            const SizedBox(height: 10),
            TextButton(onPressed: action!.onTap, child: Text(action!.label)),
          ],
        ],
      ),
    );
  }
}

/// 对照选书弹层：书架里挑一本（排除已在两侧的书）。
Future<String?> showParallelBookPicker(
  BuildContext context,
  WidgetRef ref, {
  required Set<String> exclude,
}) {
  return showAppSheet<String?>(
    context: context,
    builder: (sheetContext) => Consumer(
      builder: (context, sheetRef, _) {
        final items = sheetRef.watch(shelfItemsProvider).valueOrNull ?? const [];
        final candidates = items
            .where((item) => !exclude.contains(item.book.id))
            .toList();
        return SheetLayout(
          maxHeightFactor: .78,
          header: const SheetHeader('选择对照书籍', icon: Icons.view_column_outlined),
          bodyPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          body: candidates.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: Text(
                      '书架里没有其它书可以对照',
                      style: TextStyle(
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in candidates)
                      AppMenuItemButton(
                        key: ValueKey('parallel-pick-${item.book.id}'),
                        label: item.book.title,
                        subtitle: (item.book.author ?? '').trim().isEmpty
                            ? null
                            : item.book.author,
                        onTap: () => Navigator.of(sheetContext).pop(item.book.id),
                      ),
                  ],
                ),
        );
      },
    ),
  );
}
