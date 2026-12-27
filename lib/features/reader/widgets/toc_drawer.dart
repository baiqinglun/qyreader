/// 目录抽屉：目录 / 书签 / 标注三 Tab，打开时定位并高亮当前章。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app/theme/motion.dart';
import '../../../app/theme/reading_theme.dart';
import '../../../core/locator.dart';
import '../../../domain/entities/annotation.dart';
import '../../../domain/entities/book.dart';
import '../../../domain/entities/bookmark.dart';
import 'annotation_tab.dart';

const _listPadding = 8.0;

/// 目录抽屉。
class TocDrawer extends StatelessWidget {
  const TocDrawer({
    required this.open,
    required this.theme,
    required this.chapters,
    required this.currentHref,
    required this.currentChapterIndex,
    required this.bookmarks,
    required this.annotations,
    required this.onDismiss,
    required this.onChapter,
    required this.onGotoLocator,
    required this.onGotoAnnotation,
    required this.onDeleteBookmark,
    required this.onDeleteAnnotation,
    required this.onEditNote,
    required this.onExport,
    this.unlocatedIds = const <String>{},
    this.onAutoLocate,
    this.onManualLocate,
    this.bookTitle = '',
    this.author = '',
    super.key,
  });

  /// 是否展开。
  final bool open;

  /// 阅读主题（配色跟随）。
  final ReadingTheme theme;

  /// 章节列表。
  final List<BookChapter> chapters;

  /// 当前标题按原目录序号定位，路径用于校验及兼容旧进度。
  final String? currentHref;
  final int? currentChapterIndex;

  /// 书签列表。
  final List<Bookmark> bookmarks;

  /// 标注列表。
  final List<Annotation> annotations;

  /// 点击遮罩关闭。
  final VoidCallback onDismiss;

  /// 点击章节跳转。
  final ValueChanged<BookChapter> onChapter;

  /// 跳转到书签 locator（会改变阅读进度）。
  final void Function(String locatorJson) onGotoLocator;

  /// 跳转到标注 locator（挂起进度，等用户选择是否设为进度）。
  final void Function(String locatorJson) onGotoAnnotation;

  /// 删除书签。
  final void Function(String id) onDeleteBookmark;

  /// 删除标注。
  final void Function(String id) onDeleteAnnotation;

  /// 给标注添加/编辑想法。
  final void Function(Annotation annotation) onEditNote;

  /// 导出 Markdown。
  final VoidCallback onExport;

  /// 未定位标注 id / 自动定位 / 手动定位。
  final Set<String> unlocatedIds;
  final void Function(Annotation annotation)? onAutoLocate;
  final void Function(Annotation annotation)? onManualLocate;

  /// 书名 / 作者（标注卡片式分享用）。
  final String bookTitle;
  final String author;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: context.motion.standard,
      child: open
          ? Stack(
              key: const ValueKey('toc-open'),
              children: [
                // 遮罩
                Positioned.fill(
                  child: GestureDetector(
                    onTap: onDismiss,
                    child: ColoredBox(
                      color: Colors.black.withValues(alpha: 0.4),
                    ),
                  ),
                ),
                // 面板
                Positioned(
                  top: 0,
                  bottom: 0,
                  left: 0,
                  width: MediaQuery.sizeOf(context).width * 0.82,
                  child: _Panel(
                    theme: theme,
                    chapters: chapters,
                    currentHref: currentHref,
                    currentChapterIndex: currentChapterIndex,
                    bookmarks: bookmarks,
                    annotations: annotations,
                    onDismiss: onDismiss,
                    onChapter: onChapter,
                    onGotoLocator: onGotoLocator,
                    onGotoAnnotation: onGotoAnnotation,
                    onDeleteBookmark: onDeleteBookmark,
                    onDeleteAnnotation: onDeleteAnnotation,
                    onEditNote: onEditNote,
                    onExport: onExport,
                    unlocatedIds: unlocatedIds,
                    onAutoLocate: onAutoLocate,
                    onManualLocate: onManualLocate,
                    bookTitle: bookTitle,
                    author: author,
                  ),
                ),
              ],
            )
          : const SizedBox.shrink(key: ValueKey('toc-closed')),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({
    required this.theme,
    required this.chapters,
    required this.currentHref,
    required this.currentChapterIndex,
    required this.bookmarks,
    required this.annotations,
    required this.onDismiss,
    required this.onChapter,
    required this.onGotoLocator,
    required this.onGotoAnnotation,
    required this.onDeleteBookmark,
    required this.onDeleteAnnotation,
    required this.onEditNote,
    required this.onExport,
    required this.bookTitle,
    required this.author,
    this.unlocatedIds = const <String>{},
    this.onAutoLocate,
    this.onManualLocate,
  });

  final ReadingTheme theme;
  final List<BookChapter> chapters;
  final String? currentHref;
  final int? currentChapterIndex;
  final List<Bookmark> bookmarks;
  final List<Annotation> annotations;
  final VoidCallback onDismiss;
  final ValueChanged<BookChapter> onChapter;
  final void Function(String locatorJson) onGotoLocator;
  final void Function(String locatorJson) onGotoAnnotation;
  final void Function(String id) onDeleteBookmark;
  final void Function(String id) onDeleteAnnotation;
  final void Function(Annotation annotation) onEditNote;
  final VoidCallback onExport;
  final Set<String> unlocatedIds;
  final void Function(Annotation annotation)? onAutoLocate;
  final void Function(Annotation annotation)? onManualLocate;

  /// 书名 / 作者（标注卡片式分享用）。
  final String bookTitle;
  final String author;

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return Material(
      color: theme.chromeSurface,
      child: Padding(
        padding: EdgeInsets.fromLTRB(0, padding.top, 0, padding.bottom),
        child: DefaultTabController(
          length: 3,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const SizedBox(width: 16),
                  Text(
                    '目录',
                    style: TextStyle(
                      color: theme.chromeForeground,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '关闭目录',
                    onPressed: onDismiss,
                    icon: Icon(Icons.close, color: theme.chromeForeground),
                  ),
                ],
              ),
              TabBar(
                labelColor: theme.accent,
                unselectedLabelColor: theme.chromeForeground.withValues(
                  alpha: 0.6,
                ),
                indicatorColor: theme.accent,
                tabs: const [
                  Tab(text: '目录'),
                  Tab(text: '书签'),
                  Tab(text: '标注'),
                ],
              ),
              Divider(
                height: 1,
                color: theme.chromeForeground.withValues(alpha: 0.1),
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    _buildToc(),
                    _buildBookmarks(),
                    _buildAnnotations(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildToc() {
    if (chapters.isEmpty) {
      return Center(
        child: Text(
          '本书没有目录信息',
          style: TextStyle(color: theme.chromeForeground),
        ),
      );
    }
    final href = currentHref;
    final hasHref = href != null && href.isNotEmpty;
    var current = chapters.indexWhere(
      (c) => c.idx == currentChapterIndex && (!hasHref || c.href == href),
    );
    if (current < 0 && hasHref) {
      current = chapters.indexWhere((c) => c.href == href);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // 单行标题按系统字号计算行高。直接从目标偏移构建，长目录也无需逐项测量。
        final extent = math.max(
          48.0,
          (MediaQuery.textScalerOf(context).scale(15) * 1.4 + 24)
              .ceilToDouble(),
        );
        final height = constraints.maxHeight;
        final total = chapters.length * extent + 2 * _listPadding;
        final offset = current < 0
            ? 0.0
            : (_listPadding + (current + .5) * extent - height / 2)
                  .clamp(0.0, math.max(0.0, total - height))
                  .toDouble();
        return _ChapterList(
          key: ValueKey((current, extent, height, chapters.length)),
          initialOffset: offset,
          extent: extent,
          chapters: chapters,
          current: current,
          theme: theme,
          onChapter: onChapter,
        );
      },
    );
  }

  Widget _buildBookmarks() {
    if (bookmarks.isEmpty) {
      return Center(
        child: Text(
          '点底栏书签图标标记本页',
          style: TextStyle(
            color: theme.chromeForeground.withValues(alpha: 0.6),
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: bookmarks.length,
      itemBuilder: (context, index) {
        final bm = bookmarks[index];
        final loc = locatorFromJson(bm.locator);
        final label = bm.label ?? '书签 ${bookmarks.length - index}';
        final subtitle = loc?.href ?? '';
        return Dismissible(
          key: ValueKey(bm.id),
          direction: DismissDirection.endToStart,
          background: Container(
            color: Colors.redAccent,
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 20),
            child: const Icon(Icons.delete_outline, color: Colors.white),
          ),
          onDismissed: (_) => onDeleteBookmark(bm.id),
          child: ListTile(
            leading: Icon(Icons.bookmark, color: theme.accent, size: 22),
            title: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: theme.chromeForeground, fontSize: 14),
            ),
            subtitle: subtitle.isEmpty
                ? null
                : Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.chromeForeground.withValues(alpha: 0.5),
                      fontSize: 12,
                    ),
                  ),
            onTap: () => onGotoLocator(bm.locator),
          ),
        );
      },
    );
  }

  Widget _buildAnnotations() {
    return AnnotationTab(
      theme: theme,
      chapters: chapters,
      annotations: annotations,
      onGotoAnnotation: onGotoAnnotation,
      onDelete: onDeleteAnnotation,
      onEditNote: onEditNote,
      onExport: onExport,
      unlocatedIds: unlocatedIds,
      onAutoLocate: onAutoLocate,
      onManualLocate: onManualLocate,
      bookTitle: bookTitle,
      author: author,
    );
  }
}

class _ChapterList extends StatefulWidget {
  const _ChapterList({
    required this.initialOffset,
    required this.extent,
    required this.chapters,
    required this.current,
    required this.theme,
    required this.onChapter,
    super.key,
  });

  final double initialOffset;
  final double extent;
  final List<BookChapter> chapters;
  final int current;
  final ReadingTheme theme;
  final ValueChanged<BookChapter> onChapter;

  @override
  State<_ChapterList> createState() => _ChapterListState();
}

class _ChapterListState extends State<_ChapterList> {
  // 同一次打开允许自由浏览，重新打开时不恢复上次手动滚动的位置。
  late final _scroll = ScrollController(
    initialScrollOffset: widget.initialOffset,
    keepScrollOffset: false,
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return ListView.builder(
      key: const ValueKey('toc-chapters'),
      controller: _scroll,
      padding: const EdgeInsets.symmetric(vertical: _listPadding),
      itemExtent: widget.extent,
      itemCount: widget.chapters.length,
      itemBuilder: (context, index) {
        final chapter = widget.chapters[index];
        final selected = index == widget.current;
        return Semantics(
          key: ValueKey('toc-chapter-${chapter.idx}'),
          selected: selected,
          button: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: Material(
              color: selected
                  ? theme.accent.withValues(alpha: .13)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => widget.onChapter(chapter),
                child: Padding(
                  padding: EdgeInsets.only(
                    left: 8 + 16.0 * chapter.level.clamp(0, 6),
                    right: 12,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 3,
                        height: 18,
                        decoration: BoxDecoration(
                          color: selected ? theme.accent : Colors.transparent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          chapter.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            height: 1.4,
                            color: selected
                                ? theme.accent
                                : theme.chromeForeground,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w400,
                            fontSize: 15,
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
      },
    );
  }
}
