/// 年度报告（故事化翻页）数据构建：纯函数，页面与测试共用。
///
/// 不做虚假的用户对比（本地优先没有云端数据），趣味换算与人格标签
/// 全部来自本机真实数据。
library;

import 'dart:ui';

import '../../domain/entities/reading_stats.dart';
import '../../domain/entities/year_review.dart';

/// 报告页类型。
enum YearReportKind {
  /// 封面。
  cover,

  /// 全年总时长（含趣味换算）。
  hours,

  /// 阅读人格（按时段高峰推导）。
  persona,

  /// 全年节奏（阅读天数 / 最长连续）。
  rhythm,

  /// 高峰月份。
  peakMonth,

  /// 年度之书（陪你最久的书）。
  topBook,

  /// 合上与遇见（读完 / 新增）。
  books,

  /// 尾页总结。
  outro,

  /// 空数据占位页。
  empty,
}

/// 一页报告的配色：浅色渐变背景 + 深色文字 + 彩色强调。
class YearReportPalette {
  const YearReportPalette({
    required this.bgTop,
    required this.bgBottom,
    required this.accent,
    required this.fg,
  });

  /// 渐变顶部色。
  final Color bgTop;

  /// 渐变底部色。
  final Color bgBottom;

  /// 强调色（数字 / 高亮）。
  final Color accent;

  /// 正文深色。
  final Color fg;
}

/// 报告页正文色（全篇统一深紫灰）。
const Color kYearReportFg = Color(0xFF2A2440);

/// 各页固定配色（糖果浅渐变，参考年度报告海报风）。
const Map<YearReportKind, YearReportPalette> kYearReportPalettes = {
  YearReportKind.cover: YearReportPalette(
    bgTop: Color(0xFFFFF1E3),
    bgBottom: Color(0xFFFFD9E2),
    accent: Color(0xFF6C5CE7),
    fg: kYearReportFg,
  ),
  YearReportKind.hours: YearReportPalette(
    bgTop: Color(0xFFE8F4FF),
    bgBottom: Color(0xFFD6E6FA),
    accent: Color(0xFF2F6FED),
    fg: kYearReportFg,
  ),
  YearReportKind.persona: YearReportPalette(
    bgTop: Color(0xFFFFF7D6),
    bgBottom: Color(0xFFFFE7C7),
    accent: Color(0xFFE67E22),
    fg: kYearReportFg,
  ),
  YearReportKind.rhythm: YearReportPalette(
    bgTop: Color(0xFFE9FFF3),
    bgBottom: Color(0xFFD9F7E8),
    accent: Color(0xFF27AE60),
    fg: kYearReportFg,
  ),
  YearReportKind.peakMonth: YearReportPalette(
    bgTop: Color(0xFFFFE9F4),
    bgBottom: Color(0xFFFFD6E0),
    accent: Color(0xFFE84393),
    fg: kYearReportFg,
  ),
  YearReportKind.topBook: YearReportPalette(
    bgTop: Color(0xFFEFE9FF),
    bgBottom: Color(0xFFE3DCFF),
    accent: Color(0xFF6C5CE7),
    fg: kYearReportFg,
  ),
  YearReportKind.books: YearReportPalette(
    bgTop: Color(0xFFFFF3E0),
    bgBottom: Color(0xFFFFE0B2),
    accent: Color(0xFFF39C12),
    fg: kYearReportFg,
  ),
  YearReportKind.outro: YearReportPalette(
    bgTop: Color(0xFFE3F2FD),
    bgBottom: Color(0xFFFFE3EC),
    accent: Color(0xFF5B8DEF),
    fg: kYearReportFg,
  ),
  YearReportKind.empty: YearReportPalette(
    bgTop: Color(0xFFF3F1FA),
    bgBottom: Color(0xFFE6E1F5),
    accent: Color(0xFF6C5CE7),
    fg: kYearReportFg,
  ),
};

/// 阅读人格标签。
class YearPersona {
  const YearPersona(this.label, this.desc);

  /// 标签（如「夜航读者」）。
  final String label;

  /// 一句描述。
  final String desc;
}

/// 一页报告。
class YearReportSlide {
  const YearReportSlide({
    required this.kind,
    required this.kicker,
    required this.bigValue,
    required this.bigUnit,
    required this.lines,
    this.bookTitle,
  });

  /// 页类型（决定配色与布局）。
  final YearReportKind kind;

  /// 页首小字引导（如「这一年」）。
  final String kicker;

  /// 大字主体（数字 / 人格标签 / 书名）。
  final String bigValue;

  /// 大字后的单位 / 下一行小字（可为空串）。
  final String bigUnit;

  /// 补充行（每行一条小字）。
  final List<String> lines;

  /// 年度之书的书名（topBook 页专用，长文本自动缩放）。
  final String? bookTitle;

  /// 配色。
  YearReportPalette get palette => kYearReportPalettes[kind]!;
}

/// 阅读人格：按 24 小时桶的时段组占比判定。
///
/// 时段组：夜 22–4 点、晨 5–10 点、午后 11–17 点、黄昏 18–21 点；
/// 某组占全年 ≥ 35% 才给该组标签，否则是「随缘读者」。
YearPersona yearPersona(List<StatsBucket> hours) {
  int sumOf(List<int> idx) => [
        for (final i in idx) if (i >= 0 && i < hours.length) hours[i].durationMs,
      ].fold(0, (a, b) => a + b);
  final total = sumOf([for (var i = 0; i < 24; i++) i]);
  if (total <= 0) return const YearPersona('随缘读者', '什么时候翻书，都是好时候');

  // 夜航：22、23、0–4；晨光：5–10；午后：11–17；黄昏：18–21。
  final night = sumOf([22, 23, 0, 1, 2, 3, 4]);
  final dawn = sumOf([5, 6, 7, 8, 9, 10]);
  final noon = sumOf([11, 12, 13, 14, 15, 16, 17]);
  final dusk = sumOf([18, 19, 20, 21]);
  final best = [
    (night, const YearPersona('夜航读者', '深夜的书页，只属于你')),
    (dawn, const YearPersona('晨光读者', '清晨的第一缕光，落在字里行间')),
    (noon, const YearPersona('日间读者', '把忙碌的日子，过出阅读的节奏')),
    (dusk, const YearPersona('黄昏读者', '天色渐暗，正好读到心里')),
  ]..sort((a, b) => b.$1.compareTo(a.$1));
  if (best.first.$1 / total >= 0.35) return best.first.$2;
  return const YearPersona('随缘读者', '什么时候翻书，都是好时候');
}

/// 总时长的趣味换算：≥ 1 部电影（120 分钟）算电影，
/// 否则 ≥ 1 杯咖啡（25 分钟）算咖啡，再小返回 null。
String? durationEquiv(int durationMs) {
  final minutes = durationMs ~/ 60000;
  final movies = minutes ~/ 120;
  if (movies >= 1) return '≈ $movies 部电影的时间';
  final cups = minutes ~/ 25;
  if (cups >= 1) return '≈ $cups 杯咖啡的时间';
  return null;
}

/// 时长文案（报告页用，小时一位小数 / 分钟）。
String reportDuration(int ms) {
  if (ms <= 0) return '0 分钟';
  final minutes = ms ~/ 60000;
  if (minutes < 60) return '$minutes 分钟';
  final hours = minutes / 60;
  final value = hours >= 100 ? hours.round().toString() : hours.toStringAsFixed(1);
  return '${value.endsWith('.0') ? value.substring(0, value.length - 2) : value} 小时';
}

/// 构建报告页序列。
///
/// 空数据只有封面 + 空态页；有数据时按真实内容裁剪：
/// 高峰月 / 年度之书 / 合上遇见等页在没有对应数据时自动跳过。
List<YearReportSlide> buildYearReportSlides(YearReviewStats data) {
  final slides = <YearReportSlide>[
    YearReportSlide(
      kind: YearReportKind.cover,
      kicker: 'QYReader · 年度报告',
      bigValue: '${data.year} · 我的阅读之年',
      bigUnit: '上滑，翻开你的这一年',
      lines: const [],
    ),
  ];
  if (!data.hasData) {
    slides.add(
      YearReportSlide(
        kind: YearReportKind.empty,
        kicker: '2026 年度报告',
        bigValue: '这一年还没有阅读记录',
        bigUnit: '去读几页书，明年这时见',
        lines: const [],
      ),
    );
    return slides;
  }

  final equiv = durationEquiv(data.durationMs);
  slides.add(
    YearReportSlide(
      kind: YearReportKind.hours,
      kicker: '这一年',
      bigValue: reportDuration(data.durationMs),
      bigUnit: '你在书页间停留',
      lines: [
        if (equiv != null) equiv,
        '${data.sessions} 段会话 · ${data.charsRead ~/ 10000 >= 1 ? '${(data.charsRead / 10000).toStringAsFixed(1)} 万字' : '${data.charsRead} 字'}',
      ],
    ),
  );

  final persona = yearPersona(data.hours);
  slides.add(
    YearReportSlide(
      kind: YearReportKind.persona,
      kicker: '你的阅读人格',
      bigValue: persona.label,
      bigUnit: persona.desc,
      lines: const [],
    ),
  );

  final yearDays = data.days.isEmpty ? 1 : data.days.length;
  final pct = ((data.activeDays / yearDays) * 100).round();
  slides.add(
    YearReportSlide(
      kind: YearReportKind.rhythm,
      kicker: '全年节奏',
      bigValue: '${data.activeDays} 天',
      bigUnit: '翻开过书页，占全年 $pct%',
      lines: ['最长连续 ${data.longestStreak} 天'],
    ),
  );

  final peak = data.peakMonth;
  if (peak != null) {
    final minutes = data.monthly[peak - 1].durationMs ~/ 60000;
    slides.add(
      YearReportSlide(
        kind: YearReportKind.peakMonth,
        kicker: '你的阅读巅峰',
        bigValue: '$peak 月',
        bigUnit: '读得最多的一个月',
        lines: ['这个月读了 ${minutes >= 60 ? '${minutes ~/ 60} 小时 ${minutes % 60} 分' : '$minutes 分钟'}'],
      ),
    );
  }

  if (data.books.isNotEmpty && data.books.first.durationMs > 0) {
    final top = data.books.first;
    final share = data.durationMs <= 0
        ? 0
        : (top.durationMs / data.durationMs * 100).round();
    slides.add(
      YearReportSlide(
        kind: YearReportKind.topBook,
        kicker: '年度之书 · 它陪你最久',
        bigValue: top.title,
        bigUnit: '',
        lines: [
          reportDuration(top.durationMs),
          '占全年阅读的 $share%',
        ],
        bookTitle: top.title,
      ),
    );
  }

  if (data.finishedBooks > 0 || data.addedBooks > 0) {
    slides.add(
      YearReportSlide(
        kind: YearReportKind.books,
        kicker: '合上与遇见',
        bigValue: '${data.finishedBooks} 本',
        bigUnit: '今年合上的书',
        lines: ['书架遇见 ${data.addedBooks} 本新书'],
      ),
    );
  }

  slides.add(
    YearReportSlide(
      kind: YearReportKind.outro,
      kicker: '感谢每一页',
      bigValue: '${data.year}',
      bigUnit: '阅读仍在继续',
      lines: [
        reportDuration(data.durationMs),
        '${data.activeDays} 天在读',
        '${data.finishedBooks} 本合上',
      ],
    ),
  );
  return slides;
}
