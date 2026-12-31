import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../data/covers/douban_cover.dart';
import '../../../domain/entities/book.dart';

Future<bool> showDoubanCoverSheet(
  BuildContext context,
  WidgetRef ref,
  Book book, {
  DoubanCoverClient? client,
}) async {
  final bytes = await showAppSheet<Uint8List>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _CoverSheet(book, client),
  );
  if (bytes == null || !context.mounted) return false;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final repo = await ref.read(bookRepositoryProvider.future);
    await repo.replaceCover(book, bytes);
    if (messenger.mounted) {
      messenger.showSnackBar(const SnackBar(content: Text('已更换封面')));
    }
    return true;
  } catch (_) {
    if (messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(content: Text('封面保存失败，请检查存储空间或重新打开书籍')),
      );
    }
    return false;
  }
}

class _CoverSheet extends StatefulWidget {
  const _CoverSheet(this.book, this.client);
  final Book book;
  final DoubanCoverClient? client;
  @override
  State<_CoverSheet> createState() => _CoverSheetState();
}

class _CoverSheetState extends State<_CoverSheet> {
  late final _client = widget.client ?? DoubanCoverClient();
  late final _query = TextEditingController(text: widget.book.title);
  late final _author = TextEditingController(text: widget.book.author);
  final _results = <(DoubanEdition, Uint8List)>[];
  bool _busy = false;
  String? _error;
  @override
  void dispose() {
    _client.close();
    _query.dispose();
    _author.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _results.clear();
      _error = null;
    });
    try {
      final editions = await _client.search(_query.text, _author.text);
      if (editions.isEmpty) {
        throw const CoverError('未找到封面，请尝试 ISBN 或豆瓣图书详情链接');
      }
      for (final edition in editions) {
        if (!mounted || ModalRoute.of(context)?.isActive != true) return;
        Uint8List jpeg;
        try {
          jpeg = await _client.download(edition);
        } on CoverError catch (e) {
          if (!e.skipEdition) rethrow;
          if (mounted) setState(() => _error = e.message);
          continue;
        }
        if (!mounted) return;
        setState(() => _results.add((edition, jpeg)));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e is CoverError ? e.message : '获取失败，请稍后重试');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _preview(DoubanEdition edition, Uint8List jpeg) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('更换封面？'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.memory(jpeg, height: 240, fit: BoxFit.contain),
            const SizedBox(height: 12),
            Text(edition.title, style: Theme.of(context).textTheme.titleMedium),
            Text(edition.info),
            const SizedBox(height: 12),
            Text('仅替换《${widget.book.title}》的封面，保留书名、作者和阅读进度。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('确认更换'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) Navigator.pop(context, jpeg);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: FractionallySizedBox(
          heightFactor: .88,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              SheetHeader(
                '从豆瓣获取封面',
                icon: Icons.image_search_outlined,
                trailing: IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                  tooltip: '关闭',
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '点击搜索后向豆瓣发送书名、ISBN 或详情链接并加载封面。作者仅用于本地排序。',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _query,
                enabled: !_busy,
                maxLength: 300,
                decoration: InputDecoration(
                  labelText: '书名、ISBN 或豆瓣图书详情链接',
                  counterText: '',
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.clear),
                    onPressed: _query.clear,
                    tooltip: '清空',
                  ),
                ),
                onSubmitted: (_) => _search(),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _author,
                enabled: !_busy,
                decoration: const InputDecoration(labelText: '作者（可选）'),
                onSubmitted: (_) => _search(),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _search,
                icon: const Icon(Icons.search),
                label: Text(_busy ? '正在获取…' : '搜索封面'),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              for (final (edition, jpeg) in _results)
                InkWell(
                  onTap: () => _preview(edition, jpeg),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        Image.memory(
                          jpeg,
                          width: 64,
                          height: 88,
                          fit: BoxFit.contain,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                edition.title,
                                style: theme.textTheme.titleMedium,
                              ),
                              Text(edition.info),
                              Text(
                                '预览封面',
                                style: TextStyle(
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right),
                      ],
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
