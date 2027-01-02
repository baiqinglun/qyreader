/// 「导入网页文章」弹层：粘贴 URL → 抓取正文 → 生成 EPUB → 导入书架。
///
/// 抽取与打包是纯逻辑（`web_article.dart` / `web_article_epub.dart`），
/// 网络与上限在 `web_fetch.dart`；本文件只做输入与状态展示。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/providers.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_sheet.dart';
import 'web_article.dart';
import 'web_article_epub.dart';
import 'web_fetch.dart';

/// 弹出网页导入面板。
Future<void> showWebImportSheet(BuildContext context) {
  return showAppSheet<void>(
    context: context,
    builder: (_) => const WebImportSheet(),
  );
}

/// 网页导入面板。
class WebImportSheet extends ConsumerStatefulWidget {
  const WebImportSheet({super.key});

  @override
  ConsumerState<WebImportSheet> createState() => _WebImportSheetState();
}

class _WebImportSheetState extends ConsumerState<WebImportSheet> {
  final TextEditingController _urlController = TextEditingController();

  bool _working = false;
  String _status = '';
  String? _error;

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    if (_working) return;
    var raw = _urlController.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = '请输入网页链接');
      return;
    }
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'https://$raw';
    }
    final uri = Uri.tryParse(raw);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      setState(() => _error = '链接格式不正确');
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _working = true;
      _error = null;
      _status = '正在获取网页…';
    });
    try {
      final page = await fetchWebPage(raw);
      if (!mounted) return;
      setState(() => _status = '正在解析正文…');
      final html = decodeWebPage(page.bytes, page.contentType);
      final article = extractWebArticle(html, uri);
      if (article.textLength < 30) {
        throw const WebFetchException('parse.empty', '没有抽取到正文，换个链接试试');
      }
      setState(() => _status = '正在下载图片…');
      final images = await downloadWebImages(
        article.images.map((i) => i.url),
      );
      if (!mounted) return;
      setState(() => _status = '正在生成书籍…');
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final bytes = buildWebArticleEpub(
        article,
        bookId: 'web-$stamp',
        images: images,
      );
      final tempDir = await getTemporaryDirectory();
      final file = File('${tempDir.path}/web-import-$stamp.epub');
      await file.writeAsBytes(bytes);
      setState(() => _status = '正在导入书架…');
      final repo = await ref.read(bookRepositoryProvider.future);
      final result = await repo.importFromFile(
        file.path,
        returnExistingOnDuplicate: true,
      );
      if (!mounted) return;
      result.when(
        ok: (book) {
          messenger.showSnackBar(
            SnackBar(content: Text('已导入《${book.title}》')),
          );
          Navigator.of(context).pop();
        },
        failure: (e) {
          setState(() {
            _working = false;
            _status = '';
            _error = e.message;
          });
        },
      );
    } on WebFetchException catch (e) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _status = '';
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _status = '';
        _error = '导入失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return SheetLayout(
      maxHeightFactor: .6,
      header: const SheetHeader('导入网页文章', icon: Icons.public_outlined),
      bodyPadding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _urlController,
            enabled: !_working,
            keyboardType: TextInputType.url,
            decoration: appInputDecoration(
              context,
              labelText: '网页链接',
              hintText: '粘贴文章页面地址，如 https://…',
              errorText: _error,
            ),
            onSubmitted: (_) => unawaited(_import()),
          ),
          const SizedBox(height: 6),
          Text(
            '自动抽取正文与图片生成书籍；网页结构千差万别，部分站点可能抽取失败。',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: 0.55),
            ),
          ),
          const SizedBox(height: 12),
          if (_working)
            Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _status,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
              ],
            )
          else
            FilledButton.icon(
              key: const ValueKey('web-import-go'),
              onPressed: () => unawaited(_import()),
              icon: const Icon(Icons.download_rounded),
              label: const Text('导入'),
            ),
        ],
      ),
    );
  }
}
