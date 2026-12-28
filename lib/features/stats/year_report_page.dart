/// 年度报告（故事化翻页）：全屏沉浸式上下翻页，糖果渐变 + 大字数字。
///
/// 参考「年度报告」海报风：每页一个主题、一套配色；本地真实数据驱动的
/// 趣味换算与阅读人格，不做虚假的用户对比。
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../app/providers.dart';
import '../../../app/router.dart';
import '../../../domain/entities/year_review.dart';
import 'year_report_data.dart';

/// 年度报告页（故事化翻页）。
class YearReportPage extends ConsumerStatefulWidget {
  const YearReportPage({this.initialYear, super.key});

  /// 初始年份（缺省 = 当前年）。
  final int? initialYear;

  @override
  ConsumerState<YearReportPage> createState() => _YearReportPageState();
}

class _YearReportPageState extends ConsumerState<YearReportPage> {
  late int _year;
  YearReviewStats? _data;
  String? _error;
  bool _loading = false;
  final PageController _controller = PageController();

  @override
  void initState() {
    super.initState();
    final now = DateTime.now().year;
    var year = widget.initialYear ?? now;
    if (year > now) year = now;
    if (year < 2000) year = 2000;
    _year = year;
    _load();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF3F1FA),
      body: _error != null
          ? SafeArea(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('报告加载失败：$_error'),
                    const SizedBox(height: 12),
                    TextButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              ),
            )
          : _loading || _data == null
          ? const Center(child: CircularProgressIndicator())
          : _ReportPager(data: _data!, controller: _controller),
    );
  }
}

class _ReportPager extends StatelessWidget {
  const _ReportPager({required this.data, required this.controller});

  final YearReviewStats data;
  final PageController controller;

  @override
  Widget build(BuildContext context) {
    final slides = buildYearReportSlides(data);
    return Stack(
      children: [
        PageView.builder(
          controller: controller,
          scrollDirection: Axis.vertical,
          itemCount: slides.length,
          itemBuilder: (context, i) => _ReportSlideView(
            slide: slides[i],
            isLast: i == slides.length - 1,
            data: data,
          ),
        ),
        // 右上角关闭
        SafeArea(
          child: Align(
            alignment: Alignment.topRight,
            child: Padding(
              padding: const EdgeInsets.only(top: 4, right: 8),
              child: IconButton(
                key: const ValueKey('year-report-close'),
                tooltip: '关闭',
                onPressed: () {
                  if (Navigator.of(context).canPop()) {
                    Navigator.of(context).pop();
                  }
                },
                icon: Icon(
                  Icons.close_rounded,
                  color: slides.first.palette.fg.withValues(alpha: 0.55),
                ),
              ),
            ),
          ),
        ),
        // 底部页码点
        if (slides.length > 1)
          SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: ListenableBuilder(
                  listenable: controller,
                  builder: (context, _) => _Dots(
                    count: slides.length,
                    current: controller.hasClients
                        ? (controller.page ?? 0).round()
                        : 0,
                    fg: slides.first.palette.fg,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.current, required this.fg});

  final int count;
  final int current;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < count; i++)
          Container(
            width: i == current ? 16 : 6,
            height: 6,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              color: fg.withValues(alpha: i == current ? 0.55 : 0.18),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
      ],
    );
  }
}

/// 单页渲染：渐变背景 + 装饰光斑 + 居中内容。
class _ReportSlideView extends StatelessWidget {
  const _ReportSlideView({
    required this.slide,
    required this.isLast,
    required this.data,
  });

  final YearReportSlide slide;
  final bool isLast;
  final YearReviewStats data;

  @override
  Widget build(BuildContext context) {
    final palette = slide.palette;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [palette.bgTop, palette.bgBottom],
        ),
      ),
      child: Stack(
        children: [
          const _DecorBlobs(),
          SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      slide.kicker,
                      style: TextStyle(
                        color: palette.fg.withValues(alpha: 0.55),
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 2,
                      ),
                    ),
                    const SizedBox(height: 14),
                    if (slide.bookTitle != null)
                      // 书名可能很长：自动缩放避免溢出。
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.sizeOf(context).width - 64,
                          ),
                          child: Text(
                            slide.bigValue,
                            style: TextStyle(
                              color: palette.accent,
                              fontSize: 40,
                              fontWeight: FontWeight.w800,
                              height: 1.25,
                            ),
                          ),
                        ),
                      )
                    else
                      Text(
                        slide.bigValue,
                        style: TextStyle(
                          color: palette.accent,
                          fontSize: slide.bigValue.length > 8 ? 34 : 56,
                          fontWeight: FontWeight.w800,
                          height: 1.2,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    if (slide.bigUnit.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        slide.bigUnit,
                        style: TextStyle(
                          color: palette.fg.withValues(alpha: 0.85),
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    for (final line in slide.lines) ...[
                      const SizedBox(height: 8),
                      Text(
                        line,
                        style: TextStyle(
                          color: palette.fg.withValues(alpha: 0.6),
                          fontSize: 14,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                    if (isLast && data.hasData) ...[
                      const SizedBox(height: 28),
                      // 海报卡挂进组件树才能被 RepaintBoundary 截图保存。
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: MediaQuery.sizeOf(context).height * 0.40,
                        ),
                        child: AspectRatio(
                          aspectRatio: 9 / 13,
                          child: RepaintBoundary(
                            key: _posterKey,
                            child: _ReportPoster(data: data),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      const _OutroActions(),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 尾页操作区：保存海报 / 分享 / 数据明细。
class _OutroActions extends StatelessWidget {
  const _OutroActions();

  @override
  Widget build(BuildContext context) {
    final palette = kYearReportPalettes[YearReportKind.outro]!;
    Widget chip(IconData icon, String label, VoidCallback onTap) => FilledButton.tonalIcon(
          key: ValueKey('year-report-$label'),
          onPressed: onTap,
          style: FilledButton.styleFrom(
            backgroundColor: palette.fg.withValues(alpha: 0.08),
            foregroundColor: palette.fg,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          ),
          icon: Icon(icon, size: 18),
          label: Text(label, style: const TextStyle(fontSize: 13)),
        );
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        chip(Icons.download_rounded, '保存海报', () => _savePoster(context)),
        chip(Icons.ios_share_rounded, '分享', () => _sharePoster(context)),
        chip(
          Icons.insert_chart_outlined_rounded,
          '数据明细',
          () => context.push(kYearReviewPath),
        ),
      ],
    );
  }

  /// await 之间不跨用 BuildContext：入口同步捕获 ScaffoldMessenger。
  void _show(ScaffoldMessengerState messenger, String message) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _savePoster(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final bytes = await _capturePoster();
    if (bytes == null) {
      _show(messenger, '生成海报失败，请重试');
      return;
    }
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        try {
          if (!await Gal.hasAccess(toAlbum: true)) {
            await Gal.requestAccess(toAlbum: true);
          }
          await Gal.putImageBytes(bytes, album: 'QYReader', name: _fileName());
          _show(messenger, '海报已保存到相册');
          return;
        } catch (_) {
          // 相册权限被拒 / 平台不支持：退回应用目录保存。
        }
      }
      final path = await _writeTemp(bytes);
      _show(messenger, '海报已保存到 $path');
    } catch (e) {
      _show(messenger, '保存失败：$e');
    }
  }

  Future<void> _sharePoster(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final bytes = await _capturePoster();
      if (bytes == null) {
        _show(messenger, '生成海报失败，请重试');
        return;
      }
      final path = await _writeTemp(bytes);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(path, mimeType: 'image/png')],
          text: '我的年度阅读报告',
        ),
      );
    } catch (e) {
      _show(messenger, '分享失败：$e');
    }
  }
}

/// 尾页海报（渐变总结卡，RepaintBoundary 截图保存）。
///
/// 内容按固定 280 设计宽排版，外层 FittedBox 整体缩放，
/// 任何屏高都不会溢出。
class _ReportPoster extends StatelessWidget {
  const _ReportPoster({required this.data});

  final YearReviewStats data;

  @override
  Widget build(BuildContext context) {
    final palette = kYearReportPalettes[YearReportKind.outro]!;
    final fg = palette.fg;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [palette.bgTop, palette.bgBottom],
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(
            width: 280,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 24, 22, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'QYReader · 年度报告',
                    style: TextStyle(
                      color: fg.withValues(alpha: 0.5),
                      fontSize: 11,
                      letterSpacing: 3,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    '${data.year} · 我的阅读之年',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 18),
                  _posterNumber(
                    reportDuration(data.durationMs),
                    '全年阅读时长',
                    fg,
                    palette.accent,
                  ),
                  const SizedBox(height: 14),
                  _posterNumber('${data.activeDays} 天', '翻开过书页', fg, palette.accent),
                  const SizedBox(height: 14),
                  _posterNumber('${data.finishedBooks} 本', '今年合上的书', fg, palette.accent),
                  const SizedBox(height: 14),
                  _posterNumber(
                    yearPersona(data.hours).label,
                    '我的阅读人格',
                    fg,
                    palette.accent,
                  ),
                  const SizedBox(height: 18),
                  Text(
                    '感谢每一页 · 阅读仍在继续',
                    style: TextStyle(
                      color: fg.withValues(alpha: 0.55),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _posterNumber(String value, String label, Color fg, Color accent) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: accent,
              fontSize: 30,
              fontWeight: FontWeight.w800,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(color: fg.withValues(alpha: 0.6), fontSize: 12),
          ),
        ],
      );
}

// ---- 海报截图 / 保存 / 分享（与我的阅读分享面板同一套链路） ----

final GlobalKey _posterKey = GlobalKey();
bool _posterCapturing = false;

Future<Uint8List?> _capturePoster() async {
  if (_posterCapturing) return null;
  _posterCapturing = true;
  try {
    await WidgetsBinding.instance.endOfFrame;
    final boundary =
        _posterKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;
    final image = await boundary.toImage(pixelRatio: 3);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  } catch (_) {
    return null;
  } finally {
    _posterCapturing = false;
  }
}

Future<String> _writeTemp(Uint8List bytes) async {
  final dir = await getApplicationDocumentsDirectory();
  final out = Directory(p.join(dir.path, 'QYReader', 'shares'));
  await out.create(recursive: true);
  final file = File(p.join(out.path, '${_fileName()}.png'));
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

String _fileName() {
  final now = DateTime.now();
  final stamp =
      '${now.year}'
      '${now.month.toString().padLeft(2, '0')}'
      '${now.day.toString().padLeft(2, '0')}-'
      '${now.hour.toString().padLeft(2, '0')}'
      '${now.minute.toString().padLeft(2, '0')}'
      '${now.second.toString().padLeft(2, '0')}';
  return 'qyreader-year-report-$stamp';
}

/// 装饰光斑：位置由固定公式生成（无随机），保证每页观感稳定。
class _DecorBlobs extends StatelessWidget {
  const _DecorBlobs();

  /// 每页 3 个半透明圆，位置按页序错开。
  static const List<(double, double, double, double)> _spots = [
    // (left 比例, top 比例, 半径, 透明度)
    (0.82, 0.08, 90, 0.35),
    (0.06, 0.62, 120, 0.30),
    (0.70, 0.85, 70, 0.28),
    (0.15, 0.14, 60, 0.25),
    (0.88, 0.55, 100, 0.22),
    (0.40, 0.90, 80, 0.24),
  ];

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          return Stack(
            children: [
              for (var i = 0; i < _spots.length; i++)
                Positioned(
                  left: constraints.maxWidth * _spots[i].$1,
                  top: constraints.maxHeight * _spots[i].$2,
                  child: Container(
                    width: _spots[i].$3,
                    height: _spots[i].$3,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: _spots[i].$4),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
