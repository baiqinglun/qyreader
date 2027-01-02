/// 全屏听书页面（封面与文稿）：整章句子随朗读滚动，当前句高亮，点句跳转；
/// 底部提供句进度、播放控制和语音设置。
///
/// 从阅读页的悬浮听书控件（FloatingTtsControls）或全局控制条进入；控制器是全局单例
/// （`ttsPlaybackProvider`），页面被盖住时阅读页的计时守卫（isListening）
/// 自动继续，本页不碰会话。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import '../../../core/widgets/app_sheet.dart';
import '../../shelf/shelf_controller.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router.dart' show readerPath;
import '../../../app/theme/motion.dart';
import '../../../app/theme/reading_theme.dart';
import '../../home/widgets/global_tts_bar.dart';
import '../reader_active_marker.dart';
import '../reader_settings.dart';
import 'audio_library.dart';
import 'tts_playback.dart';
import 'tts_settings.dart';
import 'tts_settings_sheet.dart';
import 'voice_picker_sheet.dart';

/// 全屏听书页面。
class TtsPage extends ConsumerStatefulWidget {
  /// 构造（bookId 来自路由；控制器是全局单例，从 provider 取）。
  const TtsPage({required this.bookId, super.key});

  /// 正在听的书 id。
  final String bookId;

  @override
  ConsumerState<TtsPage> createState() => _TtsPageState();
}

class _TtsPageState extends ConsumerState<TtsPage> {
  /// 文稿句子的 GlobalKey（自动滚动到当前句用，按需生长）。
  final List<GlobalKey> _sentenceKeys = <GlobalKey>[];
  final ScrollController _scrollController = ScrollController();

  int _lastAutoScrollIndex = -1;

  TtsPlayback get _tts => ref.read(ttsPlaybackProvider.notifier);

  /// 状态快照（Notifier.state 是 protected，外部一律走 provider）。
  TtsPlaybackState get _ttsState => ref.read(ttsPlaybackProvider);

  @override
  void initState() {
    super.initState();
    // 听书页本身就是听书界面：藏掉全局控制条（dispose 归还）
    TtsBarOverlay.suppress();
    final initial = ref.read(ttsPlaybackProvider);
    if (initial.active && initial.sentences.isNotEmpty) {
      _scheduleAutoScroll(initial.index);
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    TtsBarOverlay.unsuppress();
    super.dispose();
  }

  /// 回到书籍：阅读页还在栈里就退回，否则直接打开那本书的阅读页。
  void _backToBook() {
    if (ref.read(ttsPlaybackProvider).bookId == null) return;
    if (activeReaderBookSync() == widget.bookId) {
      context.pop();
    } else {
      context.push(readerPath(widget.bookId));
    }
  }

  /// 当前句变化后把文稿滚动到可见位置（未构建到视口时先按比例跳近再精对）。
  void _scheduleAutoScroll(int index) {
    if (index == _lastAutoScrollIndex) return;
    _lastAutoScrollIndex = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (index < 0 || index >= _sentenceKeys.length) return;
      final itemContext = _sentenceKeys[index].currentContext;
      if (itemContext != null) {
        Scrollable.ensureVisible(
          itemContext,
          alignment: 0.5,
          duration: const Duration(milliseconds: 320),
          curve: kSmoothCurve,
        );
        return;
      }
      if (!_scrollController.hasClients || _sentenceKeys.length <= 1) return;
      final ratio = (index / (_sentenceKeys.length - 1)).clamp(0.0, 1.0);
      final target = _scrollController.position.maxScrollExtent * ratio;
      _scrollController.jumpTo(target);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || index >= _sentenceKeys.length) return;
        final built = _sentenceKeys[index].currentContext;
        if (built == null) return;
        Scrollable.ensureVisible(
          built,
          alignment: 0.5,
          duration: const Duration(milliseconds: 220),
          curve: kSmoothCurve,
        );
      });
    });
  }

  Future<void> _togglePlay() async {
    final status = _ttsState.status;
    switch (status) {
      case TtsPlaybackStatus.playing:
        await _tts.pause();
      case TtsPlaybackStatus.paused:
        await _tts.resume();
      case TtsPlaybackStatus.preparing:
        // 启动窗口期也能挂起暂停（开读即停）
        await _tts.pause();
      case TtsPlaybackStatus.idle:
        // 有上次会话（同本书）就从停下的句子继续；否则提示去书里开始
        if (_tts.canRestart && _tts.lastBookId == widget.bookId) {
          await _tts.restart();
        } else {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('先在书籍里开始朗读，再来听书页控制')));
        }
    }
  }

  /// 底栏「语速」：0.1 步进滑杆（拖动即时生效并保存）。
  Future<void> _showSpeedSheet(ReadingTheme theme) {
    return showAppSheet<void>(
      context: context,
      backgroundColor: theme.chromeSurface,
      builder: (sheetContext) => Consumer(
        builder: (context, sheetRef, _) {
          final rate = sheetRef.watch(ttsSettingsControllerProvider).rate;
          final fg = theme.chromeForeground;
          return SheetLayout(
            maxHeightFactor: .55,
            header: SheetHeader(
              '语速',
              icon: Icons.speed,
              foreground: fg,
              accent: theme.accent,
            ),
            bodyPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 6),
                Row(
                  children: [
                    SizedBox(
                      width: 56,
                      child: Text('倍速', style: TextStyle(color: fg)),
                    ),
                    Expanded(
                      child: Slider(
                        key: const ValueKey('tts-page-rate'),
                        value: rate,
                        min: 0.5,
                        max: 2.0,
                        divisions: 15,
                        label: '${rate.toStringAsFixed(1)}×',
                        activeColor: theme.accent,
                        inactiveColor: theme.accent.withValues(alpha: .19),
                        onChanged: (v) => sheetRef
                            .read(ttsPlaybackProvider.notifier)
                            .updateRate(v),
                      ),
                    ),
                    SizedBox(
                      width: 48,
                      child: Text(
                        '${rate.toStringAsFixed(1)}×',
                        textAlign: TextAlign.right,
                        style: TextStyle(color: fg),
                      ),
                    ),
                  ],
                ),
                Text(
                  '0.1 步进；MiMo 云端当前句即时变速。',
                  style: TextStyle(
                    color: fg.withValues(alpha: 0.45),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  String _bgmDisplayName(String? bgmId) {
    if (bgmId == null) return '音乐';
    final track = findAudioTrack(
      allAudioTracks(ref.read(audioLibraryControllerProvider)),
      bgmId,
    );
    return track?.name ?? '音乐';
  }

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(readingSettingsControllerProvider).theme;
    final settings = ref.watch(ttsSettingsControllerProvider);
    final tts = ref.watch(ttsPlaybackProvider);
    final bookTitle = tts.bookTitle ?? '听书';

    // 当前句变化 → 滚动文稿
    ref.listen(ttsPlaybackProvider, (prev, next) {
      _scheduleAutoScroll(next.index);
    });

    final chapter = _tts.chapterTitle;
    final path = tts.bookId == null
        ? null
        : ref.watch(
            shelfItemsProvider.select(
              (items) => items.valueOrNull
                  ?.where((item) => item.book.id == tts.bookId)
                  .firstOrNull
                  ?.book
                  .coverPath,
            ),
          );
    return Scaffold(
      backgroundColor: const Color(0xff172226),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xff416d6c),
              Color(0xff19484a),
              Color(0xff172326),
              Color(0xff241b18),
            ],
            stops: [0, .4, .78, 1],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: LayoutBuilder(
                builder: (context, box) {
                  final manuscript = _ManuscriptView(
                    tts: tts,
                    keys: _sentenceKeys,
                    controller: _scrollController,
                  );
                  final art = _ListeningCover(path: path, title: bookTitle);
                  final controls = _Deck(
                    tts: tts,
                    voiceName: settings.voiceName ?? '音色',
                    bgmName: _bgmDisplayName(settings.bgmId),
                    onBackToBook: _backToBook,
                    onOpenSpeed: () => unawaited(_showSpeedSheet(theme)),
                    onOpenVoice: () =>
                        unawaited(showVoicePickerSheet(context, theme: theme)),
                    onOpenTimer: () =>
                        unawaited(showTtsTimerSheet(context, theme)),
                    onOpenBgm: () => unawaited(showTtsBgmSheet(context, theme)),
                    onOpenSettings: () =>
                        unawaited(showTtsSettingsSheet(context, theme)),
                    onTogglePlay: _togglePlay,
                  );
                  final short = box.maxHeight < 440 && box.maxWidth >= 510;
                  return Column(
                    children: [
                      _Header(
                        bookTitle: bookTitle,
                        chapter: chapter,
                        canBackToBook: tts.bookId != null,
                        onBackToBook: _backToBook,
                      ),
                      Expanded(
                        child: short
                            ? Row(
                                children: [
                                  if (box.maxWidth > 600 && tts.bookId != null)
                                    Expanded(
                                      child: Padding(
                                        padding: const EdgeInsets.all(16),
                                        child: art,
                                      ),
                                    ),
                                  Expanded(flex: 2, child: manuscript),
                                  Expanded(
                                    flex: 3,
                                    child: SingleChildScrollView(
                                      child: controls,
                                    ),
                                  ),
                                ],
                              )
                            : Column(
                                children: [
                                  Expanded(
                                    child: LayoutBuilder(
                                      builder: (context, space) => Column(
                                        children: [
                                          if (tts.bookId != null &&
                                              space.maxHeight > 210)
                                            SizedBox(
                                              height: math.min(
                                                space.maxHeight * .61,
                                                box.maxWidth * .78,
                                              ),
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      vertical: 9,
                                                    ),
                                                child: art,
                                              ),
                                            ),
                                          Expanded(child: manuscript),
                                        ],
                                      ),
                                    ),
                                  ),
                                  controls,
                                ],
                              ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ListeningCover extends StatelessWidget {
  const _ListeningCover({required this.path, required this.title});
  final String? path;
  final String title;
  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xff146164), Color(0xff08282e)],
        ),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                title,
                textAlign: TextAlign.center,
                maxLines: 4,
                style: const TextStyle(
                  color: Color(0xffffedd0),
                  fontFamily: 'serif',
                  fontSize: 26,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          const Flexible(
            child: FittedBox(
              child: Icon(
                Icons.auto_stories_outlined,
                size: 42,
                color: Color(0xffeac28b),
              ),
            ),
          ),
        ],
      ),
    );
    return Center(
      child: AspectRatio(
        aspectRatio: .75,
        child: Container(
          key: const ValueKey('tts-cover'),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            boxShadow: const [
              BoxShadow(
                color: Colors.black38,
                blurRadius: 26,
                offset: Offset(0, 12),
              ),
            ],
          ),
          child: path == null || path!.isEmpty
              ? fallback
              : Image.file(
                  File(path!),
                  fit: BoxFit.cover,
                  cacheWidth: 900,
                  errorBuilder: (_, __, ___) => fallback,
                ),
        ),
      ),
    );
  }
}

/// 页头：收起 + 书名 + 回到书籍。
class _Header extends StatelessWidget {
  const _Header({
    required this.bookTitle,
    required this.chapter,

    required this.canBackToBook,
    required this.onBackToBook,
  });

  final String bookTitle;
  final String? chapter;

  final bool canBackToBook;
  final VoidCallback onBackToBook;

  @override
  Widget build(BuildContext context) {
    const fg = Colors.white;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
      child: Row(
        children: [
          IconButton(
            style: IconButton.styleFrom(backgroundColor: Colors.white12),
            tooltip: '收起',
            onPressed: () => Navigator.of(context).maybePop(),
            icon: Icon(Icons.keyboard_arrow_down_rounded, color: fg, size: 28),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (chapter?.isNotEmpty ?? false)
                  Text(
                    bookTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                Text(
                  (chapter?.isNotEmpty ?? false) ? chapter! : bookTitle,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          if (canBackToBook)
            IconButton(
              key: const ValueKey('tts-page-back-to-book'),
              style: IconButton.styleFrom(backgroundColor: Colors.white12),
              tooltip: '回到书籍',
              onPressed: onBackToBook,
              icon: Icon(Icons.menu_book_outlined, color: fg),
            )
          else
            const SizedBox(width: 48),
        ],
      ),
    );
  }
}

/// 文稿视图：整章句子随朗读滚动，当前句高亮，点句跳转。
class _ManuscriptView extends ConsumerWidget {
  const _ManuscriptView({
    required this.tts,
    required this.keys,
    required this.controller,
  });

  final TtsPlaybackState tts;

  final List<GlobalKey> keys;
  final ScrollController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const fg = Colors.white;
    if (tts.sentences.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.graphic_eq_rounded,
              size: 44,
              color: fg.withValues(alpha: 0.3),
            ),
            const SizedBox(height: 12),
            Text(
              tts.error ?? '点下方播放键开始听书',
              textAlign: TextAlign.center,
              style: TextStyle(color: fg.withValues(alpha: 0.5), fontSize: 14),
            ),
          ],
        ),
      );
    }

    final current = tts.status == TtsPlaybackStatus.idle ? -1 : tts.index;
    // 按需生长句子 key
    while (keys.length < tts.sentences.length) {
      keys.add(GlobalKey());
    }

    return ListView.builder(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
      itemCount: tts.sentences.length,
      itemBuilder: (context, i) {
        final isCurrent = i == current;
        final isPast = i < current;
        final TextStyle style;
        if (isCurrent) {
          style = TextStyle(
            color: fg,
            fontSize: 18,
            height: 1.7,
            fontWeight: FontWeight.w600,
          );
        } else {
          style = TextStyle(
            color: fg.withValues(alpha: isPast ? 0.45 : 0.58),
            fontSize: 18,
            height: 1.7,
          );
        }
        return Padding(
          key: keys.length > i ? keys[i] : null,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => ref.read(ttsPlaybackProvider.notifier).goToSentence(i),
            child: Text(
              tts.sentences[i],
              textAlign: TextAlign.center,
              style: style,
            ),
          ),
        );
      },
    );
  }
}

/// 底部功能行 + 进度滑杆 + 运输排。
class _Deck extends ConsumerWidget {
  const _Deck({
    required this.tts,
    required this.voiceName,
    required this.bgmName,
    required this.onBackToBook,
    required this.onOpenSpeed,
    required this.onOpenVoice,
    required this.onOpenTimer,
    required this.onOpenBgm,
    required this.onOpenSettings,
    required this.onTogglePlay,
  });

  final TtsPlaybackState tts;

  final String voiceName;
  final String bgmName;
  final VoidCallback onBackToBook;
  final VoidCallback onOpenSpeed;
  final VoidCallback onOpenVoice;
  final VoidCallback onOpenTimer;
  final VoidCallback onOpenBgm;
  final VoidCallback onOpenSettings;
  final VoidCallback onTogglePlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const fg = Colors.white;
    final playing = tts.status == TtsPlaybackStatus.playing;
    final preparing = tts.status == TtsPlaybackStatus.preparing;
    final active = tts.active;
    final total = tts.total;
    final sliderMax = total > 1 ? (total - 1).toDouble() : 1.0;
    final sliderValue = total > 0
        ? tts.index.clamp(0, total - 1).toDouble()
        : 0.0;
    final rate = ref.watch(ttsSettingsControllerProvider).rate;

    return Container(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Text(
                  playing
                      ? '正在朗读'
                      : preparing
                      ? '准备中'
                      : active
                      ? '已暂停'
                      : '未播放',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
                const Spacer(),
                Text(
                  '${total > 0 ? tts.index + 1 : 0} / $total',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: SizedBox(
              height: 44,
              child: CustomPaint(
                painter: _Waveform(total == 1 ? 1 : sliderValue / sliderMax),
                child: Slider(
                  padding: EdgeInsets.zero,
                  inactiveColor: Colors.transparent,
                  thumbColor: Colors.white,
                  key: const ValueKey('tts-page-slider'),
                  value: sliderValue,
                  min: 0,
                  max: sliderMax,
                  label: total > 0 ? '${tts.index + 1}/$total 句' : null,
                  activeColor: Colors.transparent,
                  onChanged: active && total > 0
                      ? (v) => ref
                            .read(ttsPlaybackProvider.notifier)
                            .goToSentence(v.round())
                      : null,
                ),
              ),
            ),
          ),
          LayoutBuilder(
            builder: (context, box) => FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: math.max(280, box.maxWidth),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    IconButton(
                      key: const ValueKey('tts-page-stop'),
                      tooltip: '停止',
                      onPressed: active
                          ? () => ref.read(ttsPlaybackProvider.notifier).stop()
                          : null,
                      icon: Icon(Icons.stop_rounded, color: fg, size: 32),
                    ),

                    IconButton(
                      key: const ValueKey('tts-page-prev'),
                      tooltip: '上一句',
                      onPressed: active
                          ? () => ref
                                .read(ttsPlaybackProvider.notifier)
                                .previousSentence()
                          : null,
                      icon: Icon(
                        Icons.fast_rewind_rounded,
                        color: fg,
                        size: 26,
                      ),
                    ),
                    GestureDetector(
                      key: const ValueKey('tts-page-play'),
                      onTap: onTogglePlay,
                      child: Container(
                        width: 68,
                        height: 68,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          preparing
                              ? Icons.hourglass_top_rounded
                              : (playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded),
                          color: Colors.black,
                          size: 38,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('tts-page-next'),
                      tooltip: '下一句',
                      onPressed: active
                          ? () => ref
                                .read(ttsPlaybackProvider.notifier)
                                .nextSentence()
                          : null,
                      icon: Icon(
                        Icons.fast_forward_rounded,
                        color: fg,
                        size: 26,
                      ),
                    ),
                    // 定时：没定时时是普通图标按钮；定了时图标下方常驻倒计时
                    //（暂停中变灰：倒计时停走，继续朗读后接着走）。倒计时走独立的
                    // ValueNotifier，不随听书状态每秒重建整页。点按打开独立的
                    //「定时停止」面板（只含时长与倒计时，不含其他设置）。
                    ValueListenableBuilder<Duration?>(
                      valueListenable: ref
                          .read(ttsPlaybackProvider.notifier)
                          .remaining,
                      builder: (context, remaining, _) => _TimerButton(
                        remaining: remaining,
                        paused: tts.status == TtsPlaybackStatus.paused,
                        onTap: onOpenTimer,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // 功能行：原文 / 语速 / 音色 / 音乐 / 设置
          Row(
            children: [
              _DeckSlot(
                icon: Icons.menu_book_outlined,
                label: '原文',
                fg: fg,
                onTap: onBackToBook,
              ),
              _DeckSlot(
                customIcon: Text(
                  '${rate.toStringAsFixed(1)}x',
                  style: TextStyle(
                    color: fg,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                label: '语速',
                fg: fg,
                onTap: onOpenSpeed,
              ),
              _DeckSlot(
                icon: Icons.record_voice_over_outlined,
                label: voiceName,
                fg: fg,
                onTap: onOpenVoice,
              ),
              _DeckSlot(
                key: const ValueKey('tts-page-bgm'),
                icon: Icons.music_note_outlined,
                label: bgmName,
                fg: fg,
                onTap: onOpenBgm,
              ),
              _DeckSlot(
                key: const ValueKey('tts-page-settings'),
                icon: Icons.settings_outlined,
                label: '设置',
                fg: fg,
                onTap: onOpenSettings,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 定时按钮（听书页运输排右侧）：图标 + 倒计时。
class _TimerButton extends StatelessWidget {
  const _TimerButton({
    required this.remaining,
    required this.paused,

    required this.onTap,
  });

  /// 定时剩余时间；null = 没定时，只显示图标。
  final Duration? remaining;

  /// 是否暂停中（倒计时停走，显示成灰色）。
  final bool paused;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const fg = Colors.white;
    final remaining = this.remaining;
    final countdown = remaining == null
        ? null
        : formatSleepRemaining(remaining);
    // 暂停中倒计时停走：用正文色，避免看起来还在走
    final tint = remaining != null && !paused ? const Color(0xffffd39a) : fg;
    final semantics = countdown == null
        ? '定时 / 设置'
        : '定时停止${paused ? '（暂停中）' : ''}，剩余 $countdown，点按修改';
    return Semantics(
      button: true,
      label: semantics,
      child: Tooltip(
        message: countdown ?? '定时 / 设置',
        child: InkWell(
          key: const ValueKey('tts-page-timer'),
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            width: 64,
            height: 68,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.alarm_rounded,
                  color: tint,
                  size: countdown == null ? 28 : 22,
                ),
                if (countdown != null)
                  Text(
                    countdown,
                    key: const ValueKey('tts-page-countdown'),
                    style: TextStyle(
                      color: tint,
                      fontSize: 12,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 一个功能位：图标（或自定义内容）+ 标签。
class _DeckSlot extends StatelessWidget {
  const _DeckSlot({
    super.key,
    required this.label,
    required this.fg,
    required this.onTap,
    this.icon,
    this.customIcon,
  });

  final String label;
  final Color fg;
  final VoidCallback onTap;
  final IconData? icon;
  final Widget? customIcon;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 24,
                child: customIcon ?? Icon(icon, color: fg, size: 24),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg.withValues(alpha: 0.75),
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 以句序表示进度，柱高只作装饰。
class _Waveform extends CustomPainter {
  const _Waveform(this.progress);
  final double progress;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    for (double x = 1.5; x < size.width; x += 5.5) {
      final extent = 3 + 7 * math.sin(x * .31).abs() * math.cos(x * .08).abs();
      pen.color = x <= size.width * progress ? Colors.white : Colors.white24;
      canvas.drawLine(
        Offset(x, size.height / 2 - extent),
        Offset(x, size.height / 2 + extent),
        pen,
      );
    }
  }

  @override
  bool shouldRepaint(_Waveform oldDelegate) => progress != oldDelegate.progress;
}
