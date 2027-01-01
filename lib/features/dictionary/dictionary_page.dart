/// 离线词典管理页：导入 JSON / TSV / CSV 词典文件、查看来源与删除。
library;

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/widgets/app_dialog.dart';
import 'offline_dictionary.dart';

/// 从文件选择器导入词典；返回导入的总词条数（取消返回 null）。
Future<int?> pickAndImportDictionary(
  BuildContext context,
  WidgetRef ref,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final picked = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['json', 'tsv', 'csv', 'txt'],
    allowMultiple: true,
    withData: false,
  );
  if (picked == null || picked.files.isEmpty) return null;
  final controller = ref.read(offlineDictionaryProvider.notifier);
  var total = 0;
  var failed = 0;
  String? lastError;
  for (final file in picked.files) {
    final path = file.path;
    if (path == null || path.isEmpty) {
      failed++;
      continue;
    }
    try {
      total += await controller.importFromFile(path);
    } on DictionaryImportException catch (e) {
      failed++;
      lastError = e.message;
    } catch (e) {
      failed++;
      lastError = '$e';
    }
  }
  if (!context.mounted) return total;
  final text = failed == 0
      ? '已导入 $total 条词条'
      : (total > 0
            ? '已导入 $total 条，$failed 个文件失败${lastError == null ? '' : '：$lastError'}'
            : '导入失败${lastError == null ? '' : '：$lastError'}');
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
  return total;
}

/// 离线词典管理页。
class DictionaryPage extends ConsumerStatefulWidget {
  const DictionaryPage({super.key});

  @override
  ConsumerState<DictionaryPage> createState() => _DictionaryPageState();
}

class _DictionaryPageState extends ConsumerState<DictionaryPage> {
  bool _importing = false;

  Future<void> _import() async {
    if (_importing) return;
    setState(() => _importing = true);
    try {
      await pickAndImportDictionary(context, ref);
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _remove(String source) async {
    final state = ref.read(offlineDictionaryProvider);
    final count = state.entries.where((entry) => entry.source == source).length;
    final ok = await showAppConfirmDialog(
      context: context,
      title: '删除词典',
      message: '删除「$source」及其 $count 条词条？',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await ref.read(offlineDictionaryProvider.notifier).removeSource(source);
  }

  Future<void> _clearAll() async {
    final state = ref.read(offlineDictionaryProvider);
    final ok = await showAppConfirmDialog(
      context: context,
      title: '清空离线词典',
      message: '将删除 ${state.entries.length} 条已导入词条，确定清空吗？',
      confirmLabel: '清空',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await ref.read(offlineDictionaryProvider.notifier).clearAll();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = ref.watch(offlineDictionaryProvider);
    final sources = state.sources;
    return Scaffold(
      appBar: AppBar(
        title: const Text('离线词典'),
        actions: [
          if (sources.isNotEmpty)
            PopupMenuButton<String>(
              tooltip: '更多',
              onSelected: (value) {
                if (value == 'clear') unawaited(_clearAll());
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'clear', child: Text('清空全部词典')),
              ],
            ),
          IconButton(
            key: const ValueKey('dictionary-import'),
            tooltip: '导入词典',
            onPressed: _importing ? null : _import,
            icon: _importing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.file_open_outlined),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Card(
            elevation: 0,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.menu_book_outlined, color: scheme.primary),
                      const SizedBox(width: 8),
                      Text(
                        '离线查词',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '在阅读页选中文字后点「查词」，会从本机导入的词典中查询；不联网，也不会上传词条。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '支持 JSON / TSV / CSV：\n'
                    '• JSON：{"词": "释义"} 或 [{"word":"词","pinyin":"拼音","explanation":"释义"}]\n'
                    '• TSV / CSV：每行 词[Tab/逗号]拼音[Tab/逗号]释义\n'
                    '• 兼容新华字典 word.json / ci.json',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (!state.loaded)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (sources.isEmpty)
            Card(
              elevation: 0,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Icon(
                      Icons.auto_stories_outlined,
                      size: 40,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                    const SizedBox(height: 12),
                    Text('还没有导入离线词典', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 6),
                    Text(
                      '导入一份本地词典文件后，即可在阅读页长按选字查词。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      key: const ValueKey('dictionary-empty-import'),
                      onPressed: _importing ? null : _import,
                      icon: const Icon(Icons.file_open_outlined),
                      label: const Text('导入词典文件'),
                    ),
                  ],
                ),
              ),
            )
          else
            for (final source in sources)
              Card(
                elevation: 0,
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  key: ValueKey('dictionary-source-$source'),
                  leading: const Icon(Icons.menu_book_outlined),
                  title: Text(
                    source,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${state.entries.where((e) => e.source == source).length} 条词条',
                  ),
                  trailing: IconButton(
                    tooltip: '删除词典',
                    onPressed: () => unawaited(_remove(source)),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}
