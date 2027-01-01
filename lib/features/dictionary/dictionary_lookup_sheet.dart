/// 阅读选区离线查词面板。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme/reading_theme.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_sheet.dart';
import 'dictionary_page.dart';
import 'offline_dictionary.dart';

/// 打开离线查词面板；[query] 通常是选区文本。
Future<void> showDictionaryLookupSheet(
  BuildContext context, {
  required String query,
  ReadingTheme? theme,
}) {
  return showAppSheet<void>(
    context: context,
    backgroundColor: theme?.chromeSurface,
    builder: (_) => DictionaryLookupSheet(query: query, theme: theme),
  );
}

/// 离线查词面板。
class DictionaryLookupSheet extends ConsumerStatefulWidget {
  const DictionaryLookupSheet({required this.query, this.theme, super.key});

  final String query;
  final ReadingTheme? theme;

  @override
  ConsumerState<DictionaryLookupSheet> createState() =>
      _DictionaryLookupSheetState();
}

class _DictionaryLookupSheetState extends ConsumerState<DictionaryLookupSheet> {
  late final TextEditingController _controller;
  List<DictionaryEntry> _results = const [];
  bool _loading = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.query.trim());
    unawaited(_search(_controller.text));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search(String raw) async {
    final generation = ++_generation;
    final query = raw.trim();
    setState(() {
      _loading = true;
      _results = const [];
    });
    final results = query.isEmpty
        ? const <DictionaryEntry>[]
        : await ref.read(offlineDictionaryProvider.notifier).lookup(query);
    if (!mounted || generation != _generation) return;
    setState(() {
      _loading = false;
      _results = results;
    });
  }

  Future<void> _import() async {
    final added = await pickAndImportDictionary(context, ref);
    if (!mounted) return;
    if (added != null) await _search(_controller.text);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(offlineDictionaryProvider);
    final theme = widget.theme ?? ReadingTheme.paper;
    final fg = theme.chromeForeground;
    final accent = theme.accent;
    return SheetLayout(
      maxHeightFactor: .78,
      header: SheetHeader(
        '离线查词',
        icon: Icons.menu_book_outlined,
        foreground: fg,
        accent: accent,
      ),
      bodyPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('dictionary-query-field'),
            controller: _controller,
            autofocus: false,
            textInputAction: TextInputAction.search,
            style: TextStyle(color: fg, fontSize: 14),
            onChanged: (value) => unawaited(_search(value)),
            onSubmitted: (value) => unawaited(_search(value)),
            decoration: appReadingInputDecoration(
              theme,
              hintText: '输入要查询的词',
              prefixIcon: Icon(Icons.search_rounded, color: fg, size: 20),
            ).copyWith(suffixIcon: null),
          ),
          const SizedBox(height: 12),
          if (!state.loaded || _loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (state.sources.isEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: fg.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                children: [
                  Text(
                    '还没有导入离线词典',
                    style: TextStyle(
                      color: fg,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '导入本地 JSON / TSV / CSV 词典后即可离线查词。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: fg.withValues(alpha: 0.65),
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    key: const ValueKey('dictionary-sheet-import'),
                    onPressed: _import,
                    icon: const Icon(Icons.file_open_outlined),
                    label: const Text('导入词典文件'),
                  ),
                ],
              ),
            )
          else if (_results.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text(
                  '没有查到「${_controller.text.trim()}」',
                  style: TextStyle(
                    color: fg.withValues(alpha: 0.65),
                    fontSize: 13,
                  ),
                ),
              ),
            )
          else
            for (final entry in _results)
              Container(
                key: ValueKey('dictionary-result-${entry.word}'),
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: BoxDecoration(
                  color: fg.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          entry.word,
                          style: TextStyle(
                            color: fg,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (entry.pinyin.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              entry.pinyin,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: accent, fontSize: 12),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    SelectableText(
                      entry.definition,
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.88),
                        fontSize: 13.5,
                        height: 1.5,
                      ),
                    ),
                    if (entry.source.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        entry.source,
                        style: TextStyle(
                          color: fg.withValues(alpha: 0.45),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
