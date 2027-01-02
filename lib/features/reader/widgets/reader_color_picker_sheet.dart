/// 自定义阅读配色面板：自由调节纸面背景色、正文文字色与强调色。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app/theme/reading_theme.dart';
import '../../../core/widgets/app_sheet.dart';

/// 自定义配色的返回值（[reset] 为 true 时清除自定义覆盖，回到预设主题色）。
class CustomReaderColors {
  const CustomReaderColors({
    this.bg,
    this.fg,
    this.accent,
    this.reset = false,
  });

  final int? bg;
  final int? fg;
  final int? accent;
  final bool reset;
}

/// 打开自定义配色底部弹层；取消返回 null。
Future<CustomReaderColors?> showReaderColorPickerSheet(
  BuildContext context, {
  required ReadingTheme baseTheme,
  required Color initialBg,
  required Color initialFg,
  required Color initialAccent,
}) {
  return showAppSheet<CustomReaderColors>(
    context: context,
    backgroundColor: baseTheme.chromeSurface,
    builder: (_) => _ReaderColorPickerSheet(
      baseTheme: baseTheme,
      initialBg: initialBg,
      initialFg: initialFg,
      initialAccent: initialAccent,
    ),
  );
}

/// 两个颜色的 WCAG 对比度比值（1..21）。
double contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final light = math.max(l1, l2);
  final dark = math.min(l1, l2);
  return (light + 0.05) / (dark + 0.05);
}

const _bgSwatches = <Color>[
  Color(0xFFFFFFFF),
  Color(0xFFF7F3EB),
  Color(0xFFF2E2C9),
  Color(0xFFE8DEC8),
  Color(0xFFC7E5C9),
  Color(0xFFD6E6F2),
  Color(0xFFF4E1E1),
  Color(0xFF2B2D30),
  Color(0xFF1F1F22),
  Color(0xFF000000),
];

const _fgSwatches = <Color>[
  Color(0xFF000000),
  Color(0xFF2B2B2B),
  Color(0xFF3E342A),
  Color(0xFF2F3D31),
  Color(0xFF2E3B47),
  Color(0xFF8C8C92),
  Color(0xFFC9C9CC),
  Color(0xFFE6E1D6),
];

const _accentSwatches = <Color>[
  Color(0xFF2E7D6B),
  Color(0xFFA1532B),
  Color(0xFF3D6E8F),
  Color(0xFF6B5B95),
  Color(0xFFC0565B),
  Color(0xFF4E7D5B),
  Color(0xFFD4913B),
  Color(0xFF000000),
];

class _ReaderColorPickerSheet extends StatefulWidget {
  const _ReaderColorPickerSheet({
    required this.baseTheme,
    required this.initialBg,
    required this.initialFg,
    required this.initialAccent,
  });

  final ReadingTheme baseTheme;
  final Color initialBg;
  final Color initialFg;
  final Color initialAccent;

  @override
  State<_ReaderColorPickerSheet> createState() =>
      _ReaderColorPickerSheetState();
}

class _ReaderColorPickerSheetState extends State<_ReaderColorPickerSheet> {
  late Color _bg = widget.initialBg;
  late Color _fg = widget.initialFg;
  late Color _accent = widget.initialAccent;
  int _channel = 0; // 0=背景 1=文字 2=强调

  Color get _current => switch (_channel) {
    0 => _bg,
    1 => _fg,
    _ => _accent,
  };

  set _current(Color c) {
    setState(() {
      switch (_channel) {
        case 0:
          _bg = c;
        case 1:
          _fg = c;
        default:
          _accent = c;
      }
    });
  }

  List<Color> get _swatches => switch (_channel) {
    0 => _bgSwatches,
    1 => _fgSwatches,
    _ => _accentSwatches,
  };

  String _hex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).toUpperCase().padLeft(6, '0')}';

  @override
  Widget build(BuildContext context) {
    final fg = widget.baseTheme.chromeForeground;
    final ratio = contrastRatio(_bg, _fg);
    final readable = ratio >= 4.5;

    return SheetLayout(
      maxHeightFactor: .84,
      header: SheetHeader(
        '自定义配色',
        icon: Icons.palette_outlined,
        foreground: fg,
        accent: widget.baseTheme.accent,
        trailing: TextButton(
          key: const ValueKey('custom-color-reset'),
          style: TextButton.styleFrom(
            foregroundColor: fg.withValues(alpha: 0.72),
          ),
          onPressed: () => Navigator.of(
            context,
          ).pop(const CustomReaderColors(reset: true)),
          child: const Text('恢复默认'),
        ),
      ),
      bodyPadding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 实时预览卡
          Container(
            key: const ValueKey('custom-color-preview'),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: _bg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: fg.withValues(alpha: 0.14)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '预览 · 第一章',
                      style: TextStyle(
                        color: _accent,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: (readable ? Colors.green : Colors.orange)
                            .withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '对比度 ${ratio.toStringAsFixed(1)}:1'
                        '${readable ? '' : '（偏低）'}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: readable
                              ? const Color(0xFF2E7D32)
                              : const Color(0xFFC65D00),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '山间清晨的风吹过书页，文字在柔和的纸面上自然舒展。',
                  style: TextStyle(color: _fg, fontSize: 15, height: 1.6),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          // 通道切换：背景 / 文字 / 强调
          Row(
            children: [
              for (final (idx, label, color) in [
                (0, '背景', _bg),
                (1, '文字', _fg),
                (2, '强调', _accent),
              ])
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(right: idx < 2 ? 8 : 0),
                    child: InkWell(
                      key: ValueKey('custom-color-tab-$idx'),
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => setState(() => _channel = idx),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          color: _channel == idx
                              ? widget.baseTheme.accent.withValues(alpha: 0.14)
                              : fg.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _channel == idx
                                ? widget.baseTheme.accent
                                : Colors.transparent,
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 14,
                              height: 14,
                              decoration: BoxDecoration(
                                color: color,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: fg.withValues(alpha: 0.35),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              label,
                              style: TextStyle(
                                color: fg,
                                fontSize: 12.5,
                                fontWeight: _channel == idx
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          // 快捷色板
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final swatch in _swatches)
                GestureDetector(
                  onTap: () => _current = swatch,
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: swatch,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _current.toARGB32() == swatch.toARGB32()
                            ? widget.baseTheme.accent
                            : fg.withValues(alpha: 0.25),
                        width: _current.toARGB32() == swatch.toARGB32()
                            ? 2.5
                            : 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          // RGB 滑杆微调
          _RgbRow(
            label: 'R',
            value: (_current.r * 255).round(),
            color: const Color(0xFFD9534F),
            fg: fg,
            onChanged: (v) => _current = Color.fromARGB(
              255,
              v,
              (_current.g * 255).round(),
              (_current.b * 255).round(),
            ),
          ),
          _RgbRow(
            label: 'G',
            value: (_current.g * 255).round(),
            color: const Color(0xFF4C9A2A),
            fg: fg,
            onChanged: (v) => _current = Color.fromARGB(
              255,
              (_current.r * 255).round(),
              v,
              (_current.b * 255).round(),
            ),
          ),
          _RgbRow(
            label: 'B',
            value: (_current.b * 255).round(),
            color: const Color(0xFF2F6FD0),
            fg: fg,
            onChanged: (v) => _current = Color.fromARGB(
              255,
              (_current.r * 255).round(),
              (_current.g * 255).round(),
              v,
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              _hex(_current),
              style: TextStyle(
                color: fg.withValues(alpha: 0.6),
                fontSize: 12,
                fontFamily: 'monospace',
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('custom-color-apply'),
                  style: FilledButton.styleFrom(
                    backgroundColor: widget.baseTheme.accent,
                  ),
                  onPressed: () => Navigator.of(context).pop(
                    CustomReaderColors(
                      bg: _bg.toARGB32(),
                      fg: _fg.toARGB32(),
                      accent: _accent.toARGB32(),
                    ),
                  ),
                  child: const Text('应用'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RgbRow extends StatelessWidget {
  const _RgbRow({
    required this.label,
    required this.value,
    required this.color,
    required this.fg,
    required this.onChanged,
  });

  final String label;
  final int value;
  final Color color;
  final Color fg;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 18,
          child: Text(
            label,
            style: TextStyle(
              color: fg,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(trackHeight: 3),
            child: Slider(
              min: 0,
              max: 255,
              value: value.toDouble().clamp(0, 255),
              activeColor: color,
              inactiveColor: color.withValues(alpha: 0.2),
              onChanged: (v) => onChanged(v.round()),
            ),
          ),
        ),
        SizedBox(
          width: 30,
          child: Text(
            '$value',
            textAlign: TextAlign.right,
            style: TextStyle(
              color: fg.withValues(alpha: 0.7),
              fontSize: 12,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
