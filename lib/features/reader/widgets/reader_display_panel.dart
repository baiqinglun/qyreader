/// 阅读器显示舒适度浮卡（亮度 / 夜间独立亮度 / 护眼暖光）与进度条预览/撤回胶囊。
library;

import 'package:flutter/material.dart';

import '../../../app/theme/reading_theme.dart';
import '../../../core/widgets/app_switch.dart';

/// 底栏上方的显示舒适度调节浮卡（亮度 + 护眼）。
class ReaderDisplayPanel extends StatelessWidget {
  const ReaderDisplayPanel({
    required this.theme,
    required this.brightness,
    required this.eyecare,
    required this.eyecareWarmth,
    required this.onBrightnessChanged,
    required this.onBrightnessChangeEnd,
    required this.onResetBrightness,
    required this.onEyecareChanged,
    required this.onEyecareWarmthChanged,
    required this.onEyecareWarmthChangeEnd,
    this.nightImageDim = true,
    this.onNightImageDimChanged,
    super.key,
  });

  final ReadingTheme theme;
  final double brightness;
  final bool eyecare;
  final double eyecareWarmth;
  final bool nightImageDim;
  final ValueChanged<double> onBrightnessChanged;
  final ValueChanged<double> onBrightnessChangeEnd;
  final VoidCallback onResetBrightness;
  final ValueChanged<bool> onEyecareChanged;
  final ValueChanged<double> onEyecareWarmthChanged;
  final ValueChanged<double> onEyecareWarmthChangeEnd;
  final ValueChanged<bool>? onNightImageDimChanged;

  @override
  Widget build(BuildContext context) {
    final fg = theme.chromeForeground;
    final brightnessLabel = theme.isDark ? '夜间亮度' : '日间亮度';
    final percent = (brightness * 100).round();
    final isFull = percent >= 100;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Material(
        key: const ValueKey('reader-display-panel'),
        color: theme.chromeSurface,
        elevation: 8,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: fg.withValues(alpha: 0.08)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.brightness_6_outlined, size: 18, color: fg),
                  const SizedBox(width: 8),
                  Text(
                    brightnessLabel,
                    style: TextStyle(
                      color: fg,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$percent%',
                    style: TextStyle(
                      color: fg.withValues(alpha: 0.65),
                      fontSize: 12,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const Spacer(),
                  TextButton(
                    key: const ValueKey('reader-display-brightness-reset'),
                    style: TextButton.styleFrom(
                      foregroundColor: isFull
                          ? fg.withValues(alpha: 0.35)
                          : theme.accent,
                      minimumSize: const Size(0, 30),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: isFull ? null : onResetBrightness,
                    child: const Text('最亮', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              Row(
                children: [
                  Icon(
                    Icons.brightness_low_rounded,
                    size: 16,
                    color: fg.withValues(alpha: 0.5),
                  ),
                  Expanded(
                    child: Slider(
                      key: const ValueKey('reader-display-brightness-slider'),
                      value: brightness.clamp(0.0, 1.0),
                      activeColor: theme.accent,
                      inactiveColor: theme.accent.withValues(alpha: 0.19),
                      onChanged: onBrightnessChanged,
                      onChangeEnd: onBrightnessChangeEnd,
                    ),
                  ),
                  Icon(
                    Icons.brightness_high_rounded,
                    size: 16,
                    color: fg.withValues(alpha: 0.8),
                  ),
                ],
              ),
              Divider(height: 8, color: fg.withValues(alpha: 0.08)),
              Row(
                children: [
                  Icon(
                    Icons.visibility_outlined,
                    size: 18,
                    color: eyecare ? theme.accent : fg,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '护眼暖光',
                      style: TextStyle(
                        color: fg,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  AppSwitch(
                    key: const ValueKey('reader-display-eyecare-switch'),
                    value: eyecare,
                    activeColor: theme.accent,
                    onChanged: onEyecareChanged,
                  ),
                ],
              ),
              if (eyecare) ...[
                const SizedBox(height: 2),
                Row(
                  children: [
                    Text(
                      '色温',
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.65),
                        fontSize: 12,
                      ),
                    ),
                    Expanded(
                      child: Slider(
                        key: const ValueKey('reader-display-warmth-slider'),
                        value: eyecareWarmth.clamp(0.0, 1.0),
                        activeColor: const Color(0xFFD98B38),
                        inactiveColor: const Color(
                          0xFFD98B38,
                        ).withValues(alpha: 0.2),
                        onChanged: onEyecareWarmthChanged,
                        onChangeEnd: onEyecareWarmthChangeEnd,
                      ),
                    ),
                    Text(
                      '${(eyecareWarmth * 100).round()}%',
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.65),
                        fontSize: 12,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ],
              if (onNightImageDimChanged != null) ...[
                Divider(height: 8, color: fg.withValues(alpha: 0.08)),
                Row(
                  children: [
                    Icon(
                      Icons.image_outlined,
                      size: 18,
                      color: nightImageDim && theme.isDark ? theme.accent : fg,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '夜间图片压暗',
                        style: TextStyle(
                          color: fg,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    AppSwitch(
                      key: const ValueKey('reader-display-night-image-dim'),
                      value: nightImageDim,
                      activeColor: theme.accent,
                      onChanged: onNightImageDimChanged!,
                    ),
                  ],
                ),
              ],
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '也可在屏幕左边缘上下滑动调亮度；日/夜亮度分别记忆。',
                  style: TextStyle(
                    color: fg.withValues(alpha: 0.48),
                    fontSize: 11,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 拖动底栏进度条时浮出的目标章节与百分比预览胶囊。
class ReaderSeekPreviewPill extends StatelessWidget {
  const ReaderSeekPreviewPill({
    required this.theme,
    required this.title,
    required this.percentLabel,
    super.key,
  });

  final ReadingTheme theme;
  final String title;
  final String percentLabel;

  @override
  Widget build(BuildContext context) {
    final fg = theme.chromeForeground;
    return Material(
      key: const ValueKey('reader-seek-preview-pill'),
      color: theme.chromeSurface,
      elevation: 6,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 320),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: fg.withValues(alpha: 0.08)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                title.isEmpty ? '跳转预览' : title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              percentLabel,
              style: TextStyle(
                color: theme.accent,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 进度条跳转或快速切章后短暂显示的「撤回原位」胶囊。
class ReaderSeekUndoPill extends StatelessWidget {
  const ReaderSeekUndoPill({
    required this.theme,
    required this.onUndo,
    required this.onDismiss,
    super.key,
  });

  final ReadingTheme theme;
  final VoidCallback onUndo;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final fg = theme.chromeForeground;
    return Material(
      key: const ValueKey('reader-seek-undo-pill'),
      color: theme.chromeSurface,
      elevation: 6,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: fg.withValues(alpha: 0.08)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton.icon(
              key: const ValueKey('reader-seek-undo-button'),
              style: TextButton.styleFrom(
                foregroundColor: theme.accent,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: onUndo,
              icon: const Icon(Icons.undo_rounded, size: 16),
              label: const Text('撤回原位', style: TextStyle(fontSize: 12.5)),
            ),
            IconButton(
              tooltip: '关闭',
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              color: fg.withValues(alpha: 0.55),
              onPressed: onDismiss,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
  }
}
