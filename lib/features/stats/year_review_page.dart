/// 年度阅读回顾页：全年汇总、亮点、阅读足迹热力图、月度与时段趋势、年度书单。
library;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/widgets/app_progress.dart';
import '../../../app/providers.dart';
import '../../../app/router.dart';
import '../../../app/theme/layout.dart';
import '../../../domain/entities/reading_stats.dart';
import '../../../domain/entities/year_review.dart';
import '../home/home_stats.dart' show formatTotalReadingDuration;
import '../my_reading/my_reading_data.dart' show formatReadingChars;
import 'year_review_data.dart';

/// 年度阅读回顾页。
class YearReviewPage extends ConsumerStatefulWidget {
  const YearReviewPage({this.initialYear, super.key});

  /// 初始年份（缺省 = 当前年，超出范围会被钳回）。
  final int? initialYear;

  @override
  ConsumerState<YearReviewPage> createState() => _YearReviewPageState();
}

class _YearReviewPageState extends ConsumerState<YearReviewPage> {
  static const int _minYear = 2000;

  late int _year;
  YearReviewStats? _data;
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now().year;
    var year = widget.initialYear ?? now;
    if (year > now) year = now;
    if (year < _minYear) year = _minYear;
    _year = year;
    _load();
  }

  Future<void> _load() async {
    if (mounted) setState(() => _loading = true);
    try {
      final repo = await ref.read(statsRepositoryProvider.future);
      final data = await repo.yearReview(_year);
      if (!mounted) return;
      setState(() {
        _data = data;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  void _shiftYear(int direction) {
    final next = _year + direction;
    if (next < _minYear || next > DateTime.now().year) return;
    setState(() => _year = next);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final palette = _ReviewPalette.of(context);
    final fg = palette.chromeForeground;
    final data = _data;
    return Scaffold(
      appBar: AppBar(
        title: const Text('年度阅读回顾'),
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: AppProgressBar(minHeight: 2),
              )
            : null,
      ),
      body: _error != null
          ? Center(
              child: Text('回顾加载失败：$_error', style: TextStyle(color: fg)),
            )
          : data == null
          ? Center(child: CircularProgressIndicator(color: palette.accent))
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: kContentMaxWidth),
                child: ListView(
                  key: const PageStorageKey('year-review-scroll'),
                  padding: const EdgeInsets.all(16),
                  children: [
                    _YearSwitcher(
                      year: _year,
                      theme: palette,
                      onShift: _shiftYear,
                    ),
                    const SizedBox(height: 12),
                    _HeroCard(data: data, theme: palette),
                    const SizedBox(height: 20),
                    _SectionTitle(text: '这一年', theme: palette),
                    const SizedBox(height: 10),
                    _HighlightGrid(data: data, theme: palette),
                    if (!data.hasData) ...[
                      const SizedBox(height: 20),
                      _EmptyYearCard(theme: palette),
                    ] else ...[
                      const SizedBox(height: 20),
                      _SectionTitle(text: '阅读足迹', theme: palette),
                      const SizedBox(height: 10),
                      _HeatmapCard(data: data, theme: palette),
                      const SizedBox(height: 20),
                      _SectionTitle(text: '月度趋势', theme: palette),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 170,
                        child: _BucketBarChart(
                          buckets: data.monthly,
                          theme: palette,
                          labelStep: 2,
                          tooltipSuffix: '',
                          caption: _peakMonthCaption(data),
                        ),
                      ),
                      const SizedBox(height: 20),
                      _SectionTitle(text: '阅读时段', theme: palette),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 170,
                        child: _BucketBarChart(
                          buckets: data.hours,
                          theme: palette,
                          labelStep: 3,
                          tooltipSuffix: ':00',
                          caption: _peakHourCaption(data),
                        ),
                      ),
                      const SizedBox(height: 20),
                      _SectionTitle(text: '年度书单', theme: palette),
                      const SizedBox(height: 8),
                      _BookRanking(
                        data: data,
                        theme: palette,
                        onOpen: (bookId) async {
                          await context.push(readerPath(bookId));
                          if (mounted) await _load();
                        },
                      ),
                    ],
                    const SizedBox(height: 10),
                    Text(
                      '统计口径：来自阅读会话明细（前台时长）；'
                      '字数按翻页进度增量 × 全书字数估算',
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.45),
                        fontSize: 11,
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ),
    );
  }

  String? _peakMonthCaption(YearReviewStats data) {
    final month = data.peakMonth;
    if (month == null || !data.hasData) return null;
    return '$month月是全年高峰';
  }

  String? _peakHourCaption(YearReviewStats data) {
    final label = peakHourLabel(data.hours);
    if (label == null || !data.hasData) return null;
    return '最常在 $label 阅读';
  }
}

/// 年份切换（下一年超过当前年时禁用）。
class _YearSwitcher extends StatelessWidget {
  const _YearSwitcher({
    required this.year,
    required this.theme,
    required this.onShift,
  });

  final int year;
  final _ReviewPalette theme;
  final ValueChanged<int> onShift;

  @override
  Widget build(BuildContext context) {
    final fg = theme.chromeForeground;
    return Row(
      children: [
        IconButton(
          key: const ValueKey('year-review-prev'),
          tooltip: '上一年',
          onPressed: year > 2000 ? () => onShift(-1) : null,
          icon: Icon(Icons.chevron_left, color: fg.withValues(alpha: 0.7)),
        ),
        Expanded(
          child: Center(
            child: Text(
              '$year 年',
              key: const ValueKey('year-review-label'),
              style: TextStyle(
                color: fg,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('year-review-next'),
          tooltip: '下一年',
          onPressed: year < DateTime.now().year ? () => onShift(1) : null,
          icon: Icon(Icons.chevron_right, color: fg.withValues(alpha: 0.7)),
        ),
      ],
    );
  }
}

/// 顶部大数字卡：全年总时长 + 字数 / 会话 / 阅读天数。
class _HeroCard extends StatelessWidget {
  const _HeroCard({required this.data, required this.theme});

  final YearReviewStats data;
  final _ReviewPalette theme;

  @override
  Widget build(BuildContext context) {
    final fg = theme.chromeForeground;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: theme.chromeSurface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${data.year} 年读完了',
            style: TextStyle(
              color: fg.withValues(alpha: 0.6),
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            formatTotalReadingDuration(data.durationMs),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: theme.accent,
              fontSize: 30,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '${formatReadingChars(data.charsRead)} · '
            '${data.sessions} 段会话 · '
            '${data.activeDays} 天在读',
            style: TextStyle(color: fg.withValues(alpha: 0.6), fontSize: 13),
          ),
        ],
      ),
    );
  }
}

/// 亮点网格：阅读天数 / 最长连续 / 最长单日 / 平均每次 / 读完 / 新增。
class _HighlightGrid extends StatelessWidget {
  const _HighlightGrid({required this.data, required this.theme});

  final YearReviewStats data;
  final _ReviewPalette theme;

  @override
  Widget build(BuildContext context) {
    final fg = theme.chromeForeground;
    final yearDays = data.days.isEmpty ? 1 : data.days.length;
    final pct = ((data.activeDays / yearDays) * 100).round();
    final avgMinutes = data.sessions <= 0
        ? 0
        : (data.durationMs / data.sessions / 60000).round();
    final items = <(String, String, String)>[
      ('阅读天数', '${data.activeDays} 天', '占全年 $pct%'),
      ('最长连续', '${data.longestStreak} 天', '连续阅读纪录'),
      (
        '最长单日',
        _compactDuration(data.longestDayMs),
        data.longestDay == null ? '暂无' : yearReviewMonthDay(data.longestDay!),
      ),
      ('平均每次', '$avgMinutes 分钟', '共 ${data.sessions} 段会话'),
      ('标记读完', '${data.finishedBooks} 本', '今年读完的书'),
      ('新增入库', '${data.addedBooks} 本', '今年加入书架'),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = (constraints.maxWidth / 210)
            .floor()
            .clamp(2, 4)
            .toInt();
        return GridView.count(
          key: const ValueKey('year-review-grid'),
          crossAxisCount: columns,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.9,
          children: [
            for (final (label, value, hint) in items)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: theme.chromeSurface,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.6),
                        fontSize: 11,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.45),
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 全年阅读足迹热力图（GitHub 风格，周一开头，横向滚动）。
class _HeatmapCard extends StatelessWidget {
  const _HeatmapCard({required this.data, required this.theme});

  final YearReviewStats data;
  final _ReviewPalette theme;

  @override
  Widget build(BuildContext context) {
    final weeks = yearHeatmapWeeks(data.days);
    final labels = yearHeatmapMonthLabels(weeks);
    final fg = theme.chromeForeground;
    final accent = theme.accent;
    final now = DateTime.now();
    const cell = 10.0;
    const pitch = 12.0;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: theme.chromeSurface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const SizedBox(width: 18),
                for (var w = 0; w < labels.length; w++)
                  SizedBox(
                    width: pitch,
                    child: Text(
                      labels[w] ?? '',
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.5),
                        fontSize: 8,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Column(
                  children: [
                    for (var r = 0; r < 7; r++)
                      SizedBox(
                        width: 18,
                        height: pitch,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            switch (r) { 0 => '一', 2 => '三', 4 => '五', 6 => '日', _ => '' },
                            style: TextStyle(
                              color: fg.withValues(alpha: 0.5),
                              fontSize: 8,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final week in weeks)
                      SizedBox(
                        width: pitch,
                        child: Column(
                          children: [
                            for (final c in week.days)
                              SizedBox(
                                width: pitch,
                                height: pitch,
                                child: Center(child: _cell(c, fg, accent, now)),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  '少',
                  style: TextStyle(
                    color: fg.withValues(alpha: 0.5),
                    fontSize: 9,
                  ),
                ),
                const SizedBox(width: 4),
                for (var level = 0; level <= 4; level++) ...[
                  Container(
                    width: cell,
                    height: cell,
                    decoration: BoxDecoration(
                      color: _levelColor(level, fg, accent),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 3),
                ],
                const SizedBox(width: 4),
                Text(
                  '多',
                  style: TextStyle(
                    color: fg.withValues(alpha: 0.5),
                    fontSize: 9,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _cell(YearHeatmapCell c, Color fg, Color accent, DateTime now) {
    final inFuture = c.inYear && c.date.isAfter(now);
    final message = switch ((c.inYear, inFuture)) {
      (false, _) => null,
      (true, true) => '还没到来',
      (true, false) =>
        '${c.date.month}月${c.date.day}日 · '
            '${c.minutes >= 60 ? '${(c.minutes / 60).toStringAsFixed(1)} 小时' : '${c.minutes} 分钟'}',
    };
    final color = inFuture
        ? fg.withValues(alpha: 0.04)
        : _levelColor(heatmapLevel(c.minutes), fg, accent);
    final box = Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(2),
        border: c.inYear
            ? null
            : Border.all(color: fg.withValues(alpha: 0.05), width: 1),
      ),
    );
    if (message == null) return box;
    return Tooltip(message: message, child: box);
  }

  Color _levelColor(int level, Color fg, Color accent) => switch (level) {
    0 => fg.withValues(alpha: 0.07),
    1 => accent.withValues(alpha: 0.25),
    2 => accent.withValues(alpha: 0.45),
    3 => accent.withValues(alpha: 0.7),
    _ => accent,
  };
}

/// 月度 / 时段柱状图（桶由调用方给，柱与提示共用一套样式）。
class _BucketBarChart extends StatelessWidget {
  const _BucketBarChart({
    required this.buckets,
    required this.theme,
    required this.labelStep,
    required this.tooltipSuffix,
    required this.caption,
  });

  final List<StatsBucket> buckets;
  final _ReviewPalette theme;
  final int labelStep;
  final String tooltipSuffix;

  /// 图下方的说明（高峰月份 / 时段）；null 不显示。
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final fg = theme.chromeForeground;
    final maxMinutes = buckets
        .map((b) => b.minutes)
        .fold<int>(0, (a, b) => a > b ? a : b);
    return Column(
      children: [
        Expanded(
          child: Container(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
            decoration: BoxDecoration(
              color: theme.chromeSurface,
              borderRadius: BorderRadius.circular(20),
            ),
            child: BarChart(
              BarChartData(
                maxY: (maxMinutes * 1.25).clamp(10, 100000).toDouble(),
                minY: 0,
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: (maxMinutes * 1.25 / 4).clamp(1, 100000),
                  getDrawingHorizontalLine: (_) =>
                      FlLine(color: fg.withValues(alpha: 0.08), strokeWidth: 1),
                ),
                borderData: FlBorderData(show: false),
                titlesData: FlTitlesData(
                  leftTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 22,
                      interval: 1,
                      getTitlesWidget: (value, meta) {
                        final i = value.toInt();
                        if (i < 0 || i >= buckets.length) {
                          return const SizedBox.shrink();
                        }
                        if (i % labelStep != 0 && i != buckets.length - 1) {
                          return const SizedBox.shrink();
                        }
                        return Text(
                          buckets[i].label,
                          style: TextStyle(
                            color: fg.withValues(alpha: 0.5),
                            fontSize: 9,
                          ),
                        );
                      },
                    ),
                  ),
                ),
                barTouchData: BarTouchData(
                  touchTooltipData: BarTouchTooltipData(
                    getTooltipItem: (group, groupIndex, rod, rodIndex) {
                      final bucket = buckets[group.x.toInt()];
                      final label = '${bucket.label}$tooltipSuffix';
                      return BarTooltipItem(
                        label,
                        TextStyle(color: fg, fontSize: 12),
                      );
                    },
                  ),
                ),
                barGroups: [
                  for (var i = 0; i < buckets.length; i++)
                    BarChartGroupData(
                      x: i,
                      barRods: [
                        BarChartRodData(
                          toY: buckets[i].minutes.toDouble(),
                          width: buckets.length > 20 ? 6 : 10,
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(3),
                          ),
                          color: buckets[i].minutes > 0
                              ? theme.accent
                              : fg.withValues(alpha: 0.12),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
        if (caption != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              caption!,
              style: TextStyle(
                color: fg.withValues(alpha: 0.6),
                fontSize: 11,
              ),
            ),
          ),
      ],
    );
  }
}

/// 年度书单（按全年时长排序，取前 20）。
class _BookRanking extends StatelessWidget {
  const _BookRanking({
    required this.data,
    required this.theme,
    required this.onOpen,
  });

  final YearReviewStats data;
  final _ReviewPalette theme;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final fg = theme.chromeForeground;
    final books = data.books.take(20).toList();
    if (books.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(20),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: theme.chromeSurface,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          '这一年还没有读过的书',
          style: TextStyle(
            color: fg.withValues(alpha: 0.5),
            fontSize: 12,
          ),
        ),
      );
    }
    final maxMs = books.first.durationMs <= 0 ? 1 : books.first.durationMs;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      decoration: BoxDecoration(
        color: theme.chromeSurface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        children: [
          for (var i = 0; i < books.length; i++) ...[
            if (i > 0) Divider(height: 1, color: fg.withValues(alpha: 0.08)),
            InkWell(
              onTap: books[i].exists ? () => onOpen(books[i].bookId) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SizedBox(
                          width: 26,
                          child: Text(
                            '${i + 1}',
                            style: TextStyle(
                              color: i < 3 ? theme.accent : fg.withValues(alpha: 0.4),
                              fontSize: 13,
                              fontWeight: i < 3
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            books[i].title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: fg, fontSize: 13),
                          ),
                        ),
                        Text(
                          formatTotalReadingDuration(books[i].durationMs),
                          style: TextStyle(
                            color: fg.withValues(alpha: 0.75),
                            fontSize: 12,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        if (books[i].exists)
                          Icon(
                            Icons.chevron_right,
                            size: 16,
                            color: fg.withValues(alpha: 0.35),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: AppProgressBar(
                        value: (books[i].durationMs / maxMs).clamp(0.0, 1.0),
                        minHeight: 4,
                        color: theme.accent,
                        backgroundColor: fg.withValues(alpha: 0.08),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Padding(
                      padding: const EdgeInsets.only(left: 26),
                      child: Text(
                        '${formatReadingChars(books[i].charsRead)} · '
                        '${books[i].sessions} 段会话',
                        style: TextStyle(
                          color: fg.withValues(alpha: 0.45),
                          fontSize: 10,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 全年没有阅读记录时的占位卡。
class _EmptyYearCard extends StatelessWidget {
  const _EmptyYearCard({required this.theme});

  final _ReviewPalette theme;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(24),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: theme.chromeSurface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        '这一年还没有阅读记录，去读几页书吧',
        style: TextStyle(
          color: theme.chromeForeground.withValues(alpha: 0.5),
          fontSize: 12,
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.text, required this.theme});

  final String text;
  final _ReviewPalette theme;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        color: theme.chromeForeground.withValues(alpha: 0.7),
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

/// 统计页顶部的年度报告入口横幅（直达故事化报告；数据明细在报告尾页进）。
class YearReviewBanner extends StatelessWidget {
  const YearReviewBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final year = DateTime.now().year;
    return InkWell(
      key: const ValueKey('year-review-banner'),
      borderRadius: BorderRadius.circular(20),
      onTap: () => context.push(kYearReportPath),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primary.withValues(alpha: 0.16),
              scheme.primary.withValues(alpha: 0.06),
            ],
          ),
        ),
        child: Row(
          children: [
            Icon(Icons.celebration_outlined, color: scheme.primary, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$year 年度阅读报告',
                    style: TextStyle(
                      color: scheme.onSurface,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '翻开你的专属阅读之年',
                    style: TextStyle(
                      color: scheme.onSurface.withValues(alpha: 0.6),
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right,
              color: scheme.onSurface.withValues(alpha: 0.35),
              size: 18,
            ),
          ],
        ),
      ),
    );
  }
}

/// 时长文案（紧凑版）：`3.5 小时` / `42 分钟`。
String _compactDuration(int ms) {
  if (ms <= 0) return '0 分钟';
  if (ms < 3600000) return '${ms ~/ 60000} 分钟';
  return '${(ms / 3600000).toStringAsFixed(1)} 小时';
}

/// 年度回顾页配色：与统计页一致（Material 主题映射，不用阅读主题）。
class _ReviewPalette {
  const _ReviewPalette({
    required this.background,
    required this.chromeSurface,
    required this.chromeForeground,
    required this.accent,
  });

  factory _ReviewPalette.of(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return _ReviewPalette(
      background: theme.scaffoldBackgroundColor,
      chromeSurface: dark ? scheme.surfaceContainerLow : Colors.white,
      chromeForeground: scheme.onSurface,
      accent: scheme.primary,
    );
  }

  /// 页面底色。
  final Color background;

  /// 卡片 / 面板底色。
  final Color chromeSurface;

  /// 卡片上的主文字色。
  final Color chromeForeground;

  /// 主题主色（图表 / 选中态）。
  final Color accent;
}
