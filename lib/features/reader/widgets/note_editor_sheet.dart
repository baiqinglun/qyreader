/// 笔记编辑模态：返回输入文本；取消返回 null。
library;

import '../../../core/widgets/app_input.dart';
import 'package:flutter/material.dart';

import '../../../core/widgets/app_sheet.dart';
import '../../../app/theme/reading_theme.dart';

/// 弹出笔记编辑；[initial] 为既有内容（编辑态），返回 null 表示取消。
Future<String?> showNoteEditorSheet(
  BuildContext context, {
  required ReadingTheme theme,
  String? initial,
}) {
  return showAppSheet<String>(
    context: context,
    backgroundColor: theme.chromeSurface,
    builder: (sheetContext) => _NoteEditor(theme: theme, initial: initial),
  );
}

class _NoteEditor extends StatefulWidget {
  const _NoteEditor({required this.theme, this.initial});

  final ReadingTheme theme;
  final String? initial;

  @override
  State<_NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<_NoteEditor> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return SheetLayout(
      maxHeightFactor: .8,
      header: SheetHeader(
        '笔记',
        icon: Icons.edit_note,
        foreground: theme.chromeForeground,
        accent: theme.accent,
      ),
      bodyPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          TextField(
            controller: _controller,
            autofocus: true,
            maxLines: 5,
            minLines: 2,
            style: TextStyle(color: theme.chromeForeground),
            decoration: appReadingInputDecoration(theme, hintText: '写下你的想法…'),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(
                  '取消',
                  style: TextStyle(
                    color: theme.chromeForeground.withValues(alpha: 0.7),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: theme.accent),
                onPressed: () => Navigator.of(context).pop(_controller.text),
                child: const Text('保存'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
