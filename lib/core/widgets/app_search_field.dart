import 'package:flutter/material.dart';

/// 应用内的即时筛选。清空时同时更新输入框和结果，保留当前筛选范围。
class AppSearchField extends StatelessWidget {
  const AppSearchField({
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.onSubmitted,
    this.fieldKey,
    this.clearButtonKey,
    super.key,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final Key? fieldKey;
  final Key? clearButtonKey;

  static double heightOf(BuildContext context) =>
      48 +
      (MediaQuery.textScalerOf(context).scale(15) - 15).clamp(
            0,
            double.infinity,
          ) *
          1.5;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide.none,
    );
    return SizedBox(
      height: heightOf(context),
      child: TextField(
        key: fieldKey,
        controller: controller,
        onTapOutside: (_) => FocusScope.of(context).unfocus(),
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        textInputAction: TextInputAction.search,
        style: const TextStyle(fontSize: 15, height: 1.3),
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          hintText: hint,
          hintMaxLines: 1,
          hintStyle: TextStyle(color: scheme.onSurfaceVariant),
          filled: true,
          fillColor: theme.cardColor,
          contentPadding: EdgeInsets.zero,
          prefixIcon: const Icon(Icons.search_rounded, size: 22),
          suffixIcon: controller.text.isEmpty
              ? null
              : IconButton(
                  key: clearButtonKey,
                  tooltip: '清空搜索',
                  icon: const Icon(Icons.close_rounded, size: 19),
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                ),
          border: border,
          focusedBorder: border.copyWith(
            borderSide: BorderSide(color: scheme.primary, width: 1.5),
          ),
        ),
      ),
    );
  }
}
