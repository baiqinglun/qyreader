/// OPDS 书源浏览页：目录导航 + 搜索 + 分页加载 + 书籍详情与下载加入书架。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../app/router.dart';
import '../../app/theme/layout.dart';
import '../../core/widgets/app_progress.dart';
import '../../core/widgets/app_search_field.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/book_cover_fallback.dart';
import '../../core/widgets/empty_state.dart';
import '../shelf/import_history.dart';
import 'opds_client.dart';
import 'opds_models.dart';
import 'opds_store.dart';

/// 浏览一个 OPDS 服务源（支持多级目录栈返回、搜索、分页与下载）。
class OpdsBrowserPage extends ConsumerStatefulWidget {
  const OpdsBrowserPage({required this.server, super.key});

  final OpdsServer server;

  @override
  ConsumerState<OpdsBrowserPage> createState() => _OpdsBrowserPageState();
}

class _OpdsBrowserPageState extends ConsumerState<OpdsBrowserPage> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  /// 内存级封面字节缓存（避免滚动时重复请求）。
  final Map<String, Future<Uint8List?>> _coverCache = {};

  /// 导航历史栈：栈顶是当前正在浏览的页面。
  final List<_FeedHistoryEntry> _history = [];

  OpdsClient? _client;
  OpdsFeed? _feed;
  List<OpdsEntry> _entries = const [];
  String? _nextUrl;
  String? _searchTemplate;
  String _activeQuery = '';
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    unawaited(_initAndLoad());
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _searchCtrl.dispose();
    _client?.close(force: true);
    super.dispose();
  }

  Future<void> _initAndLoad() async {
    final password = widget.server.hasPassword
        ? await ref.read(opdsStoreProvider).readPassword(widget.server.id)
        : null;
    if (!mounted) return;
    _client = OpdsClient(
      baseUrl: widget.server.url,
      username: widget.server.username,
      password: password,
    );
    await _loadFeed(widget.server.url, pushHistory: true);
  }

  void _onScroll() {
    if (_loading || _loadingMore || _nextUrl == null) return;
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (pos.pixels >= pos.maxScrollExtent - 320) {
      unawaited(_loadMore());
    }
  }

  Future<void> _loadFeed(
    String url, {
    bool pushHistory = false,
    String query = '',
  }) async {
    final client = _client;
    if (client == null) return;

    setState(() {
      _loading = true;
      _error = null;
      _activeQuery = query;
    });

    try {
      final feed = await client.fetchFeed(url);
      // 解析 OpenSearch 模板（异步，不阻塞主列表显示失败）
      String? resolvedTemplate = _searchTemplate;
      if (feed.hasSearch) {
        final nextTpl = await client.resolveSearchTemplate(feed);
        if (nextTpl != null && nextTpl.isNotEmpty) {
          resolvedTemplate = nextTpl;
        }
      }
      if (!mounted) return;

      setState(() {
        _feed = feed;
        _entries = List<OpdsEntry>.from(feed.entries);
        _nextUrl = feed.nextUrl;
        _searchTemplate = resolvedTemplate;
        _loading = false;
        _error = null;
        if (pushHistory) {
          _history.add(
            _FeedHistoryEntry(
              url: url,
              title: feed.title,
              query: query,
            ),
          );
        }
      });
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(0);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is OpdsException ? e.message : '加载失败：$e';
      });
    }
  }

  Future<void> _loadMore() async {
    final client = _client;
    final nextUrl = _nextUrl;
    if (client == null || nextUrl == null || _loadingMore) return;

    setState(() => _loadingMore = true);
    try {
      final page = await client.fetchFeed(nextUrl);
      if (!mounted) return;
      setState(() {
        final seen = {for (final e in _entries) '${e.id}|${e.navigationUrl}|${e.title}'};
        final merged = List<OpdsEntry>.from(_entries);
        for (final entry in page.entries) {
          final key = '${entry.id}|${entry.navigationUrl}|${entry.title}';
          if (seen.add(key)) merged.add(entry);
        }
        _entries = merged;
        _nextUrl = page.nextUrl == nextUrl ? null : page.nextUrl;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e is OpdsException ? e.message : '加载下一页失败：$e'),
        ),
      );
    }
  }

  Future<void> _submitSearch(String rawQuery) async {
    final q = rawQuery.trim();
    if (q.isEmpty) {
      await _clearSearch();
      return;
    }
    final client = _client;
    final tpl = _searchTemplate;
    if (client == null || tpl == null || tpl.isEmpty) return;

    setState(() {
      _loading = true;
      _error = null;
      _activeQuery = q;
    });

    try {
      final feed = await client.search(tpl, q);
      if (!mounted) return;
      setState(() {
        _feed = feed;
        _entries = List<OpdsEntry>.from(feed.entries);
        _nextUrl = feed.nextUrl;
        _loading = false;
        _error = null;
      });
      if (_scrollCtrl.hasClients) _scrollCtrl.jumpTo(0);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is OpdsException ? e.message : '搜索失败：$e';
      });
    }
  }

  Future<void> _clearSearch() async {
    _searchCtrl.clear();
    if (_activeQuery.isEmpty) return;
    final current = _history.isNotEmpty ? _history.last : null;
    await _loadFeed(current?.url ?? widget.server.url, query: '');
  }

  void _navigateBackInFeed() {
    if (_activeQuery.isNotEmpty) {
      unawaited(_clearSearch());
      return;
    }
    if (_history.length > 1) {
      _history.removeLast();
      final prev = _history.last;
      unawaited(_loadFeed(prev.url, query: prev.query));
      return;
    }
    Navigator.of(context).maybePop();
  }

  void _refresh() {
    if (_activeQuery.isNotEmpty && _searchTemplate != null) {
      unawaited(_submitSearch(_activeQuery));
      return;
    }
    final url = _history.isNotEmpty ? _history.last.url : widget.server.url;
    unawaited(_loadFeed(url));
  }

  Future<Uint8List?> _getCoverBytes(String url) {
    return _coverCache.putIfAbsent(url, () async {
      final client = _client;
      if (client == null) return null;
      final data = await client.fetchImageBytes(url);
      if (data == null) return null;
      return Uint8List.fromList(data);
    });
  }

  void _openBookSheet(OpdsEntry entry) {
    final client = _client;
    if (client == null) return;
    unawaited(
      showAppSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _OpdsBookSheet(
          entry: entry,
          client: client,
          coverLoader: _getCoverBytes,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = _activeQuery.isNotEmpty
        ? '搜索：$_activeQuery'
        : (_feed?.title ?? widget.server.name);
    final canGoBackInFeed = _activeQuery.isNotEmpty || _history.length > 1;
    final hasSearch = _searchTemplate != null && _searchTemplate!.isNotEmpty;

    return PopScope(
      canPop: !canGoBackInFeed,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _navigateBackInFeed();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: '返回',
            icon: const Icon(Icons.arrow_back),
            onPressed: _navigateBackInFeed,
          ),
          title: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            IconButton(
              tooltip: '刷新',
              icon: const Icon(Icons.refresh),
              onPressed: _loading ? null : _refresh,
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kContentMaxWidth),
            child: Column(
              children: [
                if (hasSearch)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: AppSearchField(
                      fieldKey: const ValueKey('opds-search'),
                      controller: _searchCtrl,
                      hint: '搜索书名或作者（回车搜索）',
                      onChanged: (v) {
                        if (v.trim().isEmpty && _activeQuery.isNotEmpty) {
                          unawaited(_clearSearch());
                        }
                      },
                      onSubmitted: (v) => unawaited(_submitSearch(v)),
                    ),
                  ),
                Expanded(child: _buildBody(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return EmptyState(
        icon: Icons.cloud_off_outlined,
        title: '无法加载书源目录',
        message: _error!,
        actionLabel: '重试',
        onAction: _refresh,
      );
    }
    if (_entries.isEmpty) {
      return EmptyState(
        icon: _activeQuery.isNotEmpty
            ? Icons.search_off_outlined
            : Icons.inbox_outlined,
        title: _activeQuery.isNotEmpty ? '没有找到相关书籍' : '当前目录为空',
        message: _activeQuery.isNotEmpty ? '换个关键词试试' : '可以返回上一级或刷新重试',
        actionLabel: _activeQuery.isNotEmpty ? '清除搜索' : '刷新',
        onAction: _activeQuery.isNotEmpty
            ? () => unawaited(_clearSearch())
            : _refresh,
      );
    }

    final navs = _entries.where((e) => e.isNavigation).toList();
    final books = _entries.where((e) => e.isBook).toList();

    return RefreshIndicator(
      onRefresh: () async => _refresh(),
      child: ListView(
        controller: _scrollCtrl,
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
        children: [
          if (navs.isNotEmpty) ...[
            if (books.isNotEmpty)
              _SectionLabel(label: '目录 (${navs.length})'),
            for (final entry in navs)
              _OpdsNavTile(
                entry: entry,
                onTap: () => unawaited(
                  _loadFeed(entry.navigationUrl!, pushHistory: true),
                ),
              ),
          ],
          if (books.isNotEmpty) ...[
            if (navs.isNotEmpty) ...[
              const SizedBox(height: 12),
              _SectionLabel(label: '书籍 (${books.length})'),
            ],
            for (final entry in books)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _OpdsBookTile(
                  entry: entry,
                  coverLoader: _getCoverBytes,
                  onTap: () => _openBookSheet(entry),
                ),
              ),
          ],
          if (_nextUrl != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: _loadingMore
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : OutlinedButton.icon(
                        onPressed: () => unawaited(_loadMore()),
                        icon: const Icon(Icons.expand_more),
                        label: const Text('加载更多'),
                      ),
              ),
            ),
        ],
      ),
    );
  }
}

class _FeedHistoryEntry {
  const _FeedHistoryEntry({
    required this.url,
    required this.title,
    this.query = '',
  });

  final String url;
  final String title;
  final String query;
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _OpdsNavTile extends StatelessWidget {
  const _OpdsNavTile({required this.entry, required this.onTap});

  final OpdsEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        leading: Icon(Icons.folder_outlined, color: scheme.primary),
        title: Text(
          entry.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: entry.summary == null
            ? null
            : Text(
                entry.summary!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
        trailing: Icon(
          Icons.chevron_right,
          color: scheme.onSurfaceVariant,
        ),
        onTap: onTap,
      ),
    );
  }
}

class _OpdsBookTile extends StatelessWidget {
  const _OpdsBookTile({
    required this.entry,
    required this.coverLoader,
    required this.onTap,
  });

  final OpdsEntry entry;
  final Future<Uint8List?> Function(String url) coverLoader;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final formats = <String>{
      for (final l in entry.sortedAcquisitionLinks)
        if (l.inferredFormat != null) l.inferredFormat!,
    }.toList();

    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _OpdsCoverThumb(
                title: entry.title,
                url: entry.displayCoverUrl,
                coverLoader: coverLoader,
                width: 58,
                height: 82,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                    if (entry.authorText.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        entry.authorText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (entry.summary != null && entry.summary!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        entry.summary!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                          height: 1.35,
                        ),
                      ),
                    ],
                    if (formats.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final fmt in formats.take(4))
                            _FormatChip(label: fmt),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FormatChip extends StatelessWidget {
  const _FormatChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: scheme.primary,
          ),
        ),
      ),
    );
  }
}

class _OpdsCoverThumb extends StatelessWidget {
  const _OpdsCoverThumb({
    required this.title,
    required this.url,
    required this.coverLoader,
    required this.width,
    required this.height,
  });

  final String title;
  final String? url;
  final Future<Uint8List?> Function(String url) coverLoader;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final fallback = SizedBox(
      width: width,
      height: height,
      child: BookCoverFallback(title),
    );

    final coverUrl = url;
    if (coverUrl == null || coverUrl.isEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: fallback,
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: width,
        height: height,
        child: FutureBuilder<Uint8List?>(
          future: coverLoader(coverUrl),
          builder: (context, snapshot) {
            final bytes = snapshot.data;
            if (bytes == null || bytes.isEmpty) return fallback;
            return Image.memory(
              bytes,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => fallback,
            );
          },
        ),
      ),
    );
  }
}

/// 书籍详情与下载面板。
class _OpdsBookSheet extends ConsumerStatefulWidget {
  const _OpdsBookSheet({
    required this.entry,
    required this.client,
    required this.coverLoader,
  });

  final OpdsEntry entry;
  final OpdsClient client;
  final Future<Uint8List?> Function(String url) coverLoader;

  @override
  ConsumerState<_OpdsBookSheet> createState() => _OpdsBookSheetState();
}

class _OpdsBookSheetState extends ConsumerState<_OpdsBookSheet> {
  late final List<OpdsLink> _links;
  int _selectedIndex = 0;
  bool _downloading = false;
  int _received = 0;
  int _total = -1;
  String? _statusText;
  String? _errorText;
  String? _importedBookId;

  @override
  void initState() {
    super.initState();
    final supported = widget.entry.supportedAcquisitionLinks;
    _links = supported.isNotEmpty ? supported : widget.entry.sortedAcquisitionLinks;
  }

  Future<void> _downloadAndImport() async {
    if (_links.isEmpty || _downloading) return;
    final link = _links[_selectedIndex];
    setState(() {
      _downloading = true;
      _received = 0;
      _total = -1;
      _statusText = '正在下载…';
      _errorText = null;
    });

    String? tempPath;
    try {
      tempPath = await widget.client.downloadBook(
        entry: widget.entry,
        link: link,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _received = received;
            _total = total;
          });
        },
      );
      if (!mounted) return;
      setState(() => _statusText = '正在导入书架…');

      final repo = await ref.read(bookRepositoryProvider.future);
      final result = await repo.importFromFile(
        tempPath,
        returnExistingOnDuplicate: true,
      );

      if (!mounted) return;
      await result.when(
        ok: (book) async {
          await ref.read(importHistoryControllerProvider.notifier).addAll([
            ImportRecord(
              fileName: '${widget.entry.title}${link.extension ?? ''}',
              title: book.title,
              status: ImportRecordStatus.success,
              message: '从 OPDS 下载并加入书架',
              at: DateTime.now().millisecondsSinceEpoch,
            ),
          ]);
          if (!mounted) return;
          setState(() {
            _downloading = false;
            _importedBookId = book.id;
            _statusText = '已加入书架：《${book.title}》';
          });
        },
        failure: (err) async {
          await ref.read(importHistoryControllerProvider.notifier).addAll([
            ImportRecord(
              fileName: '${widget.entry.title}${link.extension ?? ''}',
              title: widget.entry.title,
              status: err.code == 'import.duplicate'
                  ? ImportRecordStatus.duplicate
                  : ImportRecordStatus.failure,
              message: err.message,
              at: DateTime.now().millisecondsSinceEpoch,
            ),
          ]);
          if (!mounted) return;
          setState(() {
            _downloading = false;
            _errorText = err.message;
            _statusText = null;
          });
        },
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _errorText = e is OpdsException ? e.message : '下载失败：$e';
        _statusText = null;
      });
    } finally {
      if (tempPath != null) {
        try {
          final file = File(tempPath);
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final entry = widget.entry;
    final hasSupported = entry.supportedAcquisitionLinks.isNotEmpty;
    final progress = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : null;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SheetHeader(
                '书籍详情',
                icon: Icons.menu_book_outlined,
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _OpdsCoverThumb(
                    title: entry.title,
                    url: entry.detailCoverUrl,
                    coverLoader: widget.coverLoader,
                    width: 84,
                    height: 118,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.title,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            height: 1.3,
                          ),
                        ),
                        if (entry.authorText.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            entry.authorText,
                            style: TextStyle(
                              fontSize: 14,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if (entry.publisher != null &&
                            entry.publisher!.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            entry.publisher!,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if (entry.categories.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              for (final cat in entry.categories.take(4))
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: scheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      cat,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              if (entry.summary != null && entry.summary!.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  entry.summary!,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.55,
                    color: scheme.onSurface.withValues(alpha: 0.9),
                  ),
                ),
              ],
              if (_links.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  '选择下载格式',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var i = 0; i < _links.length; i++)
                      ChoiceChip(
                        label: Text(
                          _links[i].inferredFormat ??
                              _links[i].title ??
                              '格式 ${i + 1}',
                        ),
                        selected: _selectedIndex == i,
                        onSelected: _downloading
                            ? null
                            : (_) => setState(() => _selectedIndex = i),
                      ),
                  ],
                ),
                if (!hasSupported)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      '提示：当前书源提供的格式可能暂不支持直接阅读，QYReader 支持 EPUB / AZW3 / MOBI / TXT / Markdown。',
                      style: TextStyle(fontSize: 12, color: scheme.error),
                    ),
                  ),
              ],
              if (_downloading) ...[
                const SizedBox(height: 16),
                AppProgressBar(value: progress),
                const SizedBox(height: 6),
                Text(
                  _total > 0
                      ? '${_statusText ?? '下载中…'} ${_formatBytes(_received)} / ${_formatBytes(_total)}'
                      : '${_statusText ?? '下载中…'} ${_formatBytes(_received)}',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (_errorText != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorText!,
                  style: TextStyle(fontSize: 13, color: scheme.error),
                ),
              ],
              if (_statusText != null && !_downloading) ...[
                const SizedBox(height: 12),
                Text(
                  _statusText!,
                  style: TextStyle(fontSize: 13, color: scheme.primary),
                ),
              ],
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: _importedBookId != null
                    ? FilledButton.icon(
                        onPressed: () {
                          final id = _importedBookId!;
                          Navigator.of(context).pop();
                          context.push(readerPath(id));
                        },
                        icon: const Icon(Icons.menu_book),
                        label: const Text('立即阅读'),
                      )
                    : FilledButton.icon(
                        onPressed: (_links.isEmpty || _downloading)
                            ? null
                            : () => unawaited(_downloadAndImport()),
                        icon: const Icon(Icons.download_rounded),
                        label: Text(
                          _downloading ? '处理中…' : '下载并加入书架',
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
