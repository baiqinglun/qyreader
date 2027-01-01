/// 全应用统一的确认 / 提示 / 输入对话框。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme/motion.dart';
import 'app_input.dart';

/// 统一确认（或提示）对话框。
///
/// 确认返回 true；取消或点外部返回 false。危险操作的确认按钮使用错误色，
/// 所有对话框统一走 [kSmoothSheetAnimation] 动效曲线。
Future<bool> showAppConfirmDialog({
  required BuildContext context,
  required String title,
  String? message,
  Widget? content,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
  bool destructive = false,
  bool errorTitle = false,
  IconData? icon,
  bool showCancel = true,
  bool scrollable = true,
  bool barrierDismissible = true,
  Key? confirmKey,
  Key? cancelKey,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: barrierDismissible,
    animationStyle: kSmoothSheetAnimation,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      final body =
          content ??
          (message == null
              ? null
              : Text(
                  message,
                  style: Theme.of(ctx).dialogTheme.contentTextStyle,
                ));
      return AlertDialog(
        scrollable: scrollable,
        icon: icon == null
            ? null
            : Icon(
                icon,
                size: 36,
                color: destructive ? scheme.error : scheme.primary,
              ),
        title: Text(
          title,
          style: errorTitle
              ? TextStyle(color: scheme.error, fontWeight: FontWeight.w700)
              : null,
        ),
        content: body,
        actions: [
          if (showCancel)
            TextButton(
              key: cancelKey,
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(cancelLabel),
            ),
          FilledButton(
            key: confirmKey,
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: scheme.error,
                    foregroundColor: scheme.onError,
                  )
                : null,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      );
    },
  );
  return result == true;
}

/// 只有单个确认按钮的提示对话框（如「知道了」「确定」「关闭」）。
Future<void> showAppMessageDialog({
  required BuildContext context,
  required String title,
  String? message,
  String confirmLabel = '知道了',
  bool destructive = false,
  bool scrollable = true,
  Key? confirmKey,
}) async {
  await showAppConfirmDialog(
    context: context,
    title: title,
    message: message,
    confirmLabel: confirmLabel,
    destructive: destructive,
    showCancel: false,
    scrollable: scrollable,
    confirmKey: confirmKey,
  );
}

/// 统一输入对话框；保存返回 trim 后的文本（可配置 [trimResult]），取消返回 null。
Future<String?> showAppPromptDialog({
  required BuildContext context,
  required String title,
  String? message,
  String initialValue = '',
  String? labelText,
  String? hintText,
  String? helperText,
  String? suffixText,
  String confirmLabel = '保存',
  String cancelLabel = '取消',
  int? maxLength,
  int minLines = 1,
  int maxLines = 1,
  bool obscureText = false,
  TextInputType? keyboardType,
  TextInputAction? textInputAction,
  List<TextInputFormatter>? inputFormatters,
  String? Function(String value)? validator,
  bool trimResult = true,
  bool autofocus = true,
  bool destructive = false,
  Key? fieldKey,
  Key? confirmKey,
  Key? cancelKey,
  bool barrierDismissible = true,
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: barrierDismissible,
    animationStyle: kSmoothSheetAnimation,
    builder: (_) => _AppPromptDialog(
      title: title,
      message: message,
      initialValue: initialValue,
      labelText: labelText,
      hintText: hintText,
      helperText: helperText,
      suffixText: suffixText,
      confirmLabel: confirmLabel,
      cancelLabel: cancelLabel,
      maxLength: maxLength,
      minLines: minLines,
      maxLines: maxLines,
      obscureText: obscureText,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      inputFormatters: inputFormatters,
      validator: validator,
      trimResult: trimResult,
      autofocus: autofocus,
      destructive: destructive,
      fieldKey: fieldKey,
      confirmKey: confirmKey,
      cancelKey: cancelKey,
    ),
  );
}

class _AppPromptDialog extends StatefulWidget {
  const _AppPromptDialog({
    required this.title,
    required this.message,
    required this.initialValue,
    required this.labelText,
    required this.hintText,
    required this.helperText,
    required this.suffixText,
    required this.confirmLabel,
    required this.cancelLabel,
    required this.maxLength,
    required this.minLines,
    required this.maxLines,
    required this.obscureText,
    required this.keyboardType,
    required this.textInputAction,
    required this.inputFormatters,
    required this.validator,
    required this.trimResult,
    required this.autofocus,
    required this.destructive,
    required this.fieldKey,
    required this.confirmKey,
    required this.cancelKey,
  });

  final String title;
  final String? message;
  final String initialValue;
  final String? labelText;
  final String? hintText;
  final String? helperText;
  final String? suffixText;
  final String confirmLabel;
  final String cancelLabel;
  final int? maxLength;
  final int minLines;
  final int maxLines;
  final bool obscureText;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final List<TextInputFormatter>? inputFormatters;
  final String? Function(String value)? validator;
  final bool trimResult;
  final bool autofocus;
  final bool destructive;
  final Key? fieldKey;
  final Key? confirmKey;
  final Key? cancelKey;

  @override
  State<_AppPromptDialog> createState() => _AppPromptDialogState();
}

class _AppPromptDialogState extends State<_AppPromptDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final raw = _controller.text;
    Navigator.of(context).pop(widget.trimResult ? raw.trim() : raw);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final field = Form(
      key: _formKey,
      child: TextFormField(
        key: widget.fieldKey,
        controller: _controller,
        autofocus: widget.autofocus,
        maxLength: widget.maxLength,
        minLines: widget.minLines,
        maxLines: widget.maxLines,
        obscureText: widget.obscureText,
        keyboardType: widget.keyboardType,
        textInputAction:
            widget.textInputAction ??
            (widget.maxLines == 1
                ? TextInputAction.done
                : TextInputAction.newline),
        inputFormatters: widget.inputFormatters,
        onFieldSubmitted: widget.maxLines == 1 ? (_) => _submit() : null,
        validator: widget.validator == null
            ? null
            : (value) => widget.validator!(value ?? ''),
        decoration: appInputDecoration(
          context,
          labelText: widget.labelText,
          hintText: widget.hintText,
          helperText: widget.helperText,
          suffixText: widget.suffixText,
        ),
      ),
    );
    final content = widget.message == null
        ? field
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.message!, style: theme.dialogTheme.contentTextStyle),
              const SizedBox(height: 14),
              field,
            ],
          );
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: content,
      actions: [
        TextButton(
          key: widget.cancelKey,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.cancelLabel),
        ),
        FilledButton(
          key: widget.confirmKey,
          style: widget.destructive
              ? FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                )
              : null,
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
