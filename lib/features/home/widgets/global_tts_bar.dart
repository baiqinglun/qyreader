/// 全局悬浮听书控制：右下角显示封面进度、暂停和结束按钮。
/// 主框架底栏上方与全局覆盖层各有一个挂载点（互不叠显）；
/// 听书页通过计数隐藏全局控件，阅读页不再自绘控件、由覆盖层统一提供。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/router.dart'
    show readerPath, readerTtsPath, routerProvider;
import '../../../app/transitions/book_open_transition.dart';
import '../../../core/locator.dart' as locators;
import '../../shelf/shelf_controller.dart';
import '../../reader/tts/tts_playback.dart';

/// 主框架路由（覆盖层在这些路径上不重复显示）。
const Set<String> _kShellRoutes = <String>{'/', '/shelf', '/stats'};

/// 全局悬浮听书按钮。
class FloatingTtsControls extends StatelessWidget {
  const FloatingTtsControls({
    required this.state,
    required this.coverPath,
    required this.onOpen,
    required this.onPause,
    required this.onResume,
    required this.onStop,
    this.remainingListenable,
    super.key,
  });
  final TtsPlaybackState state;
  final String? coverPath;
  final VoidCallback onOpen;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onStop;

  /// 定时停止的剩余时间（null 值 = 没定时）；不传则不显示倒计时。
  final ValueListenable<Duration?>? remainingListenable;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final playing =
        state.status == TtsPlaybackStatus.playing ||
        state.status == TtsPlaybackStatus.preparing;
    final progress = state.total > 0
        ? ((state.index + 1) / state.total).clamp(0.0, 1.0)
        : 0.0;
    final listenable = remainingListenable;
    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 6,
      shadowColor: scheme.shadow.withValues(alpha: 0.2),
      borderRadius: BorderRadius.circular(32),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 定时停止的倒计时：定了时挂在控件上方（暂停中变灰）
            if (listenable != null)
              ValueListenableBuilder<Duration?>(
                valueListenable: listenable,
                builder: (context, left, _) {
                  final countdown = left == null
                      ? null
                      : formatSleepRemaining(left);
                  if (countdown == null) return const SizedBox.shrink();
                  final paused = state.status == TtsPlaybackStatus.paused;
                  final color = paused
                      ? scheme.onSurfaceVariant
                      : scheme.primary;
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(6, 2, 6, 2),
                    child: Row(
                      key: const ValueKey('tts-floating-countdown'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.alarm_rounded, size: 14, color: color),
                        const SizedBox(width: 3),
                        Text(
                          countdown,
                          style: TextStyle(
                            color: color,
                            fontSize: 12,
                            height: 1.2,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  button: true,
                  label:
                      '打开${state.bookTitle ?? '书籍'}的朗读位置，章节进度百分之${(progress * 100).round()}',
                  child: InkWell(
                    key: const ValueKey('tts-floating-cover'),
                    customBorder: const CircleBorder(),
                    onTap: onOpen,
                    child: SizedBox(
                      width: 56,
                      height: 56,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          SizedBox(
                            width: 52,
                            height: 52,
                            child: ExcludeSemantics(
                              child: CircularProgressIndicator(
                                value: progress,
                                strokeWidth: 3,
                                backgroundColor: scheme.outlineVariant,
                                valueColor: AlwaysStoppedAnimation(
                                  scheme.primary,
                                ),
                              ),
                            ),
                          ),
                          ClipOval(
                            child: SizedBox(
                              width: 42,
                              height: 42,
                              child: coverPath == null || coverPath!.isEmpty
                                  ? ColoredBox(
                                      color: scheme.surfaceContainerHighest,
                                      child: Icon(
                                        Icons.menu_book_outlined,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    )
                                  : Image.file(
                                      File(coverPath!),
                                      fit: BoxFit.cover,
                                      cacheWidth:
                                          (42 *
                                                  MediaQuery.devicePixelRatioOf(
                                                    context,
                                                  ))
                                              .ceil(),
                                      errorBuilder: (_, __, ___) => ColoredBox(
                                        color: scheme.surfaceContainerHighest,
                                        child: Icon(
                                          Icons.menu_book_outlined,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _FloatingAction(
                  label: playing ? '暂停朗读' : '继续朗读',
                  icon: playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  color: scheme.primary,
                  onTap: playing ? onPause : onResume,
                ),
                const SizedBox(width: 8),
                _FloatingAction(
                  label: '结束朗读',
                  icon: Icons.stop_rounded,
                  color: scheme.onSurfaceVariant,
                  onTap: onStop,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FloatingAction extends StatelessWidget {
  const _FloatingAction({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: SizedBox(
        width: 48,
        height: 48,
        child: Icon(icon, color: color, size: 28),
      ),
    ),
  );
}

Widget _buildTtsBar(
  WidgetRef ref,
  TtsPlaybackState tts, {
  required String barKey,
}) {
  final items = ref.watch(shelfItemsProvider).valueOrNull;
  final matches = items?.where((item) => item.book.id == tts.bookId);
  final coverPath = matches == null || matches.isEmpty
      ? null
      : matches.first.book.coverPath;
  return FloatingTtsControls(
    key: ValueKey(barKey),
    state: tts,
    coverPath: coverPath,
    remainingListenable: ref.read(ttsPlaybackProvider.notifier).remaining,
    onOpen: () {
      final router = ref.read(routerProvider);
      final top =
          router.routerDelegate.currentConfiguration.last.matchedLocation;
      // 已经在阅读页（控件由覆盖层统一提供）：点封面直接进全屏听书页，
      // 不再往栈上再压一个阅读页。
      if (top.startsWith('/reader/') && !top.endsWith('/tts')) {
        unawaited(router.push(readerTtsPath(tts.bookId!)));
        return;
      }
      final highlight = tts.highlight;
      unawaited(
        router.push(
          readerPath(tts.bookId!),
          extra: BookLaunch(
            bookId: tts.bookId!,
            kind: BookLaunchKind.card,
            coverPath: coverPath,
            initialLocatorJson: highlight == null
                ? null
                : locators.locatorToJson(
                    locators.Locator(
                      chapterIndex: highlight.chapterIndex,
                      offset: highlight.start,
                    ),
                  ),
          ),
        ),
      );
    },
    onPause: () => unawaited(ref.read(ttsPlaybackProvider.notifier).pause()),
    onResume: () => unawaited(ref.read(ttsPlaybackProvider.notifier).resume()),
    onStop: () => unawaited(ref.read(ttsPlaybackProvider.notifier).stop()),
  );
}

/// 主框架右下角的悬浮听书控件。
class GlobalTtsBar extends ConsumerWidget {
  const GlobalTtsBar({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tts = ref.watch(ttsPlaybackProvider);
    if (!tts.active || tts.bookId == null) return const SizedBox.shrink();
    return _buildTtsBar(ref, tts, barKey: 'home-tts-bar');
  }
}

/// 全局覆盖层（MaterialApp.builder 挂载）：非主框架页面的听书控制条。
class TtsBarOverlay extends ConsumerWidget {
  /// 构造（[child] 是 Navigator）。
  const TtsBarOverlay({required this.child, super.key});

  /// 应用导航树。
  final Widget? child;

  static final ValueNotifier<int> _suppressCount = ValueNotifier<int>(0);

  /// 悬浮控件的附加底部间距：页面（如阅读页显示工具条时）把它抬高，
  /// 避免盖住页面自己的底栏；离开页面时归零。
  static final ValueNotifier<double> overlayBottomInset = ValueNotifier<double>(
    0,
  );

  /// 听书页挂载时调用：盖住控制条（可重入计数）。
  static void suppress() => _suppressCount.value++;

  /// 听书页卸载时调用。
  static void unsuppress() {
    if (_suppressCount.value > 0) _suppressCount.value--;
  }

  /// 测试用：清零计数与附加间距。
  @visibleForTesting
  static void resetForTest() {
    _suppressCount.value = 0;
    overlayBottomInset.value = 0;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tts = ref.watch(ttsPlaybackProvider);
    return Stack(
      children: [
        if (child != null) child!,
        // 控制条层：听书中、没人声明盖住、且当前栈顶不是主框架
        // （主框架自己的 GlobalTtsBar 在右下角，这里再放会叠两层）
        ValueListenableBuilder<int>(
          valueListenable: _suppressCount,
          builder: (context, suppressed, _) {
            if (suppressed > 0 || !tts.active || tts.bookId == null) {
              return const SizedBox.shrink();
            }
            final router = ref.read(routerProvider);
            return ListenableBuilder(
              listenable: router.routerDelegate,
              builder: (context, _) {
                final top = router
                    .routerDelegate
                    .currentConfiguration
                    .last
                    .matchedLocation;
                if (_kShellRoutes.contains(top)) {
                  return const SizedBox.shrink();
                }
                return ListenableBuilder(
                  listenable: overlayBottomInset,
                  builder: (context, _) => Positioned(
                    right: 16,
                    bottom:
                        MediaQuery.paddingOf(context).bottom +
                        16 +
                        overlayBottomInset.value,
                    child: _buildTtsBar(ref, tts, barKey: 'overlay-tts-bar'),
                  ),
                );
              },
            );
          },
        ),
      ],
    );
  }
}
