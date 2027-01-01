/// 弹窗 / 底部面板 / 阅读器主题共用的输入框装饰。
///
/// 统一为浅填充底 + 圆角 14 + 无边框，聚焦时用主题色 1.5px 描边，
/// 错误时用错误色描边。
library;

import 'package:flutter/material.dart';

import '../../app/theme/reading_theme.dart';

/// 应用主题下的统一输入框装饰。
InputDecoration appInputDecoration(
  BuildContext context, {
  String? labelText,
  String? hintText,
  String? helperText,
  String? suffixText,
  Widget? prefixIcon,
  Widget? suffixIcon,
  String? errorText,
  EdgeInsetsGeometry? contentPadding,
  bool isDense = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  final baseBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(14),
    borderSide: BorderSide.none,
  );
  return InputDecoration(
    labelText: labelText,
    hintText: hintText,
    helperText: helperText,
    suffixText: suffixText,
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    errorText: errorText,
    filled: true,
    fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
    contentPadding:
        contentPadding ??
        const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    isDense: isDense,
    border: baseBorder,
    enabledBorder: baseBorder,
    disabledBorder: baseBorder,
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: scheme.primary, width: 1.5),
    ),
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: scheme.error),
    ),
    focusedErrorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: scheme.error, width: 1.5),
    ),
  );
}

/// 阅读器纸面主题下的统一输入框装饰（跟随 [ReadingTheme] 前景 / 强调色）。
InputDecoration appReadingInputDecoration(
  ReadingTheme theme, {
  String? labelText,
  String? hintText,
  String? helperText,
  Widget? prefixIcon,
  Widget? suffixIcon,
  String? errorText,
  EdgeInsetsGeometry? contentPadding,
  bool isDense = false,
}) {
  final fg = theme.chromeForeground;
  final baseBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(14),
    borderSide: BorderSide.none,
  );
  const errorColor = Color(0xFFD05A4E);
  return InputDecoration(
    labelText: labelText,
    hintText: hintText,
    helperText: helperText,
    errorText: errorText,
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    hintStyle: TextStyle(color: fg.withValues(alpha: 0.4), fontSize: 13.5),
    filled: true,
    fillColor: fg.withValues(alpha: 0.05),
    contentPadding:
        contentPadding ??
        const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    isDense: isDense,
    border: baseBorder,
    enabledBorder: baseBorder,
    disabledBorder: baseBorder,
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: theme.accent, width: 1.5),
    ),
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: errorColor),
    ),
    focusedErrorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: errorColor, width: 1.5),
    ),
  );
}
