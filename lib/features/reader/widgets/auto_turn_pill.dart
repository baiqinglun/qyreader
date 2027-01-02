/// 阅读器自动翻页悬浮控制胶囊（播放/暂停、间隔增减、关闭）。
library;

import 'package:flutter/material.dart';

import '../../../app/theme/reading_theme.dart';

/// 自动翻页间隔上下限（秒）。
const int kMinAutoTurnSeconds = 2;
const int kMaxAutoTurnSeconds = 60;

/// 悬浮在底部的自动翻页控制胶囊。
class AutoTurnPill extends StatelessWidget {
  const AutoTurnPill({
    required this.theme,
    required this.seconds,
    required this.paused,
    required this.onTogglePause,
    required this.onChangeSeconds,
    required this.onClose,
    this.eink = false,
    super.key,
  });

  final ReadingTheme theme;
  final int seconds;
  final bool paused;
  final VoidCallback onTogglePause;
  final ValueChanged<int> onChangeSeconds;
  final VoidCallback onClose;
  final bool eink;

  @override
  Widget build(BuildContext context) {
    final bg = eink ? const Color(0xFFFFFFFF) : theme.chromeSurface;
    final fg = eink ? const Color(0xFF000000) : theme.chromeForeground;
    final accent = eink ? const Color(0xFF000000) : theme.accent;

    return Material(
      key: const ValueKey('reader-auto-turn-pill'),
      color: bg,
      elevation: eink ? 0 : 6,
      borderRadius: BorderRadius.circular(22),
      child: Container(
        padding: const EdgeInsets.fromLTRB(4, 2, 4, 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: eink ? const Color(0xFF000000) : fg.withValues(alpha: 0.12),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              key: const ValueKey('auto-turn-toggle'),
              tooltip: paused ? '继续自动翻页' : '暂停自动翻页',
              visualDensity: VisualDensity.compact,
              color: accent,
              onPressed: onTogglePause,
              icon: Icon(
                paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                size: 20,
              ),
            ),
            IconButton(
              key: const ValueKey('auto-turn-minus'),
              tooltip: '加快翻页',
              visualDensity: VisualDensity.compact,
              color: fg,
              onPressed: seconds > kMinAutoTurnSeconds
                  ? () => onChangeSeconds(seconds - 1)
                  : null,
              icon: const Icon(Icons.remove_rounded, size: 17),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Text(
                '$seconds秒',
                style: TextStyle(
                  color: fg,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('auto-turn-plus'),
              tooltip: '放慢翻页',
              visualDensity: VisualDensity.compact,
              color: fg,
              onPressed: seconds < kMaxAutoTurnSeconds
                  ? () => onChangeSeconds(seconds + 1)
                  : null,
              icon: const Icon(Icons.add_rounded, size: 17),
            ),
            IconButton(
              key: const ValueKey('auto-turn-close'),
              tooltip: '停止自动翻页',
              visualDensity: VisualDensity.compact,
              color: fg.withValues(alpha: 0.65),
              onPressed: onClose,
              icon: const Icon(Icons.close_rounded, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}
