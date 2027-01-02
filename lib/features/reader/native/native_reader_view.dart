/// 原生文本阅读面：段落级排版（标题/正文）、页眉页脚、单双页。
///
/// 与 WebView 方案的区别：
/// - 正文是 Flutter 原生文本，不存在“全屏平台视图”；
/// - 翻页是 `PageView` 的图层变换（跟手、可回弹）；
/// - 分页由 `NativePaginator` 用 `TextPainter` 事先算好，翻页时零计算。
///
/// 章节切换用「哨兵页」实现：当前章的第一页前面接上一章末页、最后一页后面
/// 接下一章首页。落到哨兵页时立刻切章并跳到对应的真实页，视觉上是连续的，
/// 不会出现“翻到章末就撞墙”。
///
/// 对齐与选择：Flutter 的一段文本只能有一个 `TextAlign`，所以一页里按
/// 「连续同对齐的段落」拆成若干段（run）分别渲染。正文段落之间仍然共享
/// 同一个 run。选区由阅读视口保存，可跨越版式分段和分页边界。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../../app/theme/reading_theme.dart';
import '../../../data/parsers/epub/epub_parser.dart' show EpubFootnote;
import '../widgets/footnote_bubble.dart';
import '../widgets/reader_image_lightbox.dart';
import '../page_turn_sound_player.dart';
import '../page_layout.dart';
import '../reader_settings.dart';
import 'curl_geometry.dart';
import 'curl_painter.dart';
import 'free_curl_geometry.dart';
import 'free_curl_overlay.dart';
import 'native_chapter_source.dart';
import 'native_images.dart';
import 'native_paginator.dart';
import 'native_tts_surface.dart';

/// 一条划线在本章内的字符区间（原生渲染用）。
class NativeMark {
  const NativeMark({
    required this.id,
    required this.chapterIndex,
    required this.start,
    required this.end,
    required this.color,
    this.underline = false,
    this.marker = false,
    this.lineStyle = TextDecorationStyle.solid,
  });

  /// 标注 id（点按/编辑用）。
  final String id;

  /// 章序号。
  final int chapterIndex;

  /// 起点（章内字符偏移）。
  final int start;

  /// 终点（不含）。
  final int end;

  /// 底色（已含透明度）；下划线类型时作为下划线颜色。
  final Color color;

  /// true = 下划线（只画线、不铺底色）。
  final bool underline;

  /// 是否绘制底部荧光笔色带。
  final bool marker;

  /// 线条样式。
  final TextDecorationStyle lineStyle;
}

class _FootnoteMark extends NativeMark {
  _FootnoteMark(this.note, int chapter, Color accent)
    : super(
        id: 'footnote-$chapter-${note.start}',
        chapterIndex: chapter,
        start: note.start,
        end: note.end,
        color: accent,
        underline: true,
      );

  final EpubFootnote note;
}

/// 脚注与划线的共享命中选择逻辑（便于单测验证扩热区与相邻脚注优先级）。
///
/// - 脚注最小触控热区扩至至少 [footnoteMinSize] × [footnoteMinSize]（且外扩
///   [footnoteInflate] px），避免上标单字点不中；
/// - 重叠或相邻候选不直接返回首个命中，而是按「到原始字框距离 → 到字框中心距离」
///   选择最近项，避免吞掉相邻脚注。
@visibleForTesting
NativeMark? pickInteractiveMarkHit(
  Offset point,
  Iterable<({NativeMark mark, Rect rect, bool isFootnote})> candidates, {
  double markHitSlop = 20,
  double footnoteInflate = 10,
  double footnoteMinSize = 32,
}) {
  NativeMark? nearest;
  var nearestEdge = double.infinity;
  var nearestCenter = double.infinity;
  for (final c in candidates) {
    final rect = c.rect;
    final dx = point.dx < rect.left
        ? rect.left - point.dx
        : (point.dx > rect.right ? point.dx - rect.right : 0.0);
    final dy = point.dy < rect.top
        ? rect.top - point.dy
        : (point.dy > rect.bottom ? point.dy - rect.bottom : 0.0);
    final edgeDist = math.sqrt(dx * dx + dy * dy);

    if (c.isFootnote) {
      final inflated = rect.inflate(footnoteInflate);
      final hitW = math.max(inflated.width, footnoteMinSize);
      final hitH = math.max(inflated.height, footnoteMinSize);
      final hitRect = Rect.fromCenter(
        center: rect.center,
        width: hitW,
        height: hitH,
      );
      if (!hitRect.contains(point)) continue;
    } else if (!rect.inflate(6).contains(point) && edgeDist > markHitSlop) {
      continue;
    }

    final centerDist = (point - rect.center).distance;
    if (edgeDist < nearestEdge ||
        (edgeDist == nearestEdge && centerDist < nearestCenter)) {
      nearestEdge = edgeDist;
      nearestCenter = centerDist;
      nearest = c.mark;
    }
  }
  return nearest;
}

/// 原生正文的文本选择（长按选字）。
class NativeSelection {
  const NativeSelection({
    required this.chapterIndex,
    required this.start,
    required this.end,
    int? endChapterIndex,
    required this.text,
    required this.anchor,
  }) : endChapterIndex = endChapterIndex ?? chapterIndex;

  /// 章序号。
  final int chapterIndex;

  /// 起点（章内字符偏移）。
  final int start;

  /// 终点所在章。
  final int endChapterIndex;

  /// 终点（终点章内的字符偏移，不含）。
  final int end;

  bool get spansChapters => chapterIndex != endChapterIndex;

  /// 选中文字。
  final String text;

  /// 菜单锚点（全局坐标，取长按位置）。
  final Offset anchor;
}

typedef _SelectionPoint = ({int chapter, int offset});

int _comparePoints(_SelectionPoint a, _SelectionPoint b) =>
    a.chapter == b.chapter
    ? a.offset.compareTo(b.offset)
    : a.chapter.compareTo(b.chapter);

/// 阅读位置（原生模式）。
class NativePosition {
  const NativePosition({
    required this.chapterIndex,
    required this.page,
    required this.pages,
    required this.offset,
    required this.percent,
  });

  /// 章序号（0 基）。
  final int chapterIndex;

  /// 章内页码（1 基）。
  final int page;

  /// 本章总页数。
  final int pages;

  /// 本页起始字符偏移（章内）。
  final int offset;

  /// 全书百分比 0..1。
  final double percent;
}

/// 实时预览的一页（只渲染当前页，不触发全章分页）。
class PreviewPageData {
  const PreviewPageData({
    required this.chapterIdx,
    required this.layout,
    required this.start,
    required this.end,
    required this.page,
    required this.pages,
    required this.headerH,
    required this.footerH,
    required this.width,
    required this.scale,
    required this.settings,
    required this.stretch,
  });

  final int chapterIdx;
  final ChapterLayout layout;
  final int start;
  final int end;
  final int page;
  final int pages;
  final double headerH;
  final double footerH;
  final double width;
  final double scale;
  final ReadingSettings settings;

  /// 纵向撑满系数（装箱零头摊进行距/段距；1 = 不撑）。
  final double stretch;
}

/// 全书进度按**内容字符量**算（v2.48.0）。
///
/// 旧口径按「章序号 / 章数」均摊：长章短章一视同仁，进度与实际读到的
/// 内容对不上（一章顶半本书的书，读完整章进度才走 10%）。这里统一用
/// 字符量：前面章节的字符 + 当前章内偏移，除以全书字符。
/// 章内偏移是章内字符坐标（`ChapterLayout.chapterOfDisplay`）。

/// 全书字符总量。
int bookCharTotal(List<NativeChapter> chapters) {
  var total = 0;
  for (final c in chapters) {
    total += c.text.length;
  }
  return total;
}

/// 全书进度（0..1）：按内容字符量。越界坐标按章长钳制。
double bookContentPercent(
  List<NativeChapter> chapters,
  int chapterIdx,
  int chapterOffset,
) {
  if (chapters.isEmpty || chapterIdx < 0 || chapterIdx >= chapters.length) {
    return 0;
  }
  var before = 0;
  for (var i = 0; i < chapterIdx; i++) {
    before += chapters[i].text.length;
  }
  final total = bookCharTotal(chapters);
  if (total <= 0) return 0;
  final local = chapterOffset.clamp(0, chapters[chapterIdx].text.length);
  return ((before + local) / total).clamp(0.0, 1.0);
}

/// 全书进度 → 落点（章索引, 章内字符偏移）：进度拖动跳转与
/// [bookContentPercent] 同口径，拖到哪就落在内容对应的位置。
(int, int) chapterForContentPercent(List<NativeChapter> chapters, double v) {
  final target = (v.clamp(0.0, 1.0) * bookCharTotal(chapters)).round();
  var before = 0;
  for (var i = 0; i < chapters.length; i++) {
    final len = chapters[i].text.length;
    if (before + len >= target || i == chapters.length - 1) {
      final local = (target - before).clamp(0, len);
      return (i, local);
    }
    before += len;
  }
  return (0, 0);
}

/// 原生文本阅读视图。
class NativeReaderView extends StatefulWidget {
  const NativeReaderView({
    required this.chapters,
    required this.settings,
    this.previewSettings,
    this.previewListenable,
    this.marginPreviewListenable,
    required this.padding,
    required this.theme,
    this.backgroundImage = '',
    this.backgroundFit = BackgroundImageFit.cover,
    required this.initialChapterIndex,
    required this.initialOffset,
    required this.onPosition,
    required this.onCenterTap,
    this.bookPercent = 0,
    this.ttsHighlight,
    this.marks = const [],
    this.pageLayout = const PageLayoutSettings(),
    this.onSelection,
    this.onSelectionClear,
    this.onMarkTap,
    this.onFootnoteHold,
    this.onFootnoteEnd,
    this.images,
    this.bookTitle = '',
    this.nightImageDim = false,
    super.key,
  });

  /// 章节文本。
  final List<NativeChapter> chapters;

  /// 已提交的排版设置。
  final ReadingSettings settings;

  /// 拖动排版滑杆时的实时预览设置（不落库）。
  ///
  /// 非空时只排当前页（毫秒级），松手后再由上层提交设置、触发全章分帧重排。
  final ReadingSettings? previewSettings;

  /// 拖动中的预览通道（直接监听，避免每帧重建整棵阅读页）。
  final ValueListenable<ReadingSettings?>? previewListenable;

  /// 边距直调模式的实时预览（正文/页眉/页脚边距）。
  ///
  /// 与 [previewListenable] 分开：边距变化会改变页眉/页脚带高与正文区尺寸，
  /// 需要走 setState 让 build 重新计算版心，再调度当前页预览。
  final ValueListenable<ReadingSettings?>? marginPreviewListenable;

  /// 左右留白（水平安全区，外层已扣）。
  ///
  /// v2.38.3 起页眉/页脚边距不再叠加垂直安全区：上下方向完全由页眉上边距 /
  /// 页脚下边距决定，这里只承担水平留白；正文上下边距分别计入页眉/页脚带
  /// （见 _runningHeight）。
  final EdgeInsets padding;

  /// 阅读主题。
  final ReadingTheme theme;

  /// 自定义阅读背景图（应用内文件路径）；空 = 纯色纸面。
  final String backgroundImage;

  /// 背景图的缩放 / 拉伸方式。
  final BackgroundImageFit backgroundFit;

  /// 打开时的章序号。
  final int initialChapterIndex;

  /// 打开时的章内字符偏移。
  final int initialOffset;

  /// 位置变化回调（翻页 / 切章）。
  final ValueChanged<NativePosition> onPosition;

  /// 点击正文中间区域（切换 chrome）。
  final VoidCallback onCenterTap;

  /// 页面布局（九宫格 + 页眉/页脚点击区域）。
  final PageLayoutSettings pageLayout;

  /// 全书进度（页眉页脚「全文进度」用）。
  final double bookPercent;

  /// 当前朗读句的高亮区间（原生 TTS 用；null = 不高亮）。
  final ValueNotifier<TtsHighlight?>? ttsHighlight;

  /// 本章（及其它章）的划线区间；渲染时按章过滤。
  final List<NativeMark> marks;

  /// 选字完成回调（停顿后才触发，避免拖手柄时菜单乱跳）。
  final ValueChanged<NativeSelection>? onSelection;

  /// 选字进行中或正文取消选中时先收起菜单。
  final VoidCallback? onSelectionClear;

  /// 点击已有划线（弹操作面板：改颜色 / 加想法 / 删除）。
  final ValueChanged<NativeMark>? onMarkTap;
  final VoidCallback? onFootnoteHold;
  final ValueChanged<bool>? onFootnoteEnd;

  /// 精排图片库（null = 无图库：非 EPUB 或打开失败，正文不画图片）。
  ///
  /// 图片尺寸就绪时 [NativeImageLibrary.revision] 递增，阅读面据此重排。
  final NativeImageLibrary? images;

  /// 当前书名（供页眉/页脚「书名」槽位使用）。
  final String bookTitle;

  /// 夜间/暗色主题下柔和压暗插图。
  final bool nightImageDim;

  @override
  State<NativeReaderView> createState() => NativeReaderViewState();
}

/// 供外部（目录跳转 / 进度拖动）驱动的状态。
class NativeReaderViewState extends State<NativeReaderView>
    with SingleTickerProviderStateMixin {
  final NativePaginator _paginator = NativePaginator();
  final PageController _pc = PageController();
  int _chapterIdx = 0;
  Pagination? _pagination;

  /// 实时预览页（非空时只画这一页，不跑全章分页）。
  PreviewPageData? _previewPage;

  /// 当前预览设置（来自 previewSettings 或 previewListenable）。
  ReadingSettings? _livePreview;

  /// 边距直调模式的实时预览设置（正文/页眉/页脚边距）。
  ReadingSettings? _liveMarginPreview;

  /// 最近一次布局几何（预览按它排当前页）。
  Size? _lastSize;
  double _lastScale = 1;
  double _lastHeaderH = 0;
  double _lastFooterH = 0;

  /// 设备像素密度（build 时刷新）：渲染逐行取整误差按物理像素走，
  /// 装箱余量与撑满系数都要按它放大。
  double _dpr = 3;

  /// 页面区域刷新记号（预览页/分帧结果只重建页面区域）。
  final ValueNotifier<int> _pageRevision = ValueNotifier<int>(0);

  /// 逐段聚焦的当前段落（displayStart；null = 当前页第一段）。
  final ValueNotifier<int?> _focusParagraph = ValueNotifier<int?>(null);

  /// 阅读尺的纵向位置（局部坐标；null = 页面 42% 处）。
  final ValueNotifier<double?> _rulerY = ValueNotifier<double?>(null);

  /// 当前焦点段落所属页（换页/换章时重置焦点）。
  (int, int)? _focusPageKey;

  /// 当前屏未显式指定焦点段时，是否优先聚焦末段（跨页回退到上一页时为 true）。
  bool _focusPreferLast = false;

  /// 即将落定的跨页切换是否需要聚焦末段。
  bool _focusPendingPreferLast = false;

  /// 测试用：读取当前实际聚焦段落的 displayStart。
  @visibleForTesting
  int? get debugActiveFocusParagraph {
    final pag = _pagination;
    if (pag == null) return _focusParagraph.value;
    final starts = _visibleParagraphStarts(pag);
    if (starts.isEmpty) return _focusParagraph.value;
    return _focusParagraph.value ??
        (_focusPreferLast ? starts.last : starts.first);
  }

  /// 上一次布局是否滚动流向，以及切换流向时要恢复的页。
  bool? _lastScrollFlow;
  int? _flowResetPage;

  // ---- 折页翻页（PageTurnMode.curl）----

  /// 阅读面尺寸（build 里刷新，折页几何用）。
  Size? _curlPageSize;

  /// 本段拖动的起始页（小数），用来算折叠进度。
  double? _curlStartPage;

  /// 折页叠加层的当前帧（null = 不画）。
  final ValueNotifier<CurlRenderState?> _curlFrame =
      ValueNotifier<CurlRenderState?>(null);

  // ---- 随手仿真（PageTurnMode.freeCurl）----

  /// 当前随手折页几何（null = 未折起）。
  final ValueNotifier<FreeCurlGeometry?> _freeCurlFrame =
      ValueNotifier<FreeCurlGeometry?>(null);

  /// 拖动开始时的 pointer 位置（局部坐标）。
  Offset? _freeCurlDown;

  /// 本次拖动的方向（null = 还没判断出来）。
  bool? _freeCurlForward;

  /// 本次折页的纸角（按手指落点选上/下角）。
  Offset? _freeCurlCorner;

  /// 松手后要翻到的页索引。
  int? _freeCurlTargetIndex;

  /// 松手后的收尾动画（翻过去 / 弹回去）。
  late final AnimationController _freeCurlSettle;
  bool _freeCurlSettling = false;
  bool _freeCurlCommit = false;
  Offset? _freeCurlSettleFrom;
  Offset? _freeCurlSettleTo;
  double _freeCurlLastX = 0;

  /// 是否在等待/进行随手折页（pointer down 到 up）。
  bool _freeCurlArmed = false;

  /// 盖在滚动区上的两页（鼠标按下后按当前分页即时构建）。
  Widget? _freeCurlOldPage;
  Widget? _freeCurlNewPage;

  /// 按 sliver index 构建整页（build 里刷新），供随手折页现场取页。
  Widget Function(int index)? _spreadBuilder;

  /// `_pagination` 对应的章序号（-1 = 未计算）。
  int _paginationChapter = -1;

  /// 当前章的排版结果（含段落样式与坐标映射）。
  ChapterLayout? _layout;

  /// 排版缓存（当前章 + 前后章，避免哨兵页每帧重排）。
  final Map<int, ChapterLayout> _layoutCache = {};

  /// 排版缓存键：版式签名 + 版心尺寸 + 图片尺寸版本（任一变化整体失效）。
  (int, double, double, int)? _layoutCacheKey;

  /// 上次分页用的版式签名（只看行数/行高；换主题不必重排）。
  int _paginationSignature = 0;

  /// 上次分页用的版心尺寸/缩放。
  Size _layoutSize = Size.zero;
  double _layoutScale = 1;

  /// 上次分页时的图片尺寸版本（图片尺寸就绪后要重排）。
  int _layoutImagesRev = 0;

  /// 当前实际解析出的双页状态（支持 autoDoublePage 随窗口宽度切换）。
  late bool _resolvedDoublePage = widget.settings.doublePage;
  bool _layoutDual = false;

  /// 最近一次 build 的翻页上下文（自定义视口的页变化监听用）。
  ({
    Pagination pag,
    ReaderTypeSpec spec,
    double columnWidth,
    double bodyHeight,
    double scale,
  })?
  _turnCtx;

  /// 最近上报过的页索引（-1 = 尚未初始化）。
  int _lastReportedPage = -1;

  /// 程序化跳页（目录 / 续读 / 重排定位）期间不响翻页音效。
  bool _suppressTurnSound = false;

  /// 划线命中容差（逻辑像素）：单字划线只有 ~18px 宽，手指偏一点也该点得中。
  static const double _markHitSlop = 20;

  /// 端行补偿字距缓存：key = hash(章, run 区间, 版心宽, 缩放, 字体签名)。
  /// 页面每帧重建都会走到 _runSpans，按 key 复用避免重复排版。
  final Map<int, List<_RunJustify>> _runJustifyCache = {};

  /// 最近一次位置回报（重排后回到这里）。
  int _lastOffset = 0;
  bool _everReported = false;

  // 选区生命周期属于整个视口，翻页不销毁正在拖动的手柄。
  final _selectionViewport = GlobalKey();
  final _selectionRuns = <_SelectionRunState>{};
  final _imageRuns = <_ImageRunHostState>{};
  final _selectionHandles = ValueNotifier<(Offset?, Offset?)>((null, null));
  _SelectionPoint? _selectionStart;
  _SelectionPoint? _selectionEnd;
  bool _selectingFromBody = false;
  bool _mouseSelecting = false;
  _SelectionPoint? _bodySelectionStart;
  _SelectionPoint? _bodySelectionEnd;
  int? _handlePointer;
  bool _draggingStart = false;
  Offset _handleDragOffset = Offset.zero;
  Offset? _handlePointerPosition;
  Timer? _selectionTurnTimer;
  int _selectionEdge = 0;

  bool get _hasSelection => _selectionStart != null;

  /// 选字时暂停朗读跟页，防止正文跳转中断手势。
  bool get isSelectingText => _hasSelection;

  /// 点击判定：按下位置与时间（区分点击 / 拖动翻页）。
  Offset _downAt = Offset.zero;
  DateTime _downTime = DateTime.now();

  bool _pendingJump = false;
  int _pendingPage = 0;
  int _offsetForPending = 0;

  /// 电量（页眉页脚用；null = 未知）。
  int? _battery;

  /// 时间/电量刷新的定时器。
  Timer? _clockTimer;

  /// 当前章序号。
  int get chapterIndex => _chapterIdx;

  /// 当前章序号（供 TTS 适配层读取）。
  int get currentChapter => _chapterIdx;

  /// 当前页首字符偏移（供 TTS「从当前页开始读」）。
  int get currentPageOffset {
    final pag = _pagination;
    final layout = _layout;
    if (pag == null || layout == null || pag.starts.isEmpty) return 0;
    final (start, _) = pag.rangeOf(_currentPage(pag));
    return layout.chapterOfDisplay(start);
  }

  /// 章内偏移是否落在当前可见页（双页取同屏两页；TTS「定位」按钮用）。
  bool isOffsetVisible(int chapterIdx, int offset) {
    if (chapterIdx != _chapterIdx) return false;
    final pag = _pagination;
    final layout = _layout;
    if (pag == null || layout == null || pag.starts.isEmpty) return false;
    if (!_pc.hasClients) return false;
    final raw = _pc.page?.round() ?? 0;
    final spread = (raw - _leadingSentinels).clamp(0, _spreadCount(pag) - 1);
    final display = layout.displayOfChapter(offset);
    for (var k = 0; k < _pagesPerView; k++) {
      final page = (spread * _pagesPerView + k).clamp(0, pag.pageCount - 1);
      final (start, end) = pag.rangeOf(page);
      if (display >= start && display < end) return true;
    }
    return false;
  }

  /// 清掉正文选区（创建或取消划线后调用）。
  void clearTextSelection() {
    if (!_hasSelection) return;
    _selectionStart = null;
    _selectionEnd = null;
    _selectingFromBody = false;
    _bodySelectionStart = null;
    _bodySelectionEnd = null;
    _handlePointer = null;
    _handlePointerPosition = null;
    _cancelSelectionTurn();
    _selectionHandles.value = (null, null);
    _bumpPage();
  }

  void _dismissTextSelection() {
    if (!_hasSelection) return;
    clearTextSelection();
    widget.onSelectionClear?.call();
  }

  /// 下一页（键盘/无障碍/外部按钮用）。
  void nextPage() {
    _dismissTextSelection();
    _animateTo((_pc.hasClients ? _pc.page!.round() : 0) + 1);
  }

  /// 上一页。
  void previousPage() {
    _dismissTextSelection();
    _animateTo((_pc.hasClients ? _pc.page!.round() : 0) - 1);
  }

  /// 跳到本章指定字符偏移所在页（TTS 跟读 / 精确恢复用）。
  void jumpToOffset(int offset) {
    _dismissTextSelection();
    final pag = _pagination;
    final layout = _layout;
    if (pag == null || layout == null || !_pc.hasClients) return;
    final page = pag.pageOfOffset(layout.displayOfChapter(offset));
    // TTS 跟读 / 精确恢复的跳页不算用户翻页：静音。
    _suppressTurnSound = true;
    _pc.jumpToPage(_spreadOf(page) + _leadingSentinels);
    _suppressTurnSound = false;
    _report(pag, page);
  }

  /// 跳到指定章（目录/进度用）。[offset] 为章内字符偏移。
  void jumpToChapter(int chapterIdx, {int offset = 0}) {
    _dismissTextSelection();
    final maxIdx = math.max(0, widget.chapters.length - 1);
    final idx = chapterIdx.clamp(0, maxIdx).toInt();
    _cancelReflow();
    _previewPage = null;
    _previewRequest = null;
    _previewKey = null;
    setState(() {
      // 跨章时旧章页表不能消费新章的跳转。预览和正式落页共用请求偏移。
      if (idx != _paginationChapter) {
        _pagination = null;
        _lastOffset = offset;
        _everReported = true;
      }
      _chapterIdx = idx;
      _pendingJump = true;
      _pendingPage = -1; // -1 = 按 offset 换算
      _offsetForPending = offset;
    });
  }

  /// 每屏页数（单双页）。
  int get _pagesPerView => _resolvedDoublePage ? 2 : 1;

  /// 第 [page] 页所在的翻页项（单页 = page；双页 = 第几屏）。
  int _spreadOf(int page) => page ~/ _pagesPerView;

  @override
  void initState() {
    super.initState();
    _livePreview = widget.previewSettings ?? widget.previewListenable?.value;
    widget.previewListenable?.addListener(_onLivePreviewChanged);
    _liveMarginPreview = widget.marginPreviewListenable?.value;
    widget.marginPreviewListenable?.addListener(_onMarginPreviewChanged);
    widget.images?.addListener(_onImagesUpdated);
    _pc.addListener(_onScrollPageChanged);
    _pc.addListener(_onCurlTick);
    final maxIdx = math.max(0, widget.chapters.length - 1);
    _chapterIdx = widget.initialChapterIndex.clamp(0, maxIdx).toInt();
    _offsetForPending = widget.initialOffset;
    if (widget.initialOffset > 0) {
      _pendingJump = true;
      _pendingPage = -1;
    }
    _clockTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted) return;
      if (_needsClock || _needsBattery) setState(() {});
      if (_needsBattery) unawaited(_refreshBattery());
    });
    unawaited(_refreshBattery());
    _freeCurlSettle =
        AnimationController(
            vsync: this,
            duration: const Duration(milliseconds: 190),
          )
          ..addListener(_onFreeCurlSettleTick)
          ..addStatusListener(_onFreeCurlSettleStatus);
  }

  bool get _needsClock =>
      _anySlot(widget.settings, RunningContent.time) ||
      _anySlot(widget.settings, RunningContent.batteryTime);

  bool get _needsBattery =>
      _anySlot(widget.settings, RunningContent.battery) ||
      _anySlot(widget.settings, RunningContent.batteryTime);

  @override
  void dispose() {
    widget.previewListenable?.removeListener(_onLivePreviewChanged);
    widget.marginPreviewListenable?.removeListener(_onMarginPreviewChanged);
    widget.images?.removeListener(_onImagesUpdated);
    _selectionTurnTimer?.cancel();
    _selectionHandles.dispose();
    _focusParagraph.dispose();
    _rulerY.dispose();
    _clockTimer?.cancel();
    _reflowDebounce?.cancel();
    _reflowToken++;
    _curlFrame.dispose();
    _freeCurlFrame.dispose();
    _freeCurlSettle.dispose();
    _pc.dispose();
    _pageRevision.dispose();
    super.dispose();
  }

  Future<void> _refreshBattery() async {
    if (!_needsBattery) return;
    try {
      final level = await const MethodChannel(
        'qyreader/battery',
      ).invokeMethod<int>('level');
      if (!mounted) return;
      if (level != _battery) setState(() => _battery = level);
    } on MissingPluginException {
      // 桌面/测试环境没有实现：页眉显示 --
    } catch (_) {}
  }

  bool _headerVisible(ReadingSettings s) =>
      s.headerLeft != RunningContent.none ||
      s.headerCenter != RunningContent.none ||
      s.headerRight != RunningContent.none;

  bool _footerVisible(ReadingSettings s) =>
      s.footerLeft != RunningContent.none ||
      s.footerCenter != RunningContent.none ||
      s.footerRight != RunningContent.none;

  static bool _anySlot(ReadingSettings s, RunningContent c) =>
      s.headerLeft == c ||
      s.headerCenter == c ||
      s.headerRight == c ||
      s.footerLeft == c ||
      s.footerCenter == c ||
      s.footerRight == c;

  /// 页眉/页脚带高度（与渲染处保持一致）。带紧贴文字：
  ///
  /// - 页眉带 = 页眉上边距 + 页眉文字，**带底 = 页眉文字底部**
  ///   （正文的顶边与它在同一条线上）；
  /// - 页脚带 = 页脚文字 + 页脚下边距，**带顶 = 页脚文字顶部**
  ///   （正文的底边与它在同一条线上）。
  /// - 正文上/下边距在正文区内部：分别是「正文文字顶部距页眉文字
  ///   底部」「正文文字底部距页脚文字顶部」的距离（见 _pageContent 与
  ///   build 的 textAreaH）。
  ///
  /// 页眉/页脚边距是**绝对边距**：从屏幕顶/底算起，不再叠加系统安全区
  /// （v2.38.3 按用户要求去掉；会不会贴到挖孔/手势条由用户边距自己决定）。
  double _runningHeight({
    required bool header,
    required double scale,
    required ReadingSettings settings,
  }) {
    final s = settings;
    final visible = header ? _headerVisible(s) : _footerVisible(s);
    final edgeInset = header ? s.headerMarginTop : s.footerMarginBottom;
    final textH = visible ? s.headerFontSize * scale * 1.5 : 0.0;
    return edgeInset + textH;
  }

  /// 纵向撑满系数：把装箱留下的页底零头（下一行塞不下的空隙 + 防裁字
  /// 余量）按比例摊到整页的行距/段距上，正文填满文字区（下边距之前）。
  ///
  /// 行距不影响断行（换行只由宽度决定），页内容不变、选择/TTS 映射不变。
  /// 限幅 1.35：稀疏页（章末、只有一两行）不无限拉行距；0.999 兜住
  /// 亚像素取整，避免撑出一帧裁切。
  double _stretchFor(
    double pageHeight,
    double bodyExpanded,
    double lineHeight,
  ) {
    if (pageHeight <= 0 || bodyExpanded <= 0) return 1;
    // 拉伸系数必须除以「估计渲染高度」而不是测量高度：EditableText 逐行
    // 取整后的实际渲染比 TextPainter 报告高（~0.65 物理 px/行，随 dpr
    // 缩放）。若按测量高度放大，这点误差会被一起乘进去，排满的页刚好
    // 溢出页底几像素（测试实测 4.6~9px；真机《十扇窗》页尾孤行被裁）。
    // 除以估计渲染高度后，撑满的结果正好等于目标高度（含误差）。
    final lines = lineHeight > 0 ? pageHeight / lineHeight : 0.0;
    final renderEstimate = pageHeight + lines * 0.75 * _dpr;
    final k = bodyExpanded / renderEstimate;
    if (k <= 1) return 1;
    return math.min(k * 0.999, 1.35);
  }

  int _currentPage(Pagination pag) {
    if (!_pc.hasClients) return 0;
    final raw = _pc.page?.round() ?? 0;
    final spread = (raw - _leadingSentinels).clamp(0, _spreadCount(pag) - 1);
    return (spread * _pagesPerView).clamp(0, pag.pageCount - 1);
  }

  bool get _hasPrev => _chapterIdx > 0;
  bool get _hasNext => _chapterIdx < widget.chapters.length - 1;
  int get _leadingSentinels => _hasPrev ? 1 : 0;

  int _spreadCount(Pagination pag) =>
      (pag.pageCount / _pagesPerView).ceil().clamp(1, 1 << 30);

  /// 取某章的排版（带缓存；版式 / 版心 / 图片尺寸版本变化时整体失效）。
  ///
  /// 图片显示尺寸在排版时按版心算好存进段落（测量与渲染共用），所以
  /// 排版缓存必须认尺寸。
  ChapterLayout _layoutOf(int chapterIdx, ReaderTypeSpec spec, Size size) {
    final imagesRev = widget.images?.revision ?? 0;
    final key = (spec.signature, size.width, size.height, imagesRev);
    if (_layoutCacheKey != key) {
      _layoutCache.clear();
      _layoutCacheKey = key;
    }
    final cached = _layoutCache[chapterIdx];
    if (cached != null) return cached;
    if (_layoutCache.length > 8) _layoutCache.clear();
    // 精排 + 有图库：按原书尺寸预留图片行；漫画章（CBZ）不依赖精排开关
    // 也整页画图。非精排/无图库时传 null，占位符只留极小行位（保持旧行为）。
    final library = widget.images;
    final wantImages =
        spec.preciseTypesetting || widget.chapters[chapterIdx].comic;
    final imageCtx = wantImages && library != null
        ? ImageLayoutContext(
            library: library,
            contentWidth: size.width,
            maxHeight: size.height,
          )
        : null;
    final layout = ChapterLayout.build(
      chapter: widget.chapters[chapterIdx],
      spec: spec,
      images: imageCtx,
    );
    _layoutCache[chapterIdx] = layout;
    return layout;
  }

  ({ChapterLayout layout, Pagination pagination}) _pageOfChapter(
    int chapterIdx,
    ReaderTypeSpec spec,
    double width,
    double height,
    double scale,
  ) {
    final layout = _layoutOf(chapterIdx, spec, Size(width, height));
    final key = PaginationKey(
      chapterIdx: chapterIdx,
      width: width,
      height: height,
      textScale: scale,
      signature: spec.metricsSignature,
    );
    return (
      layout: layout,
      pagination: _paginator.paginate(key: key, layout: layout),
    );
  }

  @override
  void didUpdateWidget(covariant NativeReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings.flow != widget.settings.flow) {
      final pag = _pagination;
      if (pag != null && _pc.hasClients) {
        _flowResetPage = _currentPage(pag);
      }
    }
    if (oldWidget.previewListenable != widget.previewListenable) {
      oldWidget.previewListenable?.removeListener(_onLivePreviewChanged);
      widget.previewListenable?.addListener(_onLivePreviewChanged);
      _livePreview = widget.previewListenable?.value ?? widget.previewSettings;
      _onLivePreviewSourceChanged();
    } else if (oldWidget.previewSettings != widget.previewSettings) {
      _livePreview = widget.previewSettings ?? widget.previewListenable?.value;
      _onLivePreviewSourceChanged();
    }
    if (oldWidget.marginPreviewListenable != widget.marginPreviewListenable) {
      oldWidget.marginPreviewListenable?.removeListener(
        _onMarginPreviewChanged,
      );
      widget.marginPreviewListenable?.addListener(_onMarginPreviewChanged);
      _liveMarginPreview = widget.marginPreviewListenable?.value;
      // 预览通道换绑后按新值重算版心。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
    // 图片库换绑（首次就绪 / 换书）：尺寸版本会变，build 的 stale 检查
    // 会触发重排；这里先刷新一帧。
    if (!identical(oldWidget.images, widget.images)) {
      oldWidget.images?.removeListener(_onImagesUpdated);
      widget.images?.addListener(_onImagesUpdated);
      _layoutCache.clear();
      _layoutCacheKey = null;
      _paginator.clear();
      _layoutImagesRev = -1;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
  }

  /// 边距直调预览：边距会改变页眉/页脚带高与正文版心，必须重建
  /// LayoutBuilder 让 `textAreaH`/`size` 重新算，再走预览页刷新。
  void _onMarginPreviewChanged() {
    final next = widget.marginPreviewListenable?.value;
    if (next == _liveMarginPreview) return;
    if (!mounted) return;
    setState(() => _liveMarginPreview = next);
  }

  /// 图片尺寸就绪（revision 递增）：刷新一帧，build 的 stale 检查会
  /// 清掉旧分页并按真实尺寸重排。
  void _onImagesUpdated() {
    if (!mounted) return;
    setState(() {});
  }

  void _onLivePreviewChanged() {
    final next = widget.previewListenable?.value ?? widget.previewSettings;
    if (next == _livePreview) return;
    _livePreview = next;
    _onLivePreviewSourceChanged();
  }

  void _onLivePreviewSourceChanged() {
    final preview = _livePreview;
    if (preview != null) {
      final size = _lastSize;
      if (size == null) return; // 首帧还没量到版心，build 会调度
      final spec = ReaderTypeSpec.fromSettings(preview, widget.theme);
      final lineHeight =
          (spec.bodyStyle.fontSize ?? 16) * (spec.bodyStyle.height ?? 1.2);
      _schedulePreview(
        preview,
        spec,
        size,
        _lastScale,
        _lastHeaderH,
        _lastFooterH,
        // 与 build 的 bodyExpanded 同口径：装箱上限 + 半行余量。
        size.height + lineHeight * 0.5,
      );
    }
    // 预览结束（value=null）不在这里撤页：等 build 用提交后的设置算出
    // 新预览页再替换，避免先闪回旧排版。面板关闭时由外部调
    // clearLivePreview() 立即撤掉。
  }

  /// 诊断（测试用）：当前是否显示实时预览页。
  bool get debugHasPreviewPage => _previewPage != null;

  /// 诊断（测试用）：是否在分帧重排。
  bool get debugReflowActive => _reflowRunning || _reflowPending;

  /// 立即撤掉实时预览页（面板关闭且未提交时用）。
  void clearLivePreview() {
    _previewPage = null;
    _previewRequest = null;
    _previewKey = null;
    _bumpPage();
  }

  (int, int)? _footnoteOrigin;
  bool _footnoteReady = false;

  Future<void> _openFootnote(EpubFootnote note, Offset point) async {
    final chapters = widget.chapters;
    final target = chapters.indexWhere((c) => c.tocIndex == note.targetIndex);
    if (target < 0 ||
        note.offset < 0 ||
        note.offset >= chapters[target].text.length) {
      return;
    }
    final origin = (_chapterIdx, currentPageOffset);
    final jump = await showFootnoteBubble(
      context,
      point,
      note.body,
      widget.theme,
    );
    if (!mounted ||
        !jump ||
        target >= widget.chapters.length ||
        widget.chapters[target] != chapters[target]) {
      return;
    }
    if (_footnoteOrigin == null) {
      _footnoteOrigin = origin;
      widget.onFootnoteHold?.call();
    }
    _footnoteReady = false;
    jumpToChapter(target, offset: note.offset);
  }

  void _finishFootnote(bool stay) {
    final origin = _footnoteOrigin;
    if (origin == null) return;
    setState(() => _footnoteOrigin = null);
    if (!stay) jumpToChapter(origin.$1, offset: origin.$2);
    widget.onFootnoteEnd?.call(stay);
  }

  @override
  Widget build(BuildContext context) {
    final fnCount =
        widget.chapters.isNotEmpty &&
            _chapterIdx >= 0 &&
            _chapterIdx < widget.chapters.length
        ? widget.chapters[_chapterIdx].footnotes.length
        : 0;
    final body = fnCount > 0
        ? Semantics(
            hint: '本章含 $fnCount 处随文脚注，点击脚注标记可查看注释',
            child: _readerBody(context),
          )
        : _readerBody(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        body,
        if (_footnoteOrigin != null && _footnoteReady)
          Positioned(
            left: 8,
            right: 8,
            bottom: 12,
            child: SafeArea(
              top: false,
              child: Center(
                child: FootnoteActions(
                  theme: widget.theme,
                  onFinish: _finishFootnote,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _readerBody(BuildContext context) {
    if (widget.chapters.isEmpty) {
      return Center(
        child: Text(
          '这本书没有可显示的正文',
          style: TextStyle(color: widget.theme.foreground),
        ),
      );
    }
    final preview = _livePreview;
    final marginPreview = _liveMarginPreview;
    final effective = preview ?? marginPreview ?? widget.settings;
    final spec = ReaderTypeSpec.fromSettings(effective, widget.theme);
    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    // 渲染取整误差按设备像素密度走（逐行向上取整到物理像素，
    // 平均 ~0.5~0.7 物理 px/行），拉伸与装箱余量都要用它。
    _dpr = View.of(context).devicePixelRatio;
    final headerH = _runningHeight(
      header: true,
      scale: scale,
      settings: effective,
    );
    final footerH = _runningHeight(
      header: false,
      scale: scale,
      settings: effective,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth = (constraints.maxWidth - widget.padding.horizontal)
            .clamp(1.0, 1e6);
        final resolvedDual = effective.resolveDoublePage(constraints.maxWidth);
        _resolvedDoublePage = resolvedDual;
        final gutter = resolvedDual ? 20.0 : 0.0;
        final columnWidth = resolvedDual
            ? ((contentWidth - gutter) / 2).clamp(80.0, 1e6)
            : contentWidth;
        // 正文文字区高度 = 总高 − 页眉带 − 页脚带 − 正文上下边距。
        // 正文上下边距在正文区内部：上边距 = 正文文字顶部到页眉文字
        // 底部（带交界线）的距离，下边距对称。
        // 装箱上限 = 版心 − 半行 − 渲染取整余量：真机 CJK 字体逐行取整
        // 会让实际渲染比 TextPainter 测量略高（~0.65 物理 px/行，随 dpr
        // 缩放），不留余量的话排满的页最后一行会被页底裁掉半截
        // （实测《十扇窗》页尾孤行被裁）。
        final lineHeight =
            (spec.bodyStyle.fontSize ?? 16) * (spec.bodyStyle.height ?? 1.2);
        final textAreaH =
            (constraints.maxHeight -
                    headerH -
                    footerH -
                    effective.marginTop -
                    effective.marginBottom)
                .clamp(40.0, 1e6);
        final renderSlack =
            textAreaH / lineHeight * 0.75 * _dpr + lineHeight * 0.5;
        final bodyHeight = (textAreaH - renderSlack).clamp(40.0, 1e6);
        final size = Size(columnWidth, bodyHeight);
        _lastSize = size;
        _lastScale = scale;
        _lastHeaderH = headerH;
        _lastFooterH = footerH;

        // 拖动滑杆 / 边距直调：只排当前页（预览），不触发全章。
        final previewForPage = preview ?? marginPreview;
        if (previewForPage != null) {
          _schedulePreview(
            previewForPage,
            spec,
            size,
            scale,
            headerH,
            footerH,
            textAreaH,
          );
        } else {
          final imagesRev = widget.images?.revision ?? 0;
          final stale =
              _pagination == null ||
              _paginationChapter != _chapterIdx ||
              _layoutSize != size ||
              _layoutScale != scale ||
              _paginationSignature != spec.metricsSignature ||
              _layoutImagesRev != imagesRev ||
              _layoutDual != resolvedDual;
          if (stale) {
            // 图片尺寸版本变了：旧分页/测量全部作废（占位行高已变）。
            if (imagesRev != _layoutImagesRev) _paginator.clear();
            // 先把当前页按新设置画出来，再防抖后全章分帧重排。
            _schedulePreview(
              widget.settings,
              spec,
              size,
              scale,
              headerH,
              footerH,
              textAreaH,
            );
            _scheduleReflow(
              widget.settings,
              spec,
              size,
              scale,
              immediate: _pagination == null,
            );
          } else {
            _clearPreview();
            _cancelReflow();
          }
        }

        // 页面内容走 ValueNotifier：预览页 / 分帧分页结果只刷新这一块。
        return ValueListenableBuilder<int>(
          valueListenable: _pageRevision,
          builder: (context, _, __) {
            final previewPage = _previewPage;
            if (previewPage != null) {
              // 双页模式只预览左栏，右栏留白（版心宽度按单栏算）；
              // 页眉页脚整屏一份（页码按预览页口径）。
              if (previewPage.settings.resolveDoublePage(
                constraints.maxWidth,
              )) {
                final ctx = _PageCtx(
                  chapterIndex: previewPage.chapterIdx,
                  page: previewPage.page,
                  pages: previewPage.pages,
                  chapterTitle: previewPage.layout.chapter.title,
                  bookPercent: widget.bookPercent,
                );
                return _spreadFrame(
                  left: _pageBody(
                    previewPage.chapterIdx,
                    previewPage.layout,
                    previewPage.start,
                    previewPage.end,
                    previewPage.page,
                    previewPage.width,
                    previewPage.scale,
                    previewPage.settings,
                    stretch: previewPage.stretch,
                  ),
                  right: _blankPage(),
                  gutter: 20,
                  headerBand: _runningBand(
                    header: true,
                    ctx: ctx,
                    settings: previewPage.settings,
                    height: previewPage.headerH,
                  ),
                  footerBand: _runningBand(
                    header: false,
                    ctx: ctx,
                    settings: previewPage.settings,
                    height: previewPage.footerH,
                  ),
                );
              }
              final content = _pageContent(
                previewPage.chapterIdx,
                previewPage.layout,
                previewPage.start,
                previewPage.end,
                previewPage.page,
                previewPage.pages,
                previewPage.headerH,
                previewPage.footerH,
                previewPage.width,
                previewPage.scale,
                previewPage.settings,
                stretch: previewPage.stretch,
              );
              return _spreadFrame(left: content, right: null, gutter: 0);
            }

            final pag = _pagination;
            if (pag == null || _layout == null) {
              return _PageBackground(
                color: effective.einkMode
                    ? const Color(0xFFFFFFFF)
                    : (effective.customBgColor != null
                          ? Color(effective.customBgColor!)
                          : widget.theme.background),
                imagePath: effective.einkMode ? '' : widget.backgroundImage,
                fit: widget.backgroundFit,
              );
            }
            final spreads = _spreadCount(pag);
            final itemCount = spreads + (_hasPrev ? 1 : 0) + (_hasNext ? 1 : 0);
            if (_pendingJump) _scheduleJump(pag);

            final mode = effective.einkMode
                ? PageTurnMode.none
                : effective.pageTurnMode;
            final scrollFlow = effective.flow == ReadingFlow.scrolled;
            if (_lastScrollFlow == null) {
              _lastScrollFlow = scrollFlow;
            } else if (_lastScrollFlow != scrollFlow) {
              _lastScrollFlow = scrollFlow;
              final targetPage = _flowResetPage ?? _currentPage(pag);
              _flowResetPage = null;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted || !_pc.hasClients) return;
                final target = _spreadOf(targetPage) + _leadingSentinels;
                _suppressTurnSound = true;
                _pc.jumpToPage(target);
                _suppressTurnSound = false;
                _report(pag, targetPage);
              });
            }
            // 记录本次 build 的翻页上下文：位置监听器（预构建相邻页的
            // 自定义视口没有 onPageChanged）在页越界时据此上报。
            _turnCtx = (
              pag: pag,
              spec: spec,
              columnWidth: columnWidth,
              bodyHeight: bodyHeight,
              scale: scale,
            );
            if (_lastReportedPage < 0) _lastReportedPage = _leadingSentinels;
            // 折页几何只需要阅读面尺寸，不再截图（纸背用纯纸色）。
            _curlPageSize = Size(constraints.maxWidth, constraints.maxHeight);
            // 随手仿真：手指开始拖时现场构建当前页/下一页，盖在滚动区上。
            _spreadBuilder = (index) => _buildSpread(
              index,
              pag,
              spec,
              columnWidth,
              bodyHeight,
              scale,
              gutter,
              headerH,
              footerH,
              textAreaH,
            );
            if (_hasSelection) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _syncSelectionHandles();
              });
            }
            return Stack(
              key: _selectionViewport,
              fit: StackFit.expand,
              children: [
                Listener(
                  onPointerHover: (e) {
                    if (effective.readingRuler && !scrollFlow) {
                      _rulerY.value = e.localPosition.dy
                          .clamp(0.0, constraints.maxHeight)
                          .toDouble();
                    }
                  },
                  onPointerDown: (e) {
                    _downAt = e.position;
                    _downTime = DateTime.now();
                    _selectingFromBody = false;
                    _mouseSelecting = false;
                    if (effective.readingRuler) {
                      _rulerY.value = e.localPosition.dy
                          .clamp(0.0, constraints.maxHeight)
                          .toDouble();
                    }
                    if (!_hasSelection) _onFreeCurlDown(e);
                  },
                  onPointerMove: (e) {
                    if (effective.readingRuler) {
                      _rulerY.value = e.localPosition.dy
                          .clamp(0.0, constraints.maxHeight)
                          .toDouble();
                    }
                    if (widget.onSelection != null &&
                        e.kind == PointerDeviceKind.mouse &&
                        e.buttons == kPrimaryMouseButton &&
                        (e.position - _downAt).distance >= 6) {
                      if (!_selectingFromBody) _startTextSelection(_downAt);
                      if (_selectingFromBody) {
                        _mouseSelecting = true;
                        _extendBodySelection(e.position);
                        return;
                      }
                    }
                    _onFreeCurlMove(e);
                  },
                  onPointerCancel: (_) {
                    _resetFreeCurl();
                    if (_selectingFromBody) _dismissTextSelection();
                  },
                  onPointerUp: (e) {
                    _endFreeCurl();
                    if (_selectingFromBody) {
                      if (_mouseSelecting) _publishTextSelection(e.position);
                      return;
                    }
                    final delta = e.position - _downAt;
                    if (!scrollFlow &&
                        mode == PageTurnMode.none &&
                        !_hasSelection &&
                        delta.dx.abs() > 50 &&
                        delta.dx.abs() > delta.dy.abs()) {
                      if (delta.dx < 0) {
                        nextPage();
                      } else {
                        previousPage();
                      }
                      return;
                    }
                    final moved = (e.position - _downAt).distance;
                    final dt = DateTime.now().difference(_downTime);
                    if (moved > 14 || dt > const Duration(milliseconds: 450)) {
                      return;
                    }
                    _handleTap(e.localPosition, constraints, pag);
                  },
                  // 与 PageView 同构的自定义横向视口，但 cacheExtent = 一页：
                  // 相邻页在空闲帧就完成构建（分页/排版/对齐补偿），翻页拖动
                  // 全程只有滚动合成，不再有「拖到一半才建新页」的掉帧尖峰
                  // （实测 build P95 12ms 来自拖动中途的整页构建）。
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onLongPressStart: widget.onSelection == null
                        ? null
                        : (details) {
                            if (!_selectingFromBody) {
                              _startTextSelection(details.globalPosition);
                            }
                          },
                    onLongPressMoveUpdate: widget.onSelection == null
                        ? null
                        : (details) =>
                              _extendBodySelection(details.globalPosition),
                    onLongPressEnd: widget.onSelection == null
                        ? null
                        : (details) {
                            if (_selectingFromBody && !_mouseSelecting) {
                              _publishTextSelection(details.globalPosition);
                            }
                          },
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _onScrollNotification,
                      child: Scrollable(
                        controller: _pc,
                        axisDirection: scrollFlow
                            ? AxisDirection.down
                            : AxisDirection.right,
                        // 长按与横滑竞争时，滚动仍从按下的位置开始。
                        dragStartBehavior: widget.onSelection == null
                            ? DragStartBehavior.start
                            : DragStartBehavior.down,
                        // 滚动模式：纵向连续滚动；分页模式按翻页效果选择物理。
                        physics: scrollFlow
                            ? const ClampingScrollPhysics()
                            : mode == PageTurnMode.freeCurl ||
                                  mode == PageTurnMode.none ||
                                  _freeCurlArmed ||
                                  _freeCurlSettling ||
                                  _hasSelection
                            ? const NeverScrollableScrollPhysics()
                            : const PageScrollPhysics(
                                parent: ClampingScrollPhysics(),
                              ),
                        viewportBuilder: (context, position) => Viewport(
                          // 视口主轴必须和 Scrollable 显式对齐：Viewport 的
                          // axisDirection 默认是 AxisDirection.down，漏掉它
                          // sliver 会竖向排列、而滚动手势走横向——表现就是
                          // 「左右滑，页面上下翻」。
                          axisDirection: scrollFlow
                              ? AxisDirection.down
                              : AxisDirection.right,
                          // 预构建前后两页：翻页目标页在空闲时已就绪，拖动全程
                          // 纯滚动合成（单页缓存会让「下一页的下一页」在拖动
                          // 开始的帧里现建）。
                          cacheExtent: scrollFlow
                              ? constraints.maxHeight * 2
                              : constraints.maxWidth * 2,
                          offset: position,
                          slivers: [
                            SliverFillViewport(
                              viewportFraction: 1,
                              delegate: SliverChildBuilderDelegate((
                                context,
                                index,
                              ) {
                                final content = _buildSpread(
                                  index,
                                  pag,
                                  spec,
                                  columnWidth,
                                  bodyHeight,
                                  scale,
                                  gutter,
                                  headerH,
                                  footerH,
                                  textAreaH,
                                );
                                return AnimatedBuilder(
                                  animation: _pc,
                                  child: content,
                                  builder: (context, child) => _applyTurnEffect(
                                    index,
                                    constraints.maxWidth,
                                    child!,
                                  ),
                                );
                              }, childCount: itemCount),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                // 折角叠加层：纸张背面压在新页之上，所以必须画在滚动区外面。
                ValueListenableBuilder<CurlRenderState?>(
                  valueListenable: _curlFrame,
                  builder: (context, frame, _) {
                    if (frame == null) return const SizedBox.shrink();
                    return IgnorePointer(
                      child: CustomPaint(
                        painter: CurlTurnPainter(frame),
                        size: Size.infinite,
                      ),
                    );
                  },
                ),
                // 随手仿真：盖住滚动区，用真实页面现场裁剪/镜像。
                if (_freeCurlOldPage != null && _freeCurlNewPage != null)
                  Positioned.fill(
                    child: FreeCurlOverlay(
                      oldPage: _freeCurlOldPage!,
                      newPage: _freeCurlNewPage!,
                      frame: _freeCurlFrame,
                      background: widget.theme.background,
                    ),
                  ),
                if (effective.paragraphFocus) _paragraphFocusOverlay(),
                if (effective.readingRuler) _readingRulerOverlay(effective),
                Positioned.fill(
                  child: Listener(
                    onPointerDown: _beginSelectionHandle,
                    onPointerMove: _moveSelectionHandle,
                    onPointerUp: _endSelectionHandle,
                    onPointerCancel: _endSelectionHandle,
                    child: ValueListenableBuilder<(Offset?, Offset?)>(
                      valueListenable: _selectionHandles,
                      builder: (context, handles, _) => Stack(
                        clipBehavior: Clip.none,
                        children: [
                          if (handles.$1 case final start?)
                            _selectionHandle(
                              start,
                              leading: true,
                              size: _curlPageSize!,
                            ),
                          if (handles.$2 case final end?)
                            _selectionHandle(
                              end,
                              leading: false,
                              size: _curlPageSize!,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // ---- 实时预览 / 分帧重排 ----

  /// 页面内容刷新记号：预览页与分帧分页结果只刷新页面区域。
  void _bumpPage() {
    if (mounted) _pageRevision.value++;
  }

  /// 预览页请求（同一帧多次请求只跑最后一次）。
  ({
    ReadingSettings settings,
    ReaderTypeSpec spec,
    Size size,
    double scale,
    double headerH,
    double footerH,
    double bodyExpanded,
  })?
  _previewRequest;
  bool _previewScheduled = false;
  int? _previewKey;

  void _schedulePreview(
    ReadingSettings settings,
    ReaderTypeSpec spec,
    Size size,
    double scale,
    double headerH,
    double footerH,
    double bodyExpanded,
  ) {
    final key = Object.hash(
      settings,
      size,
      scale,
      _chapterIdx,
      _anchorChapterOffset(),
    );
    if (_previewKey == key && _previewPage != null) return;
    _previewKey = key;
    _previewRequest = (
      settings: settings,
      spec: spec,
      size: size,
      scale: scale,
      headerH: headerH,
      footerH: footerH,
      bodyExpanded: bodyExpanded,
    );
    if (_previewScheduled) return;
    _previewScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _previewScheduled = false;
      if (!mounted) return;
      final request = _previewRequest;
      if (request == null) return;
      _previewRequest = null;
      final page = _computePreviewPage(
        request.settings,
        request.spec,
        request.size,
        request.scale,
        request.headerH,
        request.footerH,
        request.bodyExpanded,
      );
      if (!mounted || page == null) return;
      _previewPage = page;
      _bumpPage();
    });
  }

  /// 只排「当前阅读位置所在的一页」。
  PreviewPageData? _computePreviewPage(
    ReadingSettings settings,
    ReaderTypeSpec spec,
    Size size,
    double scale,
    double headerH,
    double footerH,
    double bodyExpanded,
  ) {
    if (_chapterIdx < 0 || _chapterIdx >= widget.chapters.length) return null;
    final total = Stopwatch()..start();
    final layout = _layoutOf(_chapterIdx, spec, size);
    final layoutUs = total.elapsedMicroseconds;
    final measurement = _paginator.measurementFor(
      layout: layout,
      chapterIdx: _chapterIdx,
      width: size.width,
      textScale: scale,
    );
    var display = layout.displayOfChapter(_anchorChapterOffset());
    display = layout.snapPageStart(display);
    final anchor = _snapDisplayToLine(layout, measurement, display);
    final packed = measurement.packPageExact(
      layout: layout,
      startDisplay: anchor.start,
      startIndex: anchor.index,
      maxHeight: size.height,
      width: size.width,
      textScale: scale,
    );
    final (page, pages) = _pageNumbersFor(anchor.start);
    debugPreviewCount++;
    debugPreviewLayoutUs += layoutUs;
    debugPreviewTotalUs += total.elapsedMicroseconds;
    return PreviewPageData(
      chapterIdx: _chapterIdx,
      layout: layout,
      start: anchor.start,
      end: packed.end,
      page: page,
      pages: pages,
      headerH: headerH,
      footerH: footerH,
      width: size.width,
      scale: scale,
      settings: settings,
      stretch: _stretchFor(
        packed.height,
        bodyExpanded,
        (spec.bodyStyle.fontSize ?? 16) * (spec.bodyStyle.height ?? 1.2),
      ),
    );
  }

  /// 显示偏移吸附到行首（避免预览从一行中间开始）。
  ({int start, int index}) _snapDisplayToLine(
    ChapterLayout layout,
    ChapterMeasurement measurement,
    int display,
  ) {
    final paragraphs = layout.paragraphs;
    if (paragraphs.isEmpty) return (start: 0, index: 0);
    var lo = 0;
    var hi = paragraphs.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (paragraphs[mid].displayEnd > display) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    final index = lo.clamp(0, paragraphs.length - 1);
    final paragraph = paragraphs[index];
    // 锚点落在段距占位/缩进里：从这一段的缩进起点起页（带缩进）。
    if (display <= paragraph.indentStart) {
      return (start: paragraph.indentStart, index: index);
    }
    // 行首以缩进起点为基准（测量已带上缩进字符，见
    // ParagraphMeasurement.lineStarts）。
    final local = (display - paragraph.indentStart).clamp(
      0,
      paragraph.displayEnd - paragraph.indentStart,
    );
    final m = measurement.ensure(layout, index);
    final line = m.lineIndexOf(local);
    // 首行同样从缩进起点起页。
    if (line == 0) {
      return (start: paragraph.indentStart, index: index);
    }
    final start = paragraph.indentStart + m.lineStarts[line];
    return (start: start, index: index);
  }

  /// 诊断：实时预览页的计算次数/总耗时/其中布局耗时（基准用）。
  static int debugPreviewCount = 0;
  static int debugPreviewTotalUs = 0;
  static int debugPreviewLayoutUs = 0;
  static int debugReflowCount = 0;

  /// 当前阅读位置（章内字符偏移）。
  int _anchorChapterOffset() =>
      _everReported ? _lastOffset : widget.initialOffset;

  /// 预览页的页码：沿用当前正式分页里的页码（避免拖动时页码乱跳）。
  (int, int) _pageNumbersFor(int display) {
    final pag = _pagination;
    if (pag != null && _paginationChapter == _chapterIdx) {
      final page = pag.pageOfOffset(display).clamp(0, pag.pageCount - 1);
      return (page + 1, pag.pageCount);
    }
    return (1, 1);
  }

  Timer? _reflowDebounce;
  int _reflowToken = 0;
  int? _reflowKey;
  bool _reflowRunning = false;
  bool _reflowPending = false;

  /// 防抖后启动全章分帧重排（松手/翻页/旋转等）。
  void _scheduleReflow(
    ReadingSettings settings,
    ReaderTypeSpec spec,
    Size size,
    double scale, {
    required bool immediate,
  }) {
    final key = Object.hash(_chapterIdx, size, scale, spec.signature);
    if (_reflowRunning && _reflowKey == key) return;
    if (_reflowPending && _reflowKey == key) return;
    // 版式又变了：让在跑的任务作废，避免用旧结果覆盖新设置。
    if (_reflowRunning && _reflowKey != key) {
      _reflowToken++;
      _reflowRunning = false;
    }
    _reflowKey = key;
    _reflowPending = true;
    _reflowDebounce?.cancel();
    void start() {
      _reflowPending = false;
      if (!mounted) return;
      final token = ++_reflowToken;
      _reflowRunning = true;
      unawaited(_startReflow(token, settings, spec, size, scale));
    }

    if (immediate) {
      WidgetsBinding.instance.addPostFrameCallback((_) => start());
    } else {
      _reflowDebounce = Timer(const Duration(milliseconds: 120), () => start());
    }
  }

  void _cancelReflow() {
    _reflowDebounce?.cancel();
    _reflowDebounce = null;
    if (_reflowRunning || _reflowPending) _reflowToken++;
    _reflowRunning = false;
    _reflowPending = false;
    _reflowKey = null;
  }

  void _clearPreview() {
    if (_previewPage == null && _previewRequest == null) return;
    _previewPage = null;
    _previewRequest = null;
    _previewKey = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pageRevision.value++;
    });
  }

  /// 全章重排入口。精排图片：先把本章图片的尺寸补齐（几十毫秒），再
  /// 排版分页，避免「先按兜底尺寸排、尺寸到了再跳版」。
  Future<void> _startReflow(
    int token,
    ReadingSettings settings,
    ReaderTypeSpec spec,
    Size size,
    double scale,
  ) async {
    final library = widget.images;
    if (library != null &&
        spec.preciseTypesetting &&
        _chapterIdx >= 0 &&
        _chapterIdx < widget.chapters.length) {
      final refs = [
        for (final image in widget.chapters[_chapterIdx].images) image.ref,
      ];
      if (refs.isNotEmpty && !library.hasDimsFor(refs)) {
        await library.ensureDims(refs);
        // 等尺寸期间版式/位置/尺寸又变了：这轮作废（scheduleReflow 的
        // key 变化会发起新一轮）。
        if (!mounted || token != _reflowToken) return;
      }
    }
    final layout = _layoutOf(_chapterIdx, spec, size);
    final key = PaginationKey(
      chapterIdx: _chapterIdx,
      width: size.width,
      height: size.height,
      textScale: scale,
      signature: spec.metricsSignature,
    );
    final cached = _paginator.cached(key);
    if (cached != null) {
      _publishPagination(cached, layout, spec, size, scale);
      _reflowRunning = false;
      _preloadNeighborImageDims(spec);
      return;
    }
    final measurement = _paginator.measurementFor(
      layout: layout,
      chapterIdx: _chapterIdx,
      width: size.width,
      textScale: scale,
    );
    final task = PaginationTask(
      paginator: _paginator,
      layout: layout,
      key: key,
      measurement: measurement,
    );
    final anchor = _anchorChapterOffset();
    await _runReflow(token, task, layout, spec, size, scale, anchor);
    _preloadNeighborImageDims(spec);
  }

  /// 预热图片尺寸（默认相邻章；`includeSelf` 时含本章，落章补齐用）。
  void _preloadNeighborImageDims(
    ReaderTypeSpec spec, {
    bool includeSelf = false,
  }) {
    final library = widget.images;
    if (library == null || !spec.preciseTypesetting) return;
    final targets = <int>[
      if (includeSelf) _chapterIdx,
      _chapterIdx - 1,
      _chapterIdx + 1,
    ];
    for (final neighbor in targets) {
      if (neighbor < 0 || neighbor >= widget.chapters.length) continue;
      final refs = [
        for (final image in widget.chapters[neighbor].images) image.ref,
      ];
      if (refs.isEmpty || library.hasDimsFor(refs)) continue;
      unawaited(library.ensureDims(refs));
    }
  }

  Future<void> _runReflow(
    int token,
    PaginationTask task,
    ChapterLayout layout,
    ReaderTypeSpec spec,
    Size size,
    double scale,
    int anchor,
  ) async {
    while (!task.done) {
      task.advance(const Duration(milliseconds: 4));
      if (!mounted || token != _reflowToken) return;
      if (!task.done) {
        // 让出事件循环：测/装一片，画一帧，不长时间占住 UI 线程。
        await Future<void>.delayed(const Duration(milliseconds: 1));
        if (!mounted || token != _reflowToken) return;
      }
    }
    if (!mounted || token != _reflowToken) return;
    final result = task.result;
    _reflowRunning = false;
    if (result == null) return;
    _publishPagination(result, layout, spec, size, scale, anchor: anchor);
  }

  void _publishPagination(
    Pagination pagination,
    ChapterLayout layout,
    ReaderTypeSpec spec,
    Size size,
    double scale, {
    int? anchor,
  }) {
    _layout = layout;
    _pagination = pagination;
    _paginationChapter = _chapterIdx;
    _layoutSize = size;
    _layoutScale = scale;
    _paginationSignature = spec.metricsSignature;
    _layoutImagesRev = widget.images?.revision ?? 0;
    _layoutDual = _resolvedDoublePage;
    _pendingJump = true;
    _pendingPage = -1;
    _offsetForPending = anchor ?? _anchorChapterOffset();
    // 正在拖动时不撤预览页（否则松手前会闪回已提交排版一帧）。
    if (_livePreview == null) {
      _previewPage = null;
      _previewRequest = null;
      _previewKey = null;
    }
    debugReflowCount++;
    // 页码切换交给页面区域重建后的 _scheduleJump（此时 PageView 有 clients）。
    _bumpPage();
  }

  /// 翻页项（单页 = 一页；双页 = 左右两页）。
  Widget _buildSpread(
    int index,
    Pagination pag,
    ReaderTypeSpec spec,
    double columnWidth,
    double bodyHeight,
    double scale,
    double gutter,
    double headerH,
    double footerH,
    double bodyExpanded,
  ) {
    final spreads = _spreadCount(pag);
    final leading = _leadingSentinels;
    final dual = _resolvedDoublePage;

    if (_hasPrev && index == 0) {
      final prev = _pageOfChapter(
        _chapterIdx - 1,
        spec,
        columnWidth,
        bodyHeight,
        scale,
      );
      final last = prev.pagination.pageCount - 1;
      if (!dual) {
        return _spreadFrame(
          left: _pageWidget(
            _chapterIdx - 1,
            prev.layout,
            prev.pagination,
            last,
            headerH,
            footerH,
            columnWidth,
            scale,
            bodyExpanded,
          ),
          right: null,
          gutter: 0,
        );
      }
      return _dualSpread(
        gutter: gutter,
        headerH: headerH,
        footerH: footerH,
        ctx: _PageCtx(
          chapterIndex: _chapterIdx - 1,
          page: last,
          pages: prev.pagination.pageCount,
          chapterTitle: prev.layout.chapter.title,
          bookPercent: widget.bookPercent,
        ),
        left: _pageBodyFor(
          _chapterIdx - 1,
          prev.layout,
          prev.pagination,
          last,
          columnWidth,
          scale,
          bodyExpanded,
        ),
        right: _blankPage(),
      );
    }
    if (_hasNext && index == spreads + leading) {
      final next = _pageOfChapter(
        _chapterIdx + 1,
        spec,
        columnWidth,
        bodyHeight,
        scale,
      );
      if (!dual) {
        return _spreadFrame(
          left: _pageWidget(
            _chapterIdx + 1,
            next.layout,
            next.pagination,
            0,
            headerH,
            footerH,
            columnWidth,
            scale,
            bodyExpanded,
          ),
          right: null,
          gutter: 0,
        );
      }
      // 左栏留白，内容在右栏：页眉页脚按右栏（本屏第一张内容页）解析。
      return _dualSpread(
        gutter: gutter,
        headerH: headerH,
        footerH: footerH,
        ctx: _PageCtx(
          chapterIndex: _chapterIdx + 1,
          page: 0,
          pages: next.pagination.pageCount,
          chapterTitle: next.layout.chapter.title,
          bookPercent: widget.bookPercent,
        ),
        left: _blankPage(),
        right: _pageBodyFor(
          _chapterIdx + 1,
          next.layout,
          next.pagination,
          0,
          columnWidth,
          scale,
          bodyExpanded,
        ),
      );
    }

    final spread = (index - leading).clamp(0, spreads - 1);
    if (!dual) {
      return _spreadFrame(
        left: _pageWidget(
          _chapterIdx,
          _layout!,
          pag,
          spread,
          headerH,
          footerH,
          columnWidth,
          scale,
          bodyExpanded,
        ),
        right: null,
        gutter: 0,
      );
    }
    final first = spread * 2;
    final second = first + 1;
    return _dualSpread(
      gutter: gutter,
      headerH: headerH,
      footerH: footerH,
      ctx: _PageCtx(
        chapterIndex: _chapterIdx,
        page: first,
        pages: pag.pageCount,
        chapterTitle: _layout!.chapter.title,
        bookPercent: widget.bookPercent,
      ),
      left: _pageBodyFor(
        _chapterIdx,
        _layout!,
        pag,
        first,
        columnWidth,
        scale,
        bodyExpanded,
      ),
      right: second < pag.pageCount
          ? _pageBodyFor(
              _chapterIdx,
              _layout!,
              pag,
              second,
              columnWidth,
              scale,
              bodyExpanded,
            )
          : _blankPage(),
    );
  }

  Widget _spreadFrame({
    required Widget left,
    required Widget? right,
    required double gutter,
    Widget? headerBand,
    Widget? footerBand,
  }) {
    // 每一页都要自带不透明白底：覆盖/仿真翻页时旧页被钉住、新页滑到它
    // 上面，页面若透明，两页正文会叠在一起（仿真翻页截图里的重影）。
    // 垂直留白并入页眉/页脚带（见 _pageContent），这里只保留左右留白，
    // 三段才能各占满整屏宽度。版心高度见 build 里的 textAreaH。
    final effectiveSettings = _livePreview ?? widget.settings;
    final resolvedBg = effectiveSettings.einkMode
        ? const Color(0xFFFFFFFF)
        : (effectiveSettings.customBgColor != null
              ? Color(effectiveSettings.customBgColor!)
              : widget.theme.background);
    final resolvedDark =
        !effectiveSettings.einkMode && resolvedBg.computeLuminance() < 0.35;
    final spineShadowColor = resolvedDark
        ? Colors.black.withValues(alpha: 0.28)
        : Colors.black.withValues(alpha: 0.065);
    Widget spineGutter(double width) => SizedBox(
      key: const ValueKey('double-page-spine-gutter'),
      width: width,
      child: Center(
        child: effectiveSettings.einkMode
            ? Container(
                width: 1,
                height: double.infinity,
                color: const Color(0xFF000000),
              )
            : DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Colors.transparent,
                      spineShadowColor,
                      Colors.transparent,
                    ],
                  ),
                ),
                child: SizedBox(
                  width: width.clamp(0.0, 14.0),
                  height: double.infinity,
                ),
              ),
      ),
    );
    Widget content;
    if (headerBand != null) {
      // 双页：页眉/页脚整屏只有一份（页码等按左页口径，与翻页锚点
      // _report(spread * pagesPerView) 一致），两栏正文并排夹在中间。
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          headerBand,
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: left),
                if (right != null) ...[
                  spineGutter(gutter),
                  Expanded(child: right),
                ],
              ],
            ),
          ),
          footerBand!,
        ],
      );
    } else {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: left),
          if (right != null) ...[
            spineGutter(gutter),
            Expanded(child: right),
          ],
        ],
      );
    }
    return _PageBackground(
      color: resolvedBg,
      imagePath: effectiveSettings.einkMode ? '' : widget.backgroundImage,
      fit: widget.backgroundFit,
      child: Padding(
        padding: EdgeInsets.only(
          left: widget.padding.left,
          right: widget.padding.right,
        ),
        child: content,
      ),
    );
  }

  /// 双页模式下末页不满时的占位（保持左右版式不塌）。
  Widget _blankPage() => const SizedBox.expand(key: ValueKey('blank-page'));

  void _scheduleJump(Pagination pag) {
    _pendingJump = false;
    final layout = _layout!;
    final target = _pendingPage >= 0
        ? _pendingPage.clamp(0, pag.pageCount - 1)
        : pag.pageOfOffset(layout.displayOfChapter(_offsetForPending));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pc.hasClients) return;
      final spread = _spreadOf(target);
      // 目录 / 续读 / 重排定位不算用户翻页：静音并同步落定页。
      _suppressTurnSound = true;
      _pc.jumpToPage(spread + _leadingSentinels);
      _suppressTurnSound = false;
      _report(pag, spread * _pagesPerView);
      // 进度控制器收到目标页后才允许「留在此处」。
      if (_footnoteOrigin != null && !_footnoteReady) {
        setState(() => _footnoteReady = true);
      }
    });
  }

  /// 按当前设置的翻页模式，给第 [index] 页加变换。
  ///
  /// 所有模式都是**左右翻页**：滑动/覆盖/淡入/仿真的位移与旋转全部
  /// 沿横轴（rotateY 折叠 = 沿竖直装订线折页），不存在上下方向的翻页。
  /// 语义与 M5 WebView 版一致：
  /// - 滑动：两页随手指平移（引擎默认，零变换）。
  /// - 覆盖：旧页原地压暗，新页从右侧滑入盖在上面。
  /// - 淡入：两页原地交叉淡入淡出。
  /// - 仿真：纸角跟手折起，背面（整页纹理的镜像）压在新页上，
  ///   折边内侧投影 + 折痕高光；几何见 [CurlGeometry]。
  Widget _applyTurnEffect(int index, double width, Widget child) {
    final current = _livePreview ?? widget.settings;
    if (current.flow == ReadingFlow.scrolled || current.einkMode) return child;
    final mode = current.pageTurnMode;
    if (mode == PageTurnMode.slide || mode == PageTurnMode.none) {
      return child;
    }
    double page = index.toDouble();
    if (_pc.hasClients && _pc.position.haveDimensions) {
      page = _pc.page ?? page;
    }
    final rel = index - page;
    if (rel >= 1 || rel <= -1) return child;

    switch (mode) {
      case PageTurnMode.cover:
        if (rel < 0) {
          // 旧页抵消滚动位移（原地不动）+ 压暗；新页自然滑入盖在上面
          final t = -rel;
          return Transform.translate(
            offset: Offset(-rel * width, 0),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.15 * t),
              ),
              child: child,
            ),
          );
        }
        return child;
      case PageTurnMode.fade:
        // 两页都抵消滚动位移（原地），交叉淡入淡出
        return Transform.translate(
          offset: Offset(-rel * width, 0),
          child: Opacity(
            opacity: (1 - rel.abs()).clamp(0.0, 1.0),
            child: child,
          ),
        );
      case PageTurnMode.curl:
      case PageTurnMode.freeCurl:
        if (rel >= 0) return child;
        // 旧页原地不动（覆盖式）；折页纸背由叠加层画在新页之上。
        // 新页滑到折线右侧，折页盖住折线左侧的接缝，
        // 观感是「右缘被掀起、沿竖直折线折过去」。
        return Transform.translate(
          offset: Offset(-rel * width, 0),
          child: child,
        );
      case PageTurnMode.slide:
      case PageTurnMode.none:
        return child;
    }
  }

  /// 一页：页眉 + 正文（按对齐分组）+ 页脚。
  Widget _pageWidget(
    int chapterIdx,
    ChapterLayout layout,
    Pagination pag,
    int page,
    double headerH,
    double footerH,
    double width,
    double scale,
    double bodyExpanded, [
    ReadingSettings? settings,
  ]) {
    final (start, end) = pag.rangeOf(page);
    final content = _pageContent(
      chapterIdx,
      layout,
      start,
      end,
      page,
      pag.pageCount,
      headerH,
      footerH,
      width,
      scale,
      settings ?? widget.settings,
      stretch: _stretchFor(
        pag.heightOf(page),
        bodyExpanded,
        (layout.spec.bodyStyle.fontSize ?? 16) *
            (layout.spec.bodyStyle.height ?? 1.2),
      ),
    );
    return content;
  }

  /// 双页用：一栏正文（不带页眉页脚——带由 [_spreadFrame] 整屏画一份）。
  Widget _pageBodyFor(
    int chapterIdx,
    ChapterLayout layout,
    Pagination pag,
    int page,
    double width,
    double scale,
    double bodyExpanded, [
    ReadingSettings? settings,
  ]) {
    final (start, end) = pag.rangeOf(page);
    return _pageBody(
      chapterIdx,
      layout,
      start,
      end,
      page,
      width,
      scale,
      settings ?? widget.settings,
      stretch: _stretchFor(
        pag.heightOf(page),
        bodyExpanded,
        (layout.spec.bodyStyle.fontSize ?? 16) *
            (layout.spec.bodyStyle.height ?? 1.2),
      ),
    );
  }

  /// 双页翻页项：整屏页眉/页脚 + 左右两栏正文。
  ///
  /// 页眉页脚的内容按 [ctx]（本屏第一张可见内容页）解析。
  Widget _dualSpread({
    required double gutter,
    required double headerH,
    required double footerH,
    required _PageCtx ctx,
    required Widget left,
    required Widget? right,
  }) {
    return _spreadFrame(
      left: left,
      right: right,
      gutter: gutter,
      headerBand: _runningBand(
        header: true,
        ctx: ctx,
        settings: widget.settings,
        height: headerH,
      ),
      footerBand: _runningBand(
        header: false,
        ctx: ctx,
        settings: widget.settings,
        height: footerH,
      ),
    );
  }

  /// 指定起止的一页（预览页也走这里，保证与正式排版同一套渲染）。
  ///
  /// 单页模式/预览单栏用：页眉页脚每页自带。双页模式的整屏单份带
  /// 由 [_spreadFrame] 组装（见 [_buildSpread]）。
  Widget _pageContent(
    int chapterIdx,
    ChapterLayout layout,
    int start,
    int end,
    int page,
    int pages,
    double headerH,
    double footerH,
    double width,
    double scale,
    ReadingSettings settings, {
    double stretch = 1,
  }) {
    final pageCtx = _PageCtx(
      chapterIndex: chapterIdx,
      page: page,
      pages: pages,
      chapterTitle: layout.chapter.title,
      bookPercent: widget.bookPercent,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 页眉带：从屏幕最上沿开始，高度 = max(页眉上边距, 安全区) +
        // 页眉文字；带底 = 页眉文字底部，正文的顶边与它同一条线。
        // 页眉三槽全关时只留同高透明占位（安全区仍要扣）。
        _runningBand(
          header: true,
          ctx: pageCtx,
          settings: settings,
          height: headerH,
        ),
        // 正文上/下边距：分别是「正文文字顶部距页眉文字底部」「正文
        // 文字底部距页脚文字顶部」。
        Expanded(
          child: _pageBody(
            chapterIdx,
            layout,
            start,
            end,
            page,
            width,
            scale,
            settings,
            stretch: stretch,
          ),
        ),
        // 页脚带：高度 = 页脚文字 + max(页脚下边距, 安全区)，带顶 =
        // 页脚文字顶部（与正文底边同一条线），贯到屏幕最下沿。
        _runningBand(
          header: false,
          ctx: pageCtx,
          settings: settings,
          height: footerH,
        ),
      ],
    );
  }

  /// 页眉/页脚带：几何与 [_runningHeight] 一致（带高 = 边距 + 文字）。
  ///
  /// 槽位全关时只留同高透明占位（安全区仍要扣）。
  Widget _runningBand({
    required bool header,
    required _PageCtx ctx,
    required ReadingSettings settings,
    required double height,
  }) {
    final visible = header
        ? _headerVisible(settings)
        : _footerVisible(settings);
    final showDivider = visible && settings.headerFooterDivider;
    final dividerColor = widget.theme.foreground.withValues(
      alpha: widget.theme.isDark ? 0.14 : 0.12,
    );
    return SizedBox(
      height: height,
      child: visible
          ? DecoratedBox(
              decoration: showDivider
                  ? BoxDecoration(
                      border: header
                          ? Border(
                              bottom: BorderSide(
                                color: dividerColor,
                                width: 0.5,
                              ),
                            )
                          : Border(
                              top: BorderSide(
                                color: dividerColor,
                                width: 0.5,
                              ),
                            ),
                    )
                  : const BoxDecoration(),
              child: Padding(
                padding: EdgeInsets.only(
                  top: header ? settings.headerMarginTop : 0,
                  bottom: header ? 0 : settings.footerMarginBottom,
                ),
                child: _runningBlock(
                  header: header,
                  ctx: ctx,
                  settings: settings,
                ),
              ),
            )
          : null,
    );
  }

  /// 正文区（页眉/页脚带之间的部分），不带 Expanded，由调用方包进
  /// Flex：单页在页 Column 里包 Expanded；双页由 [_spreadFrame] 的
  /// Row 包 Expanded（两栏正文并排，页眉页脚整屏一份）。
  Widget _pageBody(
    int chapterIdx,
    ChapterLayout layout,
    int start,
    int end,
    int page,
    double width,
    double scale,
    ReadingSettings settings, {
    double stretch = 1,
  }) {
    final runs = _buildRuns(layout, start, end, width, scale, stretch: stretch);
    return Padding(
      padding: EdgeInsets.only(
        top: settings.marginTop,
        bottom: settings.marginBottom,
      ),
      child: ClipRect(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < runs.length; i++) ...[
              if (runs[i].gapBefore > 0.5) SizedBox(height: runs[i].gapBefore),
              // 按自然高度渲染，不再用「排版器量出的高度」定死：
              // 真机字体逐行取整会让实际渲染略高于 TextPainter
              // 测量，定高盒子会把最后一行裁掉半个字（实测）。
              // 分页时已在页底留了半行安全余量吸收这部分误差。
              // stretch 把装箱零头摊进行距/段距。
              _runWidget(
                chapterIdx: chapterIdx,
                layout: layout,
                run: runs[i],
                runIndex: i,
                page: page,
                width: width,
                scale: scale,
                stretch: stretch,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 一页按「连续同对齐」分组，每组一个可选中文本块。
  ///
  /// [stretch] 会等比放大组间距（渲染与划线命中共用本方法，保持一致）。
  List<_PageRun> _buildRuns(
    ChapterLayout layout,
    int start,
    int end,
    double width,
    double scale, {
    double stretch = 1,
  }) {
    final realEnd = math.min(end, layout.displayText.length);
    final runs = <_PageRun>[];
    LayoutParagraph? prev;
    for (final p in layout.paragraphs) {
      if (p.displayEnd <= start) {
        prev = p;
        continue;
      }
      if (p.displayStart >= realEnd) break;
      // 页面从缩进之前开始（断页点在上一段文本末尾）时，run 从缩进
      // 起点开始——页首段落才能带上首行缩进；段中照旧从正文起点开始。
      final from = start <= p.indentStart
          ? p.indentStart
          : math.max(p.displayStart, start);
      final to = math.min(p.displayEnd, realEnd);
      if (to > from) {
        if (runs.isNotEmpty && prev != null && runs.last.align == p.align) {
          runs.last.rangeEnd = to;
          runs.last.paragraphs.add(p);
        } else {
          runs.add(
            _PageRun(
              start: from,
              rangeEnd: to,
              align: p.align,
              gapBefore:
                  (runs.isEmpty || prev == null
                      ? 0
                      : _gapBetween(prev, p, layout.spec)) *
                  stretch,
              paragraphs: [p],
            ),
          );
        }
        for (final cut in layout.forcedBreaks(p, from, to, width, scale)) {
          runs.last.rangeEnd = cut;
          runs.add(
            _PageRun(
              start: cut,
              rangeEnd: to,
              align: p.align,
              gapBefore: 0,
              paragraphs: [p],
            ),
          );
        }
      }
      prev = p;
    }
    // 页尾的段间占位去掉（否则页底多一行）
    if (runs.isNotEmpty) {
      var e = runs.last.rangeEnd;
      while (e > runs.last.start &&
          (layout.displayText[e - 1] == '\n' ||
              layout.displayText[e - 1] == '\u200B')) {
        e--;
      }
      runs.last.rangeEnd = e;
    }
    return runs;
  }

  static double _gapBetween(
    LayoutParagraph prev,
    LayoutParagraph next,
    ReaderTypeSpec spec,
  ) {
    if (spec.preciseTypesetting) {
      final n = next.source.style;
      final p = prev.source.style;
      final before = n != null
          ? (n.marginTop ?? 0)
          : (next.isHeading ? spec.headingMarginTop : spec.paragraphSpacing);
      final after = p != null
          ? (p.marginBottom ?? 0)
          : (prev.isHeading ? spec.headingMarginBottom : 0.0);
      return math.max(before, after);
    }
    final before = next.isHeading
        ? spec.headingMarginTop
        : spec.paragraphSpacing;
    final after = prev.isHeading ? spec.headingMarginBottom : 0.0;
    return math.max(before, after);
  }

  /// 单个对齐段：带段落样式、划线与朗读高亮的可选中文本。
  Widget _runWidget({
    required int chapterIdx,
    required ChapterLayout layout,
    required _PageRun run,
    required int runIndex,
    required int page,
    required double width,
    required double scale,
    double stretch = 1,
  }) {
    final text = layout.displayText.substring(run.start, run.rangeEnd);
    if (text.isEmpty) return const SizedBox.shrink();
    final spans = _runSpans(
      layout,
      run,
      chapterIdx,
      stretch: stretch,
      justify: _justifyFor(layout, run, chapterIdx, width, scale),
    );
    final content = RichText(
      textAlign: run.align,
      textScaler: TextScaler.linear(scale),
      text: TextSpan(style: layout.spec.bodyStyle, children: spans),
    );
    // 精排图片：本 run 里有图片占位符时，包一层图片绘制层（文字排版
    // 完全不变，图片画在占位行上）。
    final placements = <LayoutImage>[
      for (final paragraph in run.paragraphs) ...paragraph.images,
    ];
    Widget result =
        widget.images != null && placements.any((image) => image.ref != null)
        ? _ImageRunHost(
            hosts: _imageRuns,
            run: run,
            placements: placements,
            library: widget.images!,
            dimInDark: widget.theme.isDark && widget.nightImageDim,
            child: content,
          )
        : content;
    if (_previewPage == null &&
        (widget.onSelection != null ||
            widget.marks.isNotEmpty ||
            widget.chapters[chapterIdx].footnotes.isNotEmpty ||
            (_livePreview ?? widget.settings).paragraphFocus)) {
      result = _SelectionRun(
        key: ValueKey('run-$chapterIdx-$page-$runIndex'),
        runs: _selectionRuns,
        chapter: chapterIdx,
        page: page,
        layout: layout,
        run: run,
        child: result,
      );
    }
    final stripes = <(int, int, Color, bool)>[];
    for (final mark in widget.marks) {
      if (mark.underline || mark.chapterIndex != chapterIdx) continue;
      final start = layout.displayOfChapter(mark.start);
      final end = layout.displayOfChapter(mark.end);
      for (final paragraph in layout.paragraphs) {
        if (paragraph.displayEnd <= run.start ||
            paragraph.displayStart >= run.rangeEnd) {
          continue;
        }
        var body = paragraph.displayStart;
        while (body < paragraph.displayEnd &&
            _isIndentChar(layout.displayText.codeUnitAt(body))) {
          body++;
        }
        final from = math.max(math.max(start, body), run.start);
        final to = math.min(math.min(end, paragraph.displayEnd), run.rangeEnd);
        if (from < to) {
          stripes.add((
            from - run.start,
            to - run.start,
            mark.color,
            mark.marker,
          ));
        }
      }
    }
    if (stripes.isNotEmpty) {
      result = _MarkerStripe(ranges: stripes, child: result);
    }
    final bodyFontStyle = widget.settings.bodyFontStyle;
    if (bodyFontStyle != BodyFontStyle.none) {
      final lineRanges = <(int, int)>[];
      for (final paragraph in layout.paragraphs) {
        if (paragraph.isHeading) continue;
        if (paragraph.displayEnd <= run.start ||
            paragraph.displayStart >= run.rangeEnd) {
          continue;
        }
        var start = math.max(paragraph.displayStart, run.start);
        final end = math.min(paragraph.displayEnd, run.rangeEnd);
        while (start < end &&
            _isIndentChar(layout.displayText.codeUnitAt(start))) {
          start++;
        }
        // 按图片占位符分段，避免图片下方出现正文字体下划线
        var segStart = start;
        for (var i = start; i < end; i++) {
          if (layout.imageAt(i) != null) {
            if (i > segStart) {
              lineRanges.add((segStart - run.start, i - run.start));
            }
            segStart = i + 1;
          }
        }
        if (end > segStart) {
          lineRanges.add((segStart - run.start, end - run.start));
        }
      }
      if (lineRanges.isNotEmpty) {
        result = _BodyFontLine(
          ranges: lineRanges,
          style: bodyFontStyle,
          color: widget.theme.foreground.withValues(alpha: 0.45),
          child: result,
        );
      }
    }
    return result;
  }

  RenderBox? get _selectionBox =>
      _selectionViewport.currentContext?.findRenderObject() as RenderBox?;

  // 相邻页提前构建，命中与手柄定位只看当前屏的真实文字。
  Iterable<_SelectionRunState> get _visibleSelectionRuns sync* {
    final pag = _pagination;
    final box = _selectionBox;
    if (pag == null || box == null || !box.hasSize) return;
    final firstPage = _currentPage(pag);
    for (final state in _selectionRuns) {
      final run = state.widget;
      if (run.chapter != _chapterIdx ||
          run.page < firstPage ||
          run.page >= firstPage + _pagesPerView) {
        continue;
      }
      final paragraph = state.paragraph;
      if (paragraph == null || !paragraph.hasSize) continue;
      final origin = box.globalToLocal(paragraph.localToGlobal(Offset.zero));
      if ((origin & paragraph.size).overlaps(Offset.zero & box.size)) {
        yield state;
      }
    }
  }

  _SelectionRunState? _selectionRunAt(Offset global, {bool exact = false}) {
    _SelectionRunState? closest;
    var best = double.infinity;
    for (final state in _visibleSelectionRuns) {
      final paragraph = state.paragraph!;
      final point = paragraph.globalToLocal(global);
      if ((Offset.zero & paragraph.size).contains(point)) return state;
      if (exact) continue;
      final clamped = Offset(
        point.dx.clamp(0.0, paragraph.size.width),
        point.dy.clamp(0.0, paragraph.size.height),
      );
      final distance = (clamped - point).distanceSquared;
      if (distance < best) {
        closest = state;
        best = distance;
      }
    }
    return closest;
  }

  void _startTextSelection(Offset global) {
    final hit = _selectionRunAt(global, exact: true);
    if (hit == null) return;
    final paragraph = hit.paragraph!;
    final local = paragraph.globalToLocal(global);
    final word = paragraph.getWordBoundary(
      paragraph.getPositionForOffset(local),
    );
    if (!word.isValid || word.isCollapsed) return;
    // 正文 run 占满列宽，但长按行尾的大片留白不应选中最后一个字。
    if (!paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: word.start, extentOffset: word.end),
        )
        .any((box) => box.toRect().inflate(8).contains(local))) {
      return;
    }
    final run = hit.widget;
    final start = run.chapterOffset(word.start);
    final end = run.chapterOffset(word.end);
    if (start >= end ||
        widget.chapters[run.chapter].text
            .substring(start, end)
            .trim()
            .isEmpty) {
      return;
    }
    _resetFreeCurl();
    _selectingFromBody = true;
    _bodySelectionStart = _selectionStart = (
      chapter: run.chapter,
      offset: start,
    );
    _bodySelectionEnd = _selectionEnd = (chapter: run.chapter, offset: end);
    widget.onSelectionClear?.call();
    _bumpPage();
  }

  Offset? _selectionHandlePosition(
    _SelectionPoint point, {
    required bool leading,
  }) {
    final box = _selectionBox;
    if (box == null) return null;
    Offset? fallback;
    int? closestBoundary;
    for (final state in _visibleSelectionRuns) {
      final run = state.widget;
      if (run.chapter != point.chapter) continue;
      final display = run.layout.displayOfChapter(point.offset);
      final (pageStart, pageEnd) = _pagination!.rangeOf(run.page);
      if (display < pageStart || display > pageEnd) continue;
      final offset = display - run.run.start;
      final length = run.run.rangeEnd - run.run.start;
      // 段间占位符可能被分页器分到页首/页尾，但没有对应的字形。
      if ((offset < 0 && display != pageStart) ||
          (offset > length && display != pageEnd)) {
        continue;
      }
      final paragraph = state.paragraph!;
      final caret = TextPosition(
        offset: offset.clamp(0, length),
        affinity: leading ? TextAffinity.downstream : TextAffinity.upstream,
      );
      final anchor =
          paragraph.getOffsetForCaret(caret, Rect.zero) +
          Offset(0, paragraph.getFullHeightForCaret(caret));
      final local = box.globalToLocal(paragraph.localToGlobal(anchor));
      if (leading
          ? offset >= 0 && offset < length
          : offset > 0 && offset <= length) {
        return local;
      }
      final distance = (offset - caret.offset).abs();
      if (closestBoundary == null || distance < closestBoundary) {
        closestBoundary = distance;
        fallback = local;
      }
    }
    return fallback;
  }

  void _syncSelectionHandles() {
    final start = _selectionStart;
    final end = _selectionEnd;
    if (start == null || end == null) return;
    final startPos = _selectionHandlePosition(start, leading: true);
    final endPos = _selectionHandlePosition(end, leading: false);
    // 松手前保留当前手柄的命中对象，跨章重建期间也不会丢掉指针。
    final dragPos = _handlePointerPosition;
    final localDrag = dragPos == null
        ? null
        : _selectionBox?.globalToLocal(dragPos);
    _selectionHandles.value = (
      startPos ?? (_draggingStart ? localDrag : null),
      endPos ?? (_draggingStart ? null : localDrag),
    );
  }

  void _beginSelectionHandle(PointerDownEvent event) {
    if (_handlePointer != null || event.buttons != kPrimaryButton) return;
    final box = _selectionBox;
    if (box == null) return;
    final (start, end) = _selectionHandles.value;
    final touch = box.globalToLocal(event.position);
    // 单字选区的两侧触控区域会重叠，选中离手指更近的手柄。
    final leading =
        end == null ||
        (start != null &&
            (touch - start - const Offset(-9, 9)).distanceSquared <
                (touch - end - const Offset(9, 9)).distanceSquared);
    final anchor = leading ? start : end;
    if (anchor == null) return;
    _handlePointer = event.pointer;
    _draggingStart = leading;
    _handlePointerPosition = event.position;
    _handleDragOffset = box.localToGlobal(anchor) - event.position;
    widget.onSelectionClear?.call();
  }

  Widget _selectionHandle(
    Offset anchor, {
    required bool leading,
    required Size size,
  }) {
    const hitSize = 40.0;
    final handleX = anchor.dx + (leading ? -9 : 9);
    final left = (handleX - hitSize / 2).clamp(
      0.0,
      math.max(0.0, size.width - hitSize),
    );
    final top = (anchor.dy - 8).clamp(
      0.0,
      math.max(0.0, size.height - hitSize),
    );
    return Positioned(
      key: ValueKey('selection-handle-${leading ? 'start' : 'end'}'),
      left: left.toDouble(),
      top: top.toDouble(),
      width: hitSize,
      height: hitSize,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: handleX - left - 9,
              top: anchor.dy - top,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: widget.theme.accent,
                  borderRadius: BorderRadius.only(
                    topLeft: leading ? const Radius.circular(9) : Radius.zero,
                    topRight: leading ? Radius.zero : const Radius.circular(9),
                    bottomLeft: const Radius.circular(9),
                    bottomRight: const Radius.circular(9),
                  ),
                ),
                child: const SizedBox(width: 18, height: 18),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _moveSelectionHandle(PointerMoveEvent event) {
    if (event.pointer != _handlePointer) return;
    _handlePointerPosition = event.position;
    final box = _selectionBox;
    if (box == null) return;
    final local = box.globalToLocal(event.position);
    final right = local.dx >= box.size.width - 22;
    final left = local.dx <= 22;
    // 双页左栏的底部应先允许用户拖进右栏；整屏右侧才是向后翻页边缘。
    final top =
        local.dy <= math.max(24, _lastHeaderH + widget.settings.marginTop - 4);
    final bottom =
        local.dy >=
        box.size.height -
            math.max(24, _lastFooterH + widget.settings.marginBottom - 4);
    final edge =
        right ||
            (bottom && (_pagesPerView == 1 || local.dx >= box.size.width / 2))
        ? 1
        : left || (top && (_pagesPerView == 1 || local.dx < box.size.width / 2))
        ? -1
        : 0;
    if (edge != _selectionEdge) {
      _cancelSelectionTurn();
      _selectionEdge = edge;
      if (edge != 0) {
        _selectionTurnTimer = Timer(
          const Duration(milliseconds: 420),
          () => _turnWhileSelecting(edge),
        );
      }
    }
    if (edge != 0) return;

    final point = _selectionPointAt(event.position + _handleDragOffset);
    if (point != null) _setDraggedEndpoint(point);
  }

  _SelectionPoint? _selectionPointAt(Offset global) {
    final hit = _selectionRunAt(global);
    if (hit == null) return null;
    final paragraph = hit.paragraph!;
    final textPosition = paragraph.getPositionForOffset(
      paragraph.globalToLocal(global),
    );
    return (
      chapter: hit.widget.chapter,
      offset: hit.widget.chapterOffset(textPosition.offset),
    );
  }

  void _extendBodySelection(Offset global) {
    if (!_selectingFromBody) return;
    final point = _selectionPointAt(global);
    if (point == null) return;
    final start = _bodySelectionStart!;
    final end = _bodySelectionEnd!;
    final expandedStart = _comparePoints(point, start) < 0 ? point : start;
    final expandedEnd = _comparePoints(point, end) > 0 ? point : end;
    if (_selectionStart == expandedStart && _selectionEnd == expandedEnd) {
      return;
    }
    _selectionStart = expandedStart;
    _selectionEnd = expandedEnd;
    _bumpPage();
  }

  bool _setDraggedEndpoint(_SelectionPoint point) {
    final start = _selectionStart;
    final end = _selectionEnd;
    if (start == null || end == null) return false;
    if (_draggingStart) {
      if (_comparePoints(point, end) >= 0) return false;
      if (start == point) return true;
      _selectionStart = point;
    } else {
      if (_comparePoints(point, start) <= 0) return false;
      if (end == point) return true;
      _selectionEnd = point;
    }
    _bumpPage();
    return true;
  }

  void _turnWhileSelecting(int direction) {
    final pag = _pagination;
    final layout = _layout;
    if (!mounted ||
        _handlePointer == null ||
        pag == null ||
        layout == null ||
        !_pc.hasClients ||
        _pendingJump) {
      return;
    }
    final target = _spreadOf(_currentPage(pag)) + direction;
    final _SelectionPoint boundary;
    if (target < 0) {
      if (!_hasPrev) {
        _setDraggedEndpoint((chapter: _chapterIdx, offset: 0));
        return;
      }
      final chapter = _chapterIdx - 1;
      boundary = (
        chapter: chapter,
        offset: widget.chapters[chapter].text.length,
      );
    } else if (target >= _spreadCount(pag)) {
      if (!_hasNext) {
        _setDraggedEndpoint((
          chapter: _chapterIdx,
          offset: widget.chapters[_chapterIdx].text.length,
        ));
        return;
      }
      boundary = (chapter: _chapterIdx + 1, offset: 0);
    } else {
      final page = direction > 0
          ? target * _pagesPerView
          : math.min((target + 1) * _pagesPerView, pag.pageCount) - 1;
      final (start, end) = pag.rangeOf(page);
      boundary = (
        chapter: _chapterIdx,
        offset: layout.chapterOfDisplay(direction > 0 ? start : end),
      );
    }
    if (_setDraggedEndpoint(boundary)) {
      _pc.jumpToPage(target + _leadingSentinels);
      // 从边缘移回正文后才允许再次触发，防止停住时连跳多页。
      _bumpPage();
    }
  }

  void _cancelSelectionTurn() {
    _selectionTurnTimer?.cancel();
    _selectionTurnTimer = null;
    _selectionEdge = 0;
  }

  void _endSelectionHandle(PointerEvent event) {
    if (event.pointer != _handlePointer) return;
    _handlePointer = null;
    _handlePointerPosition = null;
    _cancelSelectionTurn();
    _bumpPage();
    _publishTextSelection(event.position);
  }

  void _publishTextSelection(Offset anchor) {
    final start = _selectionStart;
    final end = _selectionEnd;
    if (start == null || end == null) return;
    final parts = <String>[];
    for (var i = start.chapter; i <= end.chapter; i++) {
      final text = widget.chapters[i].text;
      parts.add(
        text.substring(
          i == start.chapter ? start.offset : 0,
          i == end.chapter ? end.offset : text.length,
        ),
      );
    }
    final quote = parts.join('\n').trim();
    if (quote.isEmpty) {
      _dismissTextSelection();
      return;
    }
    widget.onSelection?.call(
      NativeSelection(
        chapterIndex: start.chapter,
        endChapterIndex: end.chapter,
        start: start.offset,
        end: end.offset,
        text: quote,
        anchor: anchor,
      ),
    );
  }

  static final _mixedSpacing = RegExp(r'[A-Za-z0-9\s]');

  /// 计算 [run] 末行的两端对齐补偿（无补偿返回空表）。
  ///
  /// 用户口径（2026-11-10）：段落默认左对齐（段末行自然收尾），正文
  /// 两端对齐。引擎的 `TextAlign.justify` 已经把段中的整行撑满版心，
  /// 唯一补不到的是 **被页面截断的段中行**——run 的最后一行在引擎眼里
  /// 是「块末行」，但它其实是段落中段（下一段内容在下一页继续），
  /// 不补会右缘参差。做法：按行量出自然宽度，把余量摊成追加字距。
  /// 段末行（页面截断处恰好在段落末尾）一律不补。
  List<_RunJustify> _justifyFor(
    ChapterLayout layout,
    _PageRun run,
    int chapterIdx,
    double width,
    double scale,
  ) {
    if (run.align != TextAlign.justify ||
        run.paragraphs.isEmpty ||
        run.rangeEnd >= run.paragraphs.last.displayEnd ||
        run.paragraphs.any((p) => p.images.isNotEmpty)) {
      return const [];
    }
    final key = Object.hash(
      identityHashCode(layout),
      chapterIdx,
      run.start,
      run.rangeEnd,
      width,
      scale,
      layout.spec.metricsSignature,
    );
    if (_runJustifyCache.containsKey(key)) return _runJustifyCache[key]!;
    final out = <_RunJustify>[];
    final text = layout.displayText.substring(run.start, run.rangeEnd);
    if (text.isNotEmpty) {
      List<InlineSpan> spansOf(int from, int to) => [
        for (final (a, b, style) in layout.segmentsOf(
          from,
          to,
          textScale: scale,
        ))
          TextSpan(
            text: text.substring(a - run.start, b - run.start),
            style: style,
          ),
      ];
      final painter = TextPainter(
        text: TextSpan(
          style: layout.spec.bodyStyle,
          children: spansOf(run.start, run.rangeEnd),
        ),
        textDirection: TextDirection.ltr,
        // 与真实渲染同对齐（justify）：断行与行宽都按 justify 的标点/空白
        // 压缩口径算，补偿后的行宽才与渲染一致（left 口径会差出一个标点）。
        textAlign: run.align,
        textScaler: TextScaler.linear(scale),
      )..layout(maxWidth: width);
      final metrics = painter.computeLineMetrics();
      if (metrics.isNotEmpty) {
        final last = metrics.last;
        var bumpStart = painter
            .getPositionForOffset(Offset(0, last.baseline - last.ascent + 0.5))
            .offset;
        painter.dispose();
        final lineEnd = text.length;
        // 行首缩进空白不进补偿区间：justify 引擎会无视空白字符上的
        // letterSpacing（实测 NBSP 槽位吃不到字距），只把可见字符区
        // 撑开，缩进保持恰好两字。零宽锚（U+FEFF）同样跳过。
        while (bumpStart < lineEnd &&
            (text[bumpStart] == '\u00A0' ||
                text[bumpStart] == '\u3000' ||
                text[bumpStart] == '\uFEFF')) {
          bumpStart++;
        }
        // 只补前 n-1 个字符：letterSpacing 在末字之后是「尾随间距」，
        // 是看不见的空白（右缘不会因此推进），补进去等于浪费；只补
        // 字与字之间的缝隙，末字的可见右缘才会正好顶到版心。
        // 补偿区间也必须停在字素边界，不能把页尾或禁则断点前的
        // 扩展汉字、组合音标或 emoji 切成两个带不同字距的 span。
        final bumpEnd = bumpStart < lineEnd
            ? lineEnd -
                  text.substring(bumpStart, lineEnd).characters.last.length
            : bumpStart;
        if (bumpEnd > bumpStart) {
          // 自然行宽直接取未补偿排版的行宽：与真实渲染完全同口径
          // （justify 的标点/空白压缩、行尾字距都一致）。
          final natural = last.width;
          // 余量要留出安全边：真机渲染（EditableText/取整）比排版报告的
          // 行宽约宽 5 逻辑像素，按 0.5 字号留边——短行只有一个间隙、
          // 补偿值很大，边留小了整行会折到下一行。
          final precise = layout.spec.preciseTypesetting;
          final fontSize = precise
              ? (run.paragraphs.last.style.fontSize ?? 16) * scale
              : layout.spec.bodyStyle.fontSize ?? 16;
          final safety = 0.5 * fontSize;
          final leftover = width - natural - safety;
          // 精排只给接近整行的中文补小量字距，保留短行与词内原距。
          if (leftover > 1 &&
              (!precise ||
                  (run.paragraphs.last.isProse &&
                      natural >= width * 0.8 &&
                      bumpEnd - bumpStart >= 4 &&
                      !_mixedSpacing.hasMatch(
                        text.substring(bumpStart, lineEnd),
                      )))) {
            final delta = math.min(
              leftover / (bumpEnd - bumpStart),
              fontSize * (precise ? 0.08 : 2),
            );
            out.add(_RunJustify(bumpStart, bumpEnd, delta));
          }
        }
      } else {
        painter.dispose();
      }
    }
    _runJustifyCache[key] = out;
    if (_runJustifyCache.length > 128) _runJustifyCache.clear();
    return out;
  }

  /// 把段落样式与划线/朗读高亮合成为 span 列表。
  ///
  /// [stretch] 等比放大各段的行高（含段距占位行）：行距不影响断行，
  /// 页内容与字符映射不变，只是把页底零头摊进行距（纵向撑满）。
  /// [justify] 非空时给各端行范围内的叶子 span 追加字距（两端对齐补偿）。
  List<InlineSpan> _runSpans(
    ChapterLayout layout,
    _PageRun run,
    int chapterIdx, {
    double stretch = 1,
    List<_RunJustify> justify = const [],
  }) {
    final text = layout.displayText.substring(run.start, run.rangeEnd);
    // 样式分段必须与分页时一致：段距占位行有自己的行高样式
    TextStyle scaled(TextStyle s) => stretch == 1
        ? s
        : s.copyWith(
            height: (s.height ?? layout.spec.bodyStyle.height ?? 1.0) * stretch,
          );
    final segments = <(int, int, TextStyle)>[
      for (final (a, b, style) in layout.segmentsOf(
        run.start,
        run.rangeEnd,
        textScale: _layoutScale,
      ))
        (a - run.start, b - run.start, scaled(style)),
    ];

    final highlights = <(int, int, Color)>[];
    final underlines = <(int, int, Color)>[];
    final dashedLines = <(int, int, Color)>[];
    final wavyLines = <(int, int, Color)>[];
    void addRange(
      List<(int, int, Color)> target,
      int chapterStart,
      int chapterEnd,
      Color color, {
      bool skipLeadingIndent = false,
      bool skipParagraphIndent = false,
    }) {
      if (chapterEnd <= chapterStart) return;
      var ds = layout.displayOfChapter(chapterStart) - run.start;
      final de = layout.displayOfChapter(chapterEnd) - run.start;
      var a = math.max(0, math.min(ds, de));
      final b = math.min(text.length, math.max(ds, de));
      if (skipLeadingIndent && b > a) {
        // 段首缩进不参与朗读高亮：起点钳到该段正文首字（跳过零宽锚 /
        // NBSP 补宽 / 全角半角空格等缩进字符），终点至少保持到起点之后。
        for (final p in layout.paragraphs) {
          if (p.displayEnd <= run.start || p.indentStart >= run.rangeEnd) {
            continue;
          }
          final bodyStart = p.displayStart - run.start;
          if (bodyStart > a && bodyStart < b) {
            a = bodyStart;
            ds = math.max(ds, bodyStart);
          }
        }
        while (a < b && _isIndentChar(text.codeUnitAt(a))) {
          a++;
        }
        if (a >= b) return;
      }
      if (skipParagraphIndent && b > a) {
        var cursor = a;
        for (final p in layout.paragraphs) {
          final indentStart = p.indentStart - run.start;
          var bodyStart = p.displayStart - run.start;
          if (indentStart >= b || p.displayEnd <= run.start) continue;
          while (bodyStart >= 0 &&
              bodyStart < text.length &&
              _isIndentChar(text.codeUnitAt(bodyStart))) {
            bodyStart++;
          }
          if (bodyStart <= cursor) continue;
          final beforeIndent = math.max(cursor, indentStart);
          if (beforeIndent > cursor) {
            target.add((cursor, math.min(beforeIndent, b), color));
          }
          cursor = math.max(cursor, bodyStart);
          if (cursor >= b) break;
          while (cursor < b && _isIndentChar(text.codeUnitAt(cursor))) {
            cursor++;
          }
        }
        if (cursor < b) target.add((cursor, b, color));
      } else if (b > a) {
        target.add((a, b, color));
      }
    }

    for (final m in _interactiveMarks(chapterIdx)) {
      // 普通高亮与荧光笔都由 _MarkerStripe 按文字紧框绘制，不用行高撑满的 backgroundColor
      if (m.chapterIndex != chapterIdx || !m.underline) continue;
      addRange(
        switch (m.lineStyle) {
          TextDecorationStyle.dashed => dashedLines,
          TextDecorationStyle.wavy => wavyLines,
          _ => underlines,
        },
        m.start,
        m.end,
        m.color,
        skipParagraphIndent: true,
      );
    }
    final selectionStart = _selectionStart;
    final selectionEnd = _selectionEnd;
    if (selectionStart != null &&
        selectionEnd != null &&
        chapterIdx >= selectionStart.chapter &&
        chapterIdx <= selectionEnd.chapter) {
      addRange(
        highlights,
        chapterIdx == selectionStart.chapter ? selectionStart.offset : 0,
        chapterIdx == selectionEnd.chapter
            ? selectionEnd.offset
            : layout.chapter.text.length,
        widget.theme.accent.withValues(alpha: 0.32),
      );
    }
    final hl = widget.ttsHighlight?.value;
    if (hl != null && hl.chapterIndex == chapterIdx) {
      addRange(
        highlights,
        hl.start,
        hl.end,
        widget.theme.accent.withValues(alpha: 0.26),
        skipLeadingIndent: true,
      );
    }

    // 统一成互不重叠的扁平片段（段样式 × 高亮底色 / 下划线）。
    final parts =
        <
          (int, int, TextStyle, Color?, (Color, TextDecorationStyle, double)?)
        >[];
    if (highlights.isEmpty &&
        underlines.isEmpty &&
        dashedLines.isEmpty &&
        wavyLines.isEmpty) {
      parts.addAll([
        for (final (a, b, style) in segments) (a, b, style, null, null),
      ]);
    } else {
      Color? colorAt(List<(int, int, Color)> ranges, int offset) {
        for (final (a, b, color) in ranges) {
          if (offset >= a && offset < b) return color;
        }
        return null;
      }

      for (final (a, b, style) in segments) {
        final cuts = <int>{a, b};
        void addCuts(List<(int, int, Color)> ranges) {
          for (final (ra, rb, _) in ranges) {
            if (rb <= a || ra >= b) continue;
            cuts.add(math.max(a, ra));
            cuts.add(math.min(b, rb));
          }
        }

        addCuts(highlights);
        addCuts(underlines);
        addCuts(dashedLines);
        addCuts(wavyLines);
        final sorted = cuts.toList()..sort();
        for (var i = 0; i + 1 < sorted.length; i++) {
          final s = sorted[i];
          final e = sorted[i + 1];
          if (e <= s) continue;
          final mid = (s + e) ~/ 2;
          final wave = colorAt(wavyLines, mid);
          final dash = colorAt(dashedLines, mid);
          final solid = colorAt(underlines, mid);
          final (Color, TextDecorationStyle, double)? line = wave != null
              ? (wave, TextDecorationStyle.wavy, 1.6)
              : dash != null
              ? (dash, TextDecorationStyle.dashed, 1.6)
              : solid != null
              ? (solid, TextDecorationStyle.solid, 1.6)
              : null;
          parts.add((s, e, style, colorAt(highlights, mid), line));
        }
      }
    }

    // 端行补偿：每个补偿区间内的叶子 span 追加字距（区间边界处拆开）。
    final spans = _spansWithJustify(
      text,
      parts,
      justify,
      layout.spec.bodyStyle.letterSpacing ?? 0.0,
    );
    var cursor = run.start;
    return [
      for (final span in spans)
        (() {
          final length = span.toPlainText().length;
          final start = cursor;
          cursor += length;
          if (length == 1 && layout.imageAt(start) != null) {
            return layout.spanForSegment(
              start,
              cursor,
              const TextStyle(),
              textScale: _layoutScale,
            );
          }
          return span;
        })(),
    ];
  }

  /// 缩进类字符：零宽锚 / NBSP / 全角空格 / 半角空格 / 制表符。
  static bool _isIndentChar(int code) =>
      code == 0xFEFF ||
      code == 0x00A0 ||
      code == 0x3000 ||
      code == 0x20 ||
      code == 0x09;

  /// 把扁平片段按端行补偿区间切成 span（区间内叶子追加字距）。
  ///
  /// 叶子 style 未显式带 letterSpacing 时继承根样式（spec.bodyStyle），
  /// 补偿要在该基数上加。渲染与 `_justifyFor` 的自校准共用本方法，
  /// 保证两边字距口径一致。
  List<InlineSpan> _spansWithJustify(
    String text,
    List<(int, int, TextStyle, Color?, (Color, TextDecorationStyle, double)?)>
    parts,
    List<_RunJustify> ranges,
    double baseSpacing,
  ) {
    final out = <InlineSpan>[];
    for (final (a, b, style, bg, underline) in parts) {
      TextStyle plain(TextStyle s) {
        var next = s;
        if (bg != null) next = next.copyWith(backgroundColor: bg);
        if (underline != null) {
          next = next.copyWith(
            decoration: TextDecoration.underline,
            decorationColor: underline.$1,
            decorationStyle: underline.$2,
            decorationThickness: underline.$3,
          );
        }
        return next;
      }

      if (ranges.isEmpty) {
        out.add(TextSpan(text: text.substring(a, b), style: plain(style)));
        continue;
      }
      var pos = a;
      for (final r in ranges) {
        if (r.end <= pos || r.start >= b) continue;
        final s = math.max(pos, r.start);
        final e = math.min(b, r.end);
        if (s > pos) {
          out.add(TextSpan(text: text.substring(pos, s), style: plain(style)));
        }
        out.add(
          TextSpan(
            text: text.substring(s, e),
            style: plain(
              style.copyWith(
                letterSpacing: (style.letterSpacing ?? baseSpacing) + r.delta,
              ),
            ),
          ),
        );
        pos = e;
      }
      if (pos < b) {
        out.add(TextSpan(text: text.substring(pos, b), style: plain(style)));
      }
    }
    return out;
  }

  /// 页眉 / 页脚：左中右三槽，内容按设置解析。
  Widget _runningBlock({
    required bool header,
    required _PageCtx ctx,
    required ReadingSettings settings,
  }) {
    final s = settings;
    final fg = s.einkMode
        ? const Color(0xFF000000)
        : (s.customFgColor != null
              ? Color(s.customFgColor!)
              : widget.theme.foreground);
    final style = TextStyle(
      color: fg.withValues(alpha: s.einkMode ? 0.85 : 0.62),
      fontSize: s.headerFontSize,
      height: 1.2,
      fontFamily: s.fontFamily.isEmpty ? null : s.fontFamily,
    );
    final left = header ? s.headerLeft : s.footerLeft;
    final center = header ? s.headerCenter : s.footerCenter;
    final right = header ? s.headerRight : s.footerRight;
    final marginLeft = header ? s.headerMarginLeft : s.footerMarginLeft;
    final marginRight = header ? s.headerMarginRight : s.footerMarginRight;

    Widget slot(RunningContent c, TextAlign align) => Expanded(
      child: Text(
        _runningText(c, ctx),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: align,
        style: style,
      ),
    );

    // 上下边距不在这里：页眉上边距由页眉带承担，正文上下边距由正文区
    // 内部留白承担，页脚下边距由页脚带承担（见 _pageContent 与 _runningHeight）。
    return Padding(
      padding: EdgeInsets.fromLTRB(marginLeft, 0, marginRight, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          slot(left, TextAlign.left),
          slot(center, TextAlign.center),
          slot(right, TextAlign.right),
        ],
      ),
    );
  }

  String _runningText(RunningContent content, _PageCtx ctx) {
    switch (content) {
      case RunningContent.none:
        return '';
      case RunningContent.time:
        final now = DateTime.now();
        return '${now.hour.toString().padLeft(2, '0')}:'
            '${now.minute.toString().padLeft(2, '0')}';
      case RunningContent.chapterName:
        return ctx.chapterTitle;
      case RunningContent.bookTitle:
        return widget.bookTitle;
      case RunningContent.chapterPercent:
        final pct = ctx.pages == 0 ? 0 : ((ctx.page + 1) / ctx.pages * 100);
        return '${pct.round()}%';
      case RunningContent.chapterPages:
        return '${ctx.page + 1}/${ctx.pages}';
      case RunningContent.chapterRemaining:
        final left = math.max(0, ctx.pages - (ctx.page + 1));
        return left == 0 ? '本章已完' : '剩 $left 页';
      case RunningContent.bookPercent:
        return '${(ctx.bookPercent * 100).toStringAsFixed(2)}%';
      case RunningContent.bookPages:
        final (page, total) = _bookPagesOf(ctx);
        return '$page/$total';
      case RunningContent.battery:
        return _battery == null ? '--' : '$_battery%';
      case RunningContent.bookPercentPages:
        return '${_runningText(RunningContent.bookPercent, ctx)}  ${_runningText(RunningContent.bookPages, ctx)}';
      case RunningContent.batteryTime:
        return '${_runningText(RunningContent.battery, ctx)}  ${_runningText(RunningContent.time, ctx)}';
    }
  }

  /// 全书页码估算：用当前章「显示字符数 / 页数」推其它章页数。
  ///
  /// 精确全书页数要排完整本书（几百章 × TextPainter），打开就卡；
  /// 页眉页脚只需要一个稳定近似值。
  (int, int) _bookPagesOf(_PageCtx ctx) {
    final layout = _layout;
    if (layout == null || ctx.pages <= 0) return (ctx.page + 1, ctx.pages);
    final charsPerPage = math.max(1.0, layout.displayText.length / ctx.pages);
    var before = 0;
    var total = 0;
    for (var i = 0; i < widget.chapters.length; i++) {
      final est = i == ctx.chapterIndex
          ? ctx.pages
          : math.max(1, (widget.chapters[i].text.length / charsPerPage).ceil());
      if (i < ctx.chapterIndex) before += est;
      total += est;
    }
    return (before + ctx.page + 1, math.max(total, before + ctx.pages));
  }

  // ---- 折角翻页：截图 + 逐帧几何 ----

  /// 当前生效设置是不是折角模式。
  bool get _curlMode {
    final s = _livePreview ?? widget.settings;
    return s.flow != ReadingFlow.scrolled &&
        s.pageTurnMode == PageTurnMode.curl;
  }

  /// 当前生效设置是不是随手仿真。
  bool get _freeCurlMode {
    final s = _livePreview ?? widget.settings;
    return s.flow != ReadingFlow.scrolled &&
        s.pageTurnMode == PageTurnMode.freeCurl;
  }

  void _onFreeCurlDown(PointerDownEvent e) {
    if (!_freeCurlMode) return;
    if (_freeCurlSettling) {
      _freeCurlSettle.stop();
      _freeCurlSettling = false;
    }
    _freeCurlArmed = true;
    _freeCurlDown = e.localPosition;
    _freeCurlForward = null;
    _freeCurlCorner = null;
    _freeCurlTargetIndex = null;
    _freeCurlLastX = e.localPosition.dx;
    _freeCurlOldPage = null;
    _freeCurlNewPage = null;
    _freeCurlFrame.value = null;
  }

  void _onFreeCurlMove(PointerMoveEvent e) {
    if (!_freeCurlArmed || _freeCurlSettling) return;
    final down = _freeCurlDown;
    if (down == null) return;
    final dx = e.localPosition.dx - down.dx;

    // 方向未定：等横向拖动超过 8px 再决定从哪边掀起。
    if (_freeCurlForward == null) {
      if (dx.abs() < 8) return;
      if (!_prepareFreeCurl(forward: dx < 0)) return;
    }

    final size = _curlPageSize;
    final forward = _freeCurlForward;
    if (size == null || forward == null) return;
    final corner = _freeCurlCorner ??= _freeCurlCornerFor(size, forward, down);
    _freeCurlLastX = e.localPosition.dx;
    _freeCurlFrame.value = FreeCurlGeometry(
      page: size,
      corner: corner,
      finger: e.localPosition,
      forward: forward,
    );
  }

  /// 纸角落在起手点所在的水平高度（不是固定上/下角）。
  ///
  /// 从右侧中间起手时，纸角就是右侧边缘同高度的点；旧实现按上/下半屏
  /// 吸附到右上/右下角，手指在中间会被识别成角落。
  Offset _freeCurlCornerFor(Size size, bool forward, Offset down) {
    final y = down.dy.clamp(0.0, size.height);
    return forward ? Offset(size.width, y) : Offset(0, y);
  }

  /// 构建「被掀起的当前页」和「下面的下一页」；索引越界时返回 false。
  bool _prepareFreeCurl({required bool forward}) {
    final builder = _spreadBuilder;
    final pag = _pagination;
    if (builder == null || pag == null || !_pc.hasClients) return false;
    final spreads = _spreadCount(pag);
    final count = spreads + (_hasPrev ? 1 : 0) + (_hasNext ? 1 : 0);
    final current = (_pc.page?.round() ?? 0).clamp(0, count - 1);
    final target = forward ? current + 1 : current - 1;
    if (target < 0 || target >= count) return false;
    _freeCurlOldPage = builder(current);
    _freeCurlNewPage = builder(target);
    _freeCurlForward = forward;
    _freeCurlTargetIndex = target;
    final size = _curlPageSize;
    final down = _freeCurlDown;
    if (size != null && down != null) {
      _freeCurlCorner = _freeCurlCornerFor(size, forward, down);
    }
    if (mounted) setState(() {});
    return true;
  }

  void _endFreeCurl() {
    if (!_freeCurlArmed && _freeCurlOldPage == null) return;
    if (_freeCurlSettling) return;
    final size = _curlPageSize;
    final forward = _freeCurlForward;
    final geometry = _freeCurlFrame.value;
    final down = _freeCurlDown;
    if (_freeCurlOldPage == null ||
        _freeCurlNewPage == null ||
        size == null ||
        forward == null ||
        geometry == null ||
        down == null) {
      _resetFreeCurl();
      return;
    }

    final dx = _freeCurlLastX - down.dx;
    // 横向拖过约 18% 页宽（或速度很快）就翻过去，否则弹回。
    final commit = forward ? dx < -size.width * 0.18 : dx > size.width * 0.18;
    _freeCurlSettling = true;
    _freeCurlCommit = commit;
    _freeCurlSettleFrom = geometry.finger;
    _freeCurlSettleTo = commit
        ? Offset(forward ? -size.width : size.width * 2, geometry.finger.dy)
        : (_freeCurlCorner ?? geometry.corner);
    _freeCurlSettle.forward(from: 0);
    if (mounted) setState(() {});
  }

  void _onFreeCurlSettleTick() {
    final size = _curlPageSize;
    final from = _freeCurlSettleFrom;
    final to = _freeCurlSettleTo;
    final corner = _freeCurlCorner;
    final forward = _freeCurlForward;
    if (size == null ||
        from == null ||
        to == null ||
        corner == null ||
        forward == null) {
      return;
    }
    final t = Curves.easeOutCubic.transform(_freeCurlSettle.value);
    _freeCurlFrame.value = FreeCurlGeometry(
      page: size,
      corner: corner,
      finger: Offset.lerp(from, to, t)!,
      forward: forward,
      // 翻过去的收尾允许手指越过页框，折线才能扫到页外、整页折完。
      clampFinger: !_freeCurlCommit,
    );
  }

  void _onFreeCurlSettleStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final target = _freeCurlTargetIndex;
    if (_freeCurlCommit && target != null && _pc.hasClients) {
      _pc.jumpToPage(target);
    }
    _resetFreeCurl();
  }

  void _resetFreeCurl() {
    final hadOverlay = _freeCurlOldPage != null || _freeCurlNewPage != null;
    final wasSettling = _freeCurlSettling;
    _freeCurlSettle.stop();
    _freeCurlArmed = false;
    _freeCurlSettling = false;
    _freeCurlCommit = false;
    _freeCurlDown = null;
    _freeCurlForward = null;
    _freeCurlCorner = null;
    _freeCurlTargetIndex = null;
    _freeCurlSettleFrom = null;
    _freeCurlSettleTo = null;
    _freeCurlFrame.value = null;
    _freeCurlOldPage = null;
    _freeCurlNewPage = null;
    if (mounted && (hadOverlay || wasSettling)) setState(() {});
  }

  /// 滚动通知：仿真（竖直卷边）按下开始 / 松手收掉卷边。
  bool _onCurlNotification(ScrollNotification n) {
    if (!_curlMode) return false;
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _beginCurlTurn();
    } else if (n is ScrollEndNotification) {
      _endCurlTurn();
    }
    return false;
  }

  void _beginCurlTurn() {
    if (!_pc.hasClients || !_pc.position.haveDimensions) return;
    final page = _pc.page;
    if (page == null) return;
    _curlStartPage = page;
    _curlFrame.value = null;
    _pumpCurlFrame();
  }

  void _onCurlTick() {
    if (!_curlMode) {
      _endCurlTurn();
      return;
    }
    if (_curlStartPage == null) return;
    _pumpCurlFrame();
  }

  /// 按当前滚动进度刷新折页几何。进度 = |当前页 - 起始页|。
  void _pumpCurlFrame() {
    final start = _curlStartPage;
    final size = _curlPageSize;
    if (start == null || size == null || size.isEmpty) return;
    if (!_pc.hasClients || !_pc.position.haveDimensions) return;
    final page = _pc.page;
    if (page == null) return;
    final delta = page - start;
    if (delta <= 0) {
      // 回翻（手指往右）：这版仍按覆盖式处理，不画折页。
      if (_curlFrame.value != null) _curlFrame.value = null;
      return;
    }
    final geometry = CurlGeometry(page: size, progress: delta.clamp(0.0, 1.0));
    if (!geometry.isActive) {
      if (_curlFrame.value != null) _curlFrame.value = null;
      return;
    }
    _curlFrame.value = CurlRenderState(
      geometry: geometry,
      background: widget.theme.background,
    );
  }

  void _endCurlTurn() {
    _curlStartPage = null;
    _curlFrame.value = null;
  }

  /// 滚动通知总入口：折角翻页消费卷边事件；跨章哨兵落定后提交切章。
  bool _onScrollNotification(ScrollNotification notification) {
    final handled = _onCurlNotification(notification);
    if (notification is ScrollEndNotification) {
      _onScrollEndForChapterSwitch();
    }
    return handled;
  }

  void _onScrollEndForChapterSwitch() {
    final ctx = _turnCtx;
    if (ctx == null || !mounted || !_pc.hasClients) return;
    // 已经切过章（例如无动画翻页同步切章后才派发 ScrollEnd）：忽略旧上下文。
    if (!identical(_pagination, ctx.pag)) return;
    final pos = _pc.position;
    if (!pos.haveDimensions || pos.viewportDimension <= 0) return;
    final page = (pos.pixels / pos.viewportDimension).round();
    final spreads = _spreadCount(ctx.pag);
    final leading = _leadingSentinels;
    final toPrev = _hasPrev && page == 0;
    final toNext = _hasNext && page == spreads + leading;
    if (!toPrev && !toNext) return;
    _onSpreadChanged(
      page,
      ctx.pag,
      ctx.spec,
      ctx.columnWidth,
      ctx.bodyHeight,
      ctx.scale,
    );
  }

  /// 翻页音效：在**页位跨过目标页的那一刻**响，不等滚动落定。
  ///
  /// 旧实现在 ScrollEnd 才响：点击翻页要先等完 220ms 动画、拖动要等回弹
  /// 收尾，听感上声音总慢半拍（用户实测「滞后 0.5s」的主因之一）。
  /// 现在由位置监听器在页索引变化时立即触发；目录 / 续读 / TTS 跳页
  /// 用 [_suppressTurnSound] 静音。
  void _playTurnSound() {
    if (_suppressTurnSound) return;
    final current = _livePreview ?? widget.settings;
    if (current.flow == ReadingFlow.scrolled) return;
    final sound = current.pageTurnSound;
    if (sound == PageTurnSound.none) return;
    unawaited(PageTurnSoundPlayer.instance.play(sound));
  }

  /// 自定义视口的页变化监听：页索引跨过整数时按当前翻页上下文上报
  /// （等价于 PageView 的 onPageChanged）。
  void _onScrollPageChanged() {
    final ctx = _turnCtx;
    if (ctx == null || !mounted || !_pc.hasClients) return;
    if (!identical(_pagination, ctx.pag)) return;
    final pos = _pc.position;
    if (!pos.haveDimensions || pos.viewportDimension <= 0) return;
    final page = (pos.pixels / pos.viewportDimension).round();
    if (page == _lastReportedPage) return;
    _lastReportedPage = page;
    _playTurnSound();
    final spreads = _spreadCount(ctx.pag);
    final leading = _leadingSentinels;
    final toPrev = _hasPrev && page == 0;
    final toNext = _hasNext && page == spreads + leading;
    if (toPrev || toNext) {
      // 还在拖动或 220ms 翻页动画中：等滚动落定在哨兵页再切章，
      // 避免动画半途被截断；落定前哨兵页已经显示目标章的首/末页。
      final settled =
          !pos.isScrollingNotifier.value &&
          (pos.pixels - page * pos.viewportDimension).abs() < 0.5;
      if (!settled) return;
    }
    _onSpreadChanged(
      page,
      ctx.pag,
      ctx.spec,
      ctx.columnWidth,
      ctx.bodyHeight,
      ctx.scale,
    );
  }

  void _onSpreadChanged(
    int index,
    Pagination pag,
    ReaderTypeSpec spec,
    double columnWidth,
    double bodyHeight,
    double scale,
  ) {
    final spreads = _spreadCount(pag);
    final leading = _leadingSentinels;
    final bool toPrev = _hasPrev && index == 0;
    final bool toNext = _hasNext && index == spreads + leading;
    if (!toPrev && !toNext) {
      final spread = (index - leading).clamp(0, spreads - 1);
      _report(pag, spread * _pagesPerView);
      return;
    }

    // 落到哨兵：切章并跳到对应页（等下一次 build 重排后执行）
    final targetChapter = toPrev ? _chapterIdx - 1 : _chapterIdx + 1;
    final target = _pageOfChapter(
      targetChapter,
      spec,
      columnWidth,
      bodyHeight,
      scale,
    );
    _cancelReflow();
    _previewPage = null;
    _previewRequest = null;
    _previewKey = null;
    final targetPage = toPrev ? target.pagination.pageCount - 1 : 0;
    final targetSpread = _spreadOf(targetPage);
    final newLeading = targetChapter > 0 ? 1 : 0;
    final targetItemIndex = targetSpread + newLeading;
    final canCorrectNow =
        _pc.hasClients &&
        _pc.position.haveDimensions &&
        _pc.position.viewportDimension > 0;
    setState(() {
      _chapterIdx = targetChapter;
      _paginationChapter = targetChapter;
      _layout = target.layout;
      _pagination = target.pagination;
      _layoutSize = Size(columnWidth, bodyHeight);
      _layoutScale = scale;
      _layoutImagesRev = widget.images?.revision ?? 0;
      _layoutDual = _resolvedDoublePage;
      if (canCorrectNow) {
        // 同步把滚动偏移改到目标章对应的页位，避免 setState 与下一帧
        // jumpToPage 之间多画出一帧错误页（小章切小章时最明显）。
        _lastReportedPage = targetItemIndex;
        _pc.position.correctPixels(
          targetItemIndex * _pc.position.viewportDimension,
        );
        _pendingJump = false;
      } else {
        _pendingJump = true;
        _pendingPage = targetPage;
        _offsetForPending = 0;
      }
    });
    if (canCorrectNow) {
      _report(target.pagination, targetSpread * _pagesPerView);
    }
    // 哨兵页可能是在图片尺寸就绪前排的：落章后补齐本章与邻章尺寸，
    // 尺寸到位会递增 revision → stale → 重排。
    _preloadNeighborImageDims(spec, includeSelf: true);
  }

  void _report(Pagination pag, int page) {
    final layout = _layout;
    if (layout == null) return;
    final p = page.clamp(0, pag.pageCount - 1);
    final (start, _) = pag.rangeOf(p);
    final offset = layout.chapterOfDisplay(start);
    _lastOffset = offset;
    _everReported = true;
    final focusKey = (_chapterIdx, p);
    if (_focusPageKey != focusKey) {
      _focusPageKey = focusKey;
      _focusPreferLast = _focusPendingPreferLast;
      _focusPendingPreferLast = false;
      _focusParagraph.value = null;
    }
    final pages = pag.pageCount;
    // 全书进度按内容字符量算（每章等权会失真，见 bookContentPercent）
    final percent = bookContentPercent(widget.chapters, _chapterIdx, offset);
    widget.onPosition(
      NativePosition(
        chapterIndex: _chapterIdx,
        page: p + 1,
        pages: pages,
        offset: offset,
        percent: percent,
      ),
    );
  }

  Iterable<NativeMark> _interactiveMarks(int chapter) sync* {
    for (final note in widget.chapters[chapter].footnotes) {
      yield _FootnoteMark(note, chapter, widget.theme.accent);
    }
    yield* widget.marks;
  }

  void _handleTap(Offset local, BoxConstraints c, Pagination pag) {
    if (_hasSelection) {
      _dismissTextSelection();
      return;
    }
    final mark = _markAt(local);
    if (mark is _FootnoteMark) {
      final box = context.findRenderObject()! as RenderBox;
      unawaited(_openFootnote(mark.note, box.localToGlobal(local)));
      return;
    }
    if (mark != null) {
      widget.onMarkTap?.call(mark);
      return;
    }
    final imageLibrary = widget.images;
    if (imageLibrary != null && _imageRuns.isNotEmpty) {
      final rootBox = context.findRenderObject() as RenderBox?;
      if (rootBox != null) {
        final global = rootBox.localToGlobal(local);
        for (final host in _imageRuns) {
          final hit = host.hitTestImage(global);
          if (hit != null && imageLibrary.canLoad(hit.src)) {
            unawaited(
              showReaderImageLightbox(
                context,
                library: imageLibrary,
                src: hit.src,
                alt: hit.alt,
                theme: widget.theme,
              ),
            );
            return;
          }
        }
      }
    }
    final current = _livePreview ?? widget.settings;
    final w = c.maxWidth;
    final cur = _spreadOf(_currentPage(pag)) + _leadingSentinels;
    final headerH = _runningHeight(
      header: true,
      scale: _layoutScale,
      settings: widget.settings,
    );
    final footerH = _runningHeight(
      header: false,
      scale: _layoutScale,
      settings: widget.settings,
    );
    if (current.paragraphFocus) {
      final action = widget.pageLayout.actionAt(
        local,
        Size(w, c.maxHeight),
        headerHeight: headerH,
        footerHeight: footerH,
      );
      switch (action) {
        case TapZoneAction.previousPage:
          _stepFocusParagraph(-1, pag);
        case TapZoneAction.nextPage:
          _stepFocusParagraph(1, pag);
        case TapZoneAction.menu:
          widget.onCenterTap();
      }
      return;
    }
    if (current.flow == ReadingFlow.scrolled) {
      widget.onCenterTap();
      return;
    }
    final action = widget.pageLayout.actionAt(
      local,
      Size(w, c.maxHeight),
      headerHeight: headerH,
      footerHeight: footerH,
    );
    switch (action) {
      case TapZoneAction.previousPage:
        _animateTo(cur - 1);
      case TapZoneAction.nextPage:
        _animateTo(cur + 1);
      case TapZoneAction.menu:
        widget.onCenterTap();
    }
  }

  /// 复用可见文字的真实字框，避免行高取整、插图和撑满系数造成累积偏移。
  NativeMark? _markAt(Offset local) {
    if (widget.marks.isEmpty &&
        widget.chapters[_chapterIdx].footnotes.isEmpty) {
      return null;
    }
    final box = _selectionBox;
    if (box == null) return null;
    final global = box.localToGlobal(local);
    final hit = _selectionRunAt(global, exact: true);
    if (hit == null) return null;
    final paragraph = hit.paragraph!;
    final point = paragraph.globalToLocal(global);
    final run = hit.widget.run;
    final layout = hit.widget.layout;
    // 单字划线的命中框只有一个字宽，按「离哪条划线最近」补一圈容差：
    // 手指点偏一点也能打开笔记（用户反馈「一个字的笔记点不动」）。
    final candidates = <({NativeMark mark, Rect rect, bool isFootnote})>[];
    for (final m in _interactiveMarks(_chapterIdx)) {
      if (m.chapterIndex != _chapterIdx) continue;
      final a = layout.displayOfChapter(m.start) - run.start;
      final b = layout.displayOfChapter(m.end) - run.start;
      final from = math.max(0, math.min(a, b));
      final to = math.min(run.rangeEnd - run.start, math.max(a, b));
      if (to <= from) continue;
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: from, extentOffset: to),
      );
      if (boxes.isEmpty) {
        // 取不到盒子（零宽字符等）：按最近字符位兜底。
        final pos = paragraph.getPositionForOffset(point);
        if (pos.offset >= from && pos.offset <= to) return m;
        continue;
      }
      final isFootnote = m is _FootnoteMark;
      for (final box in boxes) {
        candidates.add((mark: m, rect: box.toRect(), isFootnote: isFootnote));
      }
    }
    return pickInteractiveMarkHit(point, candidates, markHitSlop: _markHitSlop);
  }

  /// 当前可见屏覆盖的 display 字符区间（兼容单双页）。
  (int, int) _visibleDisplayRange(Pagination pag) {
    final firstPage = _currentPage(pag);
    final lastPage = math.min(firstPage + _pagesPerView, pag.pageCount) - 1;
    final (start, _) = pag.rangeOf(firstPage);
    final (_, end) = pag.rangeOf(lastPage);
    return (start, end);
  }

  /// 当前可见屏内所有段落的 displayStart（严格按阅读顺序）。
  List<int> _visibleParagraphStarts(Pagination pag) {
    final layout = _layout;
    if (layout == null || pag.pageCount == 0) return const <int>[];
    final (rangeStart, rangeEnd) = _visibleDisplayRange(pag);
    final starts = <int>[];
    for (final p in layout.paragraphs) {
      if (p.displayEnd <= rangeStart) continue;
      if (p.displayStart >= rangeEnd) break;
      if (starts.isEmpty || starts.last != p.displayStart) {
        starts.add(p.displayStart);
      }
    }
    return starts;
  }

  /// 逐段聚焦模式下点击切换上一段 / 下一段；越过本屏首/尾段时自动翻页。
  void _stepFocusParagraph(int delta, Pagination pag) {
    final starts = _visibleParagraphStarts(pag);
    if (starts.isEmpty) {
      _stepFocusPage(delta, pag);
      return;
    }
    final current =
        _focusParagraph.value ??
        (_focusPreferLast ? starts.last : starts.first);
    var idx = starts.indexOf(current);
    if (idx < 0) {
      idx = delta > 0 ? 0 : starts.length - 1;
    }
    final nextIdx = idx + delta;
    if (nextIdx >= 0 && nextIdx < starts.length) {
      _focusPreferLast = false;
      _focusParagraph.value = starts[nextIdx];
      return;
    }
    _stepFocusPage(delta, pag);
  }

  void _stepFocusPage(int delta, Pagination pag) {
    final cur = _spreadOf(_currentPage(pag)) + _leadingSentinels;
    final target = cur + (delta > 0 ? 1 : -1);
    final totalItems =
        _spreadCount(pag) + _leadingSentinels + (_hasNext ? 1 : 0);
    if (target < 0 || target >= totalItems) return;
    _focusPendingPreferLast = delta < 0;
    _animateTo(target);
  }

  /// 当前聚焦段落在屏幕上的可见矩形（逐段聚焦遮罩用）。
  List<Rect> _focusParagraphRects() {
    final box = _selectionBox;
    final pag = _pagination;
    if (box == null || !box.hasSize || pag == null || pag.pageCount == 0) {
      return const <Rect>[];
    }
    final starts = _visibleParagraphStarts(pag);
    if (starts.isEmpty) return const <Rect>[];
    final target =
        _focusParagraph.value ??
        (_focusPreferLast ? starts.last : starts.first);
    final rects = <Rect>[];
    for (final state in _visibleSelectionRuns) {
      final paragraph = state.paragraph;
      if (paragraph == null || !paragraph.hasSize) continue;
      final run = state.widget.run;
      for (final p in run.paragraphs) {
        if (p.displayStart != target) continue;
        final from = math.max(p.displayStart, run.start) - run.start;
        final to = math.min(p.displayEnd, run.rangeEnd) - run.start;
        if (to <= from) continue;
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: from, extentOffset: to),
        );
        for (final b in boxes) {
          final source = b.toRect();
          final topLeft = box.globalToLocal(
            paragraph.localToGlobal(source.topLeft),
          );
          final bottomRight = box.globalToLocal(
            paragraph.localToGlobal(source.bottomRight),
          );
          final rect = Rect.fromPoints(topLeft, bottomRight);
          if (rect.width > 0.5 && rect.height > 0.5) rects.add(rect);
        }
      }
    }
    return rects;
  }

  Widget _paragraphFocusOverlay() {
    final effective = _livePreview ?? widget.settings;
    final bg = effective.einkMode
        ? const Color(0xFFFFFFFF)
        : (effective.customBgColor != null
              ? Color(effective.customBgColor!)
              : widget.theme.background);
    final accent = effective.einkMode
        ? const Color(0xFF000000)
        : (effective.customAccentColor != null
              ? Color(effective.customAccentColor!)
              : widget.theme.accent);
    return Positioned.fill(
      child: IgnorePointer(
        child: CustomPaint(
          key: const ValueKey('paragraph-focus-overlay'),
          painter: _ParagraphFocusPainter(
            rects: _focusParagraphRects,
            background: bg,
            accent: accent,
            repaint: Listenable.merge([_pageRevision, _focusParagraph]),
          ),
        ),
      ),
    );
  }

  Widget _readingRulerOverlay(ReadingSettings effective) {
    return Positioned.fill(
      child: IgnorePointer(
        child: LayoutBuilder(
          builder: (context, constraints) => ValueListenableBuilder<double?>(
            valueListenable: _rulerY,
            builder: (_, y, __) {
              final center = (y ?? constraints.maxHeight * 0.42)
                  .clamp(0.0, constraints.maxHeight)
                  .toDouble();
              final band = math.max(
                30.0,
                effective.fontSize * effective.lineHeight * 1.5,
              );
              final top = (center - band / 2)
                  .clamp(0.0, math.max(0.0, constraints.maxHeight - band))
                  .toDouble();
              return Stack(
                children: [
                  Positioned(
                    left: 4,
                    right: 4,
                    top: top,
                    height: band,
                    child: DecoratedBox(
                      key: const ValueKey('reading-ruler'),
                      decoration: BoxDecoration(
                        color: widget.theme.accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.symmetric(
                          horizontal: BorderSide(
                            color: widget.theme.accent.withValues(alpha: 0.55),
                            width: 1,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  void _animateTo(int itemIndex) {
    if (!_pc.hasClients) return;
    final pos = _pc.position;
    if (!pos.hasContentDimensions || pos.maxScrollExtent <= 0) {
      _pc.jumpToPage(itemIndex);
      return;
    }
    final max = pos.maxScrollExtent;
    final target = (itemIndex * pos.viewportDimension).clamp(0.0, max);
    // 翻页效果「无」/「随手仿真」/ 墨水屏模式：直接落到目标页，不要 220ms 滑动。
    final effective = _livePreview ?? widget.settings;
    final mode = effective.einkMode
        ? PageTurnMode.none
        : effective.pageTurnMode;
    if (mode == PageTurnMode.none || mode == PageTurnMode.freeCurl) {
      _pc.jumpTo(target);
      return;
    }
    _pc.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }
}

/// 逐段聚焦遮罩：用纸色盖住全屏，再在目标段落的行框处挖洞。
class _ParagraphFocusPainter extends CustomPainter {
  _ParagraphFocusPainter({
    required this.rects,
    required this.background,
    required this.accent,
    super.repaint,
  });

  final List<Rect> Function() rects;
  final Color background;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final list = rects();
    if (list.isEmpty) return;
    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint());
    canvas.drawRect(
      bounds,
      Paint()..color = background.withValues(alpha: 0.72),
    );
    final clear = Paint()..blendMode = BlendMode.clear;
    for (final rect in list) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.inflate(3), const Radius.circular(4)),
        clear,
      );
    }
    canvas.restore();
    final tint = Paint()..color = accent.withValues(alpha: 0.06);
    for (final rect in list) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.inflate(3), const Radius.circular(4)),
        tint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ParagraphFocusPainter oldDelegate) =>
      oldDelegate.background != background || oldDelegate.accent != accent;
}

/// 荧光笔色带占文字框底部三分之一，保持正文布局和命中坐标不变。
@visibleForTesting
Rect markerStripeRect(Rect textBox) => Rect.fromLTRB(
  textBox.left,
  textBox.bottom - textBox.height / 3,
  textBox.right,
  textBox.bottom,
);

/// 普通高亮紧贴文字框高度（上下略收 1px），避免行距较松时相邻两行连成一片。
@visibleForTesting
Rect highlightBandRect(Rect textBox) {
  final inset = textBox.height > 6 ? 1.0 : 0.0;
  return Rect.fromLTRB(
    textBox.left,
    textBox.top + inset,
    textBox.right,
    textBox.bottom - inset,
  );
}

class _MarkerStripe extends SingleChildRenderObjectWidget {
  const _MarkerStripe({required this.ranges, required super.child});
  final List<(int, int, Color, bool)> ranges;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMarkerStripe(ranges);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMarkerStripe renderObject,
  ) {
    renderObject.ranges = ranges;
  }
}

class _RenderMarkerStripe extends RenderProxyBox {
  _RenderMarkerStripe(this._ranges);
  List<(int, int, Color, bool)> _ranges;
  set ranges(List<(int, int, Color, bool)> value) {
    _ranges = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    // 正文段与绘制层之间可能隔着图片绘制层（RenderProxyBox）：沿 child
    // 链找到真正的 RenderParagraph，别把相邻插入层当正文。
    final paragraph = findRenderParagraph(child);
    if (paragraph != null) {
      final canvas = context.canvas;
      for (final (start, end, color, isMarker) in _ranges) {
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        );
        final paint = Paint()..color = color;
        for (final box in boxes) {
          final rect = isMarker
              ? markerStripeRect(box.toRect())
              : highlightBandRect(box.toRect());
          canvas.drawRect(rect.shift(offset), paint);
        }
      }
    }
    super.paint(context, offset);
  }
}

/// 沿 ProxyBox 链（选字段/图片绘制层都是 ProxyBox）找到 RenderParagraph。
RenderParagraph? findRenderParagraph(RenderObject? object) {
  RenderObject? current = object;
  while (current != null) {
    if (current is RenderParagraph) return current;
    if (current is! RenderProxyBox) break;
    current = current.child;
  }
  return null;
}

/// 正文字体底部装饰线（虚线 / 实线 / 波浪线）：
/// 自绘在文字紧框底部向下偏移 [kBodyUnderlineGap] 像素处，避免系统自带
/// `TextDecoration.underline` 紧贴中文字形底部。
const double kBodyUnderlineGap = 4.0;

class _BodyFontLine extends SingleChildRenderObjectWidget {
  const _BodyFontLine({
    required this.ranges,
    required this.style,
    required this.color,
    required super.child,
  });

  final List<(int, int)> ranges;
  final BodyFontStyle style;
  final Color color;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBodyFontLine(ranges, style, color);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderBodyFontLine renderObject,
  ) {
    renderObject
      ..ranges = ranges
      ..style = style
      ..color = color;
  }
}

class _RenderBodyFontLine extends RenderProxyBox {
  _RenderBodyFontLine(this._ranges, this._style, this._color);

  List<(int, int)> _ranges;
  BodyFontStyle _style;
  Color _color;

  set ranges(List<(int, int)> value) {
    _ranges = value;
    markNeedsPaint();
  }

  set style(BodyFontStyle value) {
    if (_style == value) return;
    _style = value;
    markNeedsPaint();
  }

  set color(Color value) {
    if (_color == value) return;
    _color = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (_style == BodyFontStyle.none || _ranges.isEmpty) return;
    final paragraph = findRenderParagraph(child);
    if (paragraph == null) return;

    final canvas = context.canvas;
    final paint = Paint()
      ..color = _color
      ..strokeWidth = 1.1
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    for (final (start, end) in _ranges) {
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
      );
      if (boxes.isEmpty) continue;
      // 合并同一行内相邻的文本框，使虚线/波浪线在一行内连续均匀。
      final merged = <Rect>[];
      for (final b in boxes) {
        final r = b.toRect();
        if (r.width <= 0.5) continue;
        if (merged.isNotEmpty &&
            (merged.last.bottom - r.bottom).abs() <= 2.0 &&
            r.left >= merged.last.left - 1.0) {
          final prev = merged.last;
          merged[merged.length - 1] = Rect.fromLTRB(
            math.min(prev.left, r.left),
            math.min(prev.top, r.top),
            math.max(prev.right, r.right),
            math.max(prev.bottom, r.bottom),
          );
        } else {
          merged.add(r);
        }
      }
      for (final rect in merged) {
        final left = offset.dx + rect.left;
        final right = offset.dx + rect.right;
        final y = offset.dy + rect.bottom + kBodyUnderlineGap;
        switch (_style) {
          case BodyFontStyle.solidUnderline:
            canvas.drawLine(Offset(left, y), Offset(right, y), paint);
          case BodyFontStyle.dashedUnderline:
            const dash = 4.5;
            const gap = 3.5;
            var x = left;
            while (x < right) {
              final x2 = math.min(x + dash, right);
              canvas.drawLine(Offset(x, y), Offset(x2, y), paint);
              x += dash + gap;
            }
          case BodyFontStyle.wavyUnderline:
            const halfWave = 3.5;
            const amp = 1.4;
            final path = Path()..moveTo(left, y);
            var x = left;
            var up = true;
            while (x < right) {
              final next = math.min(x + halfWave, right);
              final mid = (x + next) * 0.5;
              path.quadraticBezierTo(mid, up ? y - amp : y + amp, next, y);
              x = next;
              up = !up;
            }
            canvas.drawPath(path, paint);
          case BodyFontStyle.none:
            break;
        }
      }
    }
  }
}

/// 一个正文段（run）的图片绘制层：child（RichText）排完后，在本 run 的
/// 各图片占位行上把解码好的位图画出来。
///
/// 文字排版完全不动——图片行是排版时预留的「字号 1 × height=图片高」
/// 占位行；这里只在绘制阶段把图片按 [LayoutImage] 的尺寸铺进占位框
/// （框从渲染对象的 `getBoxesForRange` 量出来，与预留行天然一致）。
class _ImageRunHost extends StatefulWidget {
  const _ImageRunHost({
    required this.hosts,
    required this.run,
    required this.placements,
    required this.library,
    required this.dimInDark,
    required this.child,
  });

  final Set<_ImageRunHostState> hosts;
  final _PageRun run;

  /// 本 run 的图片落点（显示坐标；含 ref 的才会画）。
  final List<LayoutImage> placements;

  final NativeImageLibrary library;

  /// 暗色主题下是否柔和压暗插图。
  final bool dimInDark;

  final Widget child;

  @override
  State<_ImageRunHost> createState() => _ImageRunHostState();
}

class _ImageRunHostState extends State<_ImageRunHost> {
  final Map<String, ui.Image> _resolved = <String, ui.Image>{};
  final Set<String> _requested = <String>{};
  double _dpr = 1;

  /// 命中测试：全局坐标是否落在某张已绘制图片上。
  ({String src, String alt})? hitTestImage(Offset global) {
    if (!mounted) return null;
    final render = context.findRenderObject();
    if (render is! _RenderImageRun) return null;
    return render.hitTestImage(global);
  }

  @override
  void initState() {
    super.initState();
    widget.hosts.add(this);
    widget.library.addListener(_onLibraryChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dpr = View.of(context).devicePixelRatio;
    _requestMissing();
  }

  @override
  void didUpdateWidget(covariant _ImageRunHost old) {
    super.didUpdateWidget(old);
    if (!identical(old.hosts, widget.hosts)) {
      old.hosts.remove(this);
      widget.hosts.add(this);
    }
    if (!identical(old.library, widget.library)) {
      old.library.removeListener(_onLibraryChanged);
      widget.library.addListener(_onLibraryChanged);
      _requested.clear();
      _clearResolved();
    }
    _requestMissing();
  }

  @override
  void dispose() {
    widget.hosts.remove(this);
    widget.library.removeListener(_onLibraryChanged);
    _clearResolved();
    super.dispose();
  }

  void _clearResolved() {
    for (final image in _resolved.values) {
      image.dispose();
    }
    _resolved.clear();
  }

  // 图库的通知（尺寸/解码进度）只用来重试还没拿到的图。
  void _onLibraryChanged() {
    if (!mounted) return;
    _requestMissing();
  }

  void _requestMissing() {
    for (final placement in widget.placements) {
      final src = placement.ref?.src;
      if (src == null ||
          _resolved.containsKey(src) ||
          _requested.contains(src) ||
          !widget.library.canLoad(src)) {
        continue;
      }
      _requested.add(src);
      final target = (placement.width * _dpr).round().clamp(48, 2048).toInt();
      final library = widget.library;
      unawaited(
        library.decode(src, targetWidth: target).then((image) {
          if (image == null) return;
          if (!mounted || !identical(library, widget.library)) {
            image.dispose();
            return;
          }
          setState(() => _resolved[src] = image);
        }),
      );
    }
  }

  @override
  Widget build(BuildContext context) => _ImageRunRender(
    runStart: widget.run.start,
    placements: widget.placements,
    images: Map.of(_resolved),
    dimInDark: widget.dimInDark,
    child: widget.child,
  );
}

class _ImageRunRender extends SingleChildRenderObjectWidget {
  const _ImageRunRender({
    required this.runStart,
    required this.placements,
    required this.images,
    required this.dimInDark,
    required super.child,
  });

  final int runStart;
  final List<LayoutImage> placements;
  final Map<String, ui.Image> images;
  final bool dimInDark;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderImageRun(runStart, placements, images, dimInDark);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderImageRun renderObject,
  ) {
    renderObject
      ..runStart = runStart
      ..placements = placements
      ..images = images
      ..dimInDark = dimInDark;
  }
}

class _RenderImageRun extends RenderProxyBox {
  _RenderImageRun(
    this._runStart,
    this._placements,
    this._images,
    this._dimInDark,
  );

  int _runStart;
  set runStart(int value) {
    if (_runStart == value) return;
    _runStart = value;
    markNeedsPaint();
  }

  List<LayoutImage> _placements;
  set placements(List<LayoutImage> value) {
    if (identical(_placements, value)) return;
    _placements = value;
    markNeedsPaint();
  }

  Map<String, ui.Image> _images;
  set images(Map<String, ui.Image> value) {
    if (identical(_images, value)) return;
    _images = value;
    markNeedsPaint();
  }

  bool _dimInDark;
  set dimInDark(bool value) {
    if (_dimInDark == value) return;
    _dimInDark = value;
    markNeedsPaint();
  }

  ({String src, String alt})? hitTestImage(Offset global) {
    if (_images.isEmpty || _placements.isEmpty) return null;
    final paragraph = findRenderParagraph(child);
    if (paragraph == null) return null;
    final localPoint = globalToLocal(global);
    for (final placement in _placements) {
      final ref = placement.ref;
      if (ref == null || !_images.containsKey(ref.src)) continue;
      final local = placement.offset - _runStart;
      if (local < 0) continue;
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: local, extentOffset: local + 1),
      );
      if (boxes.isEmpty) continue;
      final box = boxes.first.toRect();
      final left = box.left
          .clamp(0.0, math.max(0.0, size.width - placement.width))
          .toDouble();
      final dst = Rect.fromLTWH(left, box.top, placement.width, placement.height);
      if (dst.contains(localPoint)) {
        return (src: ref.src, alt: '');
      }
    }
    return null;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (_images.isEmpty || _placements.isEmpty) return;
    final paragraph = findRenderParagraph(child);
    if (paragraph == null) return;
    final paint = Paint()..filterQuality = FilterQuality.medium;
    if (_dimInDark) {
      paint.colorFilter = kNightImageDimFilter;
    }
    for (final placement in _placements) {
      final image = placement.ref == null ? null : _images[placement.ref!.src];
      if (image == null) continue;
      final local = placement.offset - _runStart;
      if (local < 0) continue;
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: local, extentOffset: local + 1),
      );
      if (boxes.isEmpty) continue;
      final box = boxes.first.toRect();
      // WidgetSpan gives the exact image rectangle, independent of text scale.
      final w = placement.width;
      final h = placement.height;
      final left = box.left
          .clamp(0.0, math.max(0.0, size.width - w))
          .toDouble();
      final dst = Rect.fromLTWH(left, box.top, w, h).shift(offset);
      final srcRect =
          Offset.zero & Size(image.width.toDouble(), image.height.toDouble());
      context.canvas.drawImageRect(image, srcRect, dst, paint);
    }
  }
}

/// 注册已挂载的正文段，直接用渲染对象做字符命中及手柄定位。
class _SelectionRun extends StatefulWidget {
  const _SelectionRun({
    required super.key,
    required this.runs,
    required this.chapter,
    required this.page,
    required this.layout,
    required this.run,
    required this.child,
  });

  final Set<_SelectionRunState> runs;
  final int chapter;
  final int page;
  final ChapterLayout layout;
  final _PageRun run;

  /// 正文（RichText 或「图片绘制层 + RichText」）。
  final Widget child;

  int chapterOffset(int offset) => layout.chapterOfDisplay(run.start + offset);

  @override
  State<_SelectionRun> createState() => _SelectionRunState();
}

class _SelectionRunState extends State<_SelectionRun> {
  RenderParagraph? get paragraph {
    final object = context.findRenderObject();
    if (object is RenderParagraph) return object;
    return findRenderParagraph(object);
  }

  @override
  void initState() {
    super.initState();
    widget.runs.add(this);
  }

  @override
  void dispose() {
    widget.runs.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 一页内「连续同对齐」的段落组。
class _PageRun {
  _PageRun({
    required this.start,
    required this.rangeEnd,
    required this.align,
    required this.gapBefore,
    required this.paragraphs,
  });

  /// 显示坐标起点。
  final int start;

  /// 显示坐标终点（可变：同对齐的后续段落会并进来）。
  int rangeEnd;

  /// 对齐方式。
  final TextAlign align;

  /// 与上一组之间的段距（跨对齐分组时用 SizedBox 补）。
  final double gapBefore;

  /// 覆盖的段落。
  final List<LayoutParagraph> paragraphs;
}

/// 一条「两端对齐补偿」记录（页面截断的段中行）。
///
/// 引擎的 `TextAlign.justify` 不拉伸文本块的末行——如果页面截断处
/// 落在段落中间，run 的末行其实是段中行，不该按段末行收尾。给该行
/// 范围内的字符追加 [delta] 字距，把右缘撑到版心——不改文本、不拆行，
/// 分页/选字/TTS/划线的字符偏移全部不受影响。段末行（用户口径：
/// 段落默认左对齐）不产生补偿记录。
class _RunJustify {
  const _RunJustify(this.start, this.end, this.delta);

  /// 行起点（相对 run 文本）。
  final int start;

  /// 行终点（相对 run 文本，含行尾换行符，补偿对其不可见）。
  final int end;

  /// 每个字符追加的字距（含行尾的尾随字距，公式已按字符数摊平）。
  final double delta;
}

/// 页眉页脚内容所需的页上下文。
class _PageCtx {
  const _PageCtx({
    required this.chapterIndex,
    required this.page,
    required this.pages,
    required this.chapterTitle,
    required this.bookPercent,
  });

  final int chapterIndex;
  final int page;
  final int pages;
  final String chapterTitle;
  final double bookPercent;
}

/// 阅读页纸面：纯色，或「背景图 + 纸色蒙层」保证文字可读。
class _PageBackground extends StatelessWidget {
  const _PageBackground({
    required this.color,
    required this.imagePath,
    this.fit = BackgroundImageFit.cover,
    this.child,
  });

  final Color color;
  final String imagePath;
  final BackgroundImageFit fit;
  final Widget? child;

  BoxFit get _boxFit => switch (fit) {
    BackgroundImageFit.cover => BoxFit.cover,
    BackgroundImageFit.contain => BoxFit.contain,
    BackgroundImageFit.fill => BoxFit.fill,
    BackgroundImageFit.fitWidth => BoxFit.fitWidth,
    BackgroundImageFit.fitHeight => BoxFit.fitHeight,
  };

  @override
  Widget build(BuildContext context) {
    if (imagePath.isEmpty) return ColoredBox(color: color, child: child);
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.file(
          File(imagePath),
          fit: _boxFit,
          errorBuilder: (_, __, ___) => ColoredBox(color: color),
        ),
        ColoredBox(color: color.withValues(alpha: 0.35)),
        if (child != null) child!,
      ],
    );
  }
}
