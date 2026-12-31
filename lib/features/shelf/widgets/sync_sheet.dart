/// 同步面板：空间信息 / 待上传数 / 上次同步时间 / 立即同步。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_progress.dart';
import '../../../app/providers.dart';
import '../../../domain/sync/sync_status.dart';
import '../../reader/fonts/reader_fonts.dart';
import '../../reader/reader_themes.dart';
import '../../reader/tts/audio_library.dart';
import 'sync_backend_settings.dart';

/// 弹出同步面板。
Future<void> showSyncSheet(BuildContext context) {
  return showAppSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => const _SyncSheet(),
  );
}

/// 同步完成后给用户看的一句话总结（书架快捷同步与同步面板共用）。
String syncResultSummary(SyncResult result) {
  if (!result.ok) return '同步失败：${result.error}';
  final parts = <String>[];
  if (result.pushed > 0) parts.add('上传 ${result.pushed} 条改动');
  if (result.failed > 0) parts.add('${result.failed} 项失败待重试');
  if (result.applied > 0) parts.add('合并 ${result.applied} 处云端改动');
  if (result.backedUpFiles > 0) {
    parts.add(
      '补齐 ${result.backedUpFiles} 个本地文件'
      '（${(result.backedUpBytes / 1024).toStringAsFixed(0)} KB）',
    );
  }
  if (result.fontsSynced > 0) parts.add('同步 ${result.fontsSynced} 个字体');
  if (result.backgroundsSynced > 0) {
    parts.add('同步 ${result.backgroundsSynced} 张背景');
  }
  if (result.audiosSynced > 0) parts.add('同步 ${result.audiosSynced} 个音频');
  if (result.themesSynced > 0) {
    parts.add('同步 ${result.themesSynced} 个主题');
  }
  final backupError = result.dbError ?? result.backupError;
  if (backupError != null) parts.add('备份失败：$backupError');
  if (parts.isEmpty) return '已是最新，没有需要同步的改动';
  return parts.join('；');
}

class _SyncSheet extends ConsumerStatefulWidget {
  const _SyncSheet();

  @override
  ConsumerState<_SyncSheet> createState() => _SyncSheetState();
}

class _SyncSheetState extends ConsumerState<_SyncSheet> {
  SyncStatus? _status;
  SyncResult? _lastResult;
  bool _running = false;
  SyncProgress? _progress;
  List<String> _pendingBooks = const [];

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    final repo = await ref.read(syncRepositoryProvider.future);
    final status = await repo.status();
    final pending = await repo.pendingShardBooks();
    if (!mounted) return;
    setState(() {
      _status = status;
      _pendingBooks = pending;
    });
  }

  /// 从存储设置返回后刷新（后端可能已切换）。
  Future<void> _refreshAfterSettings() async {
    // 让 objectStore provider 重新读取配置
    ref.invalidate(objectStoreProvider);
    ref.invalidate(syncRepositoryProvider);
    await _loadStatus();
  }

  Future<void> _syncNow() async {
    if (_running) return;
    setState(() => _running = true);
    final repo = await ref.read(syncRepositoryProvider.future);
    final result = await repo.syncNow(
      onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      },
    );
    final status = await repo.status();
    // 字体 / 音频 / 主题也参与同步：拉回来的资源立刻出现在列表里（不用重启）
    unawaited(ref.read(readerFontsControllerProvider.notifier).reload());
    unawaited(ref.read(audioLibraryControllerProvider.notifier).reload());
    unawaited(ref.read(readerThemesControllerProvider.notifier).reload());
    if (!mounted) return;
    setState(() {
      _running = false;
      _progress = null;
      _lastResult = result;
      _status = status;
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(syncResultSummary(result))));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = scheme.onSurface;
    final status = _status;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Material(
          color: Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SheetHeader(
                  '同步',
                  icon: Icons.cloud_sync_outlined,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          '空间：${status?.spaceId ?? '…'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '同步设置',
                        onPressed: () async {
                          await showSyncBackendSettings(context);
                          await _refreshAfterSettings();
                        },
                        icon: Icon(Icons.settings_outlined, color: fg),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                if (status == null)
                  Row(
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '读取同步状态…',
                        style: TextStyle(color: fg.withValues(alpha: 0.7)),
                      ),
                    ],
                  )
                else ...[
                  _InfoRow(
                    label: '待上传',
                    value: '${status.pendingOps} 条操作',
                    fg: fg,
                  ),
                  const SizedBox(height: 8),
                  _InfoRow(
                    label: '上次同步',
                    value: status.lastSyncAt == null
                        ? '从未同步'
                        : _formatTime(status.lastSyncAt!),
                    fg: fg,
                  ),
                  const SizedBox(height: 8),
                  _InfoRow(label: '本设备', value: status.deviceId, fg: fg),
                  if (status.lastError != null &&
                      status.lastError!.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      '上次失败：${status.lastError}',
                      style: const TextStyle(
                        color: Colors.redAccent,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
                if (_lastResult != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _lastResult!.ok
                        ? '完成：上传 ${_lastResult!.pushed} 条，'
                              '${_lastResult!.failed > 0 ? '失败 ${_lastResult!.failed} 项，' : ''}'
                              '拉取 ${_lastResult!.pulled} 条，'
                              '合并 ${_lastResult!.applied} 条'
                        : '同步失败：${_lastResult!.error}',
                    style: TextStyle(
                      color: _lastResult!.ok && _lastResult!.failed == 0
                          ? scheme.primary
                          : Colors.redAccent,
                      fontSize: 12,
                    ),
                  ),
                ],
                if (_pendingBooks.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    '待同步  本书：'
                    '',
                    style: TextStyle(
                      color: fg.withValues(alpha: 0.6),
                      fontSize: 12,
                    ),
                  ),
                ],
                if (_running) ...[
                  const SizedBox(height: 10),
                  AppProgressBar(
                    value: _progress?.fraction,
                    color: scheme.primary,
                    backgroundColor: fg.withValues(alpha: 0.12),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _progress == null
                        ? '准备中…'
                        : (_progress!.total > 0
                              ? '${_progress!.label}'
                                    '（${_progress!.done}/${_progress!.total}）'
                              : _progress!.label),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg.withValues(alpha: 0.6),
                      fontSize: 11,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.primary,
                    minimumSize: const Size.fromHeight(46),
                  ),
                  onPressed: _running ? null : _syncNow,
                  icon: _running
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.sync),
                  label: Text(_running ? '同步中…' : '立即同步'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _formatTime(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value, required this.fg});

  final String label;
  final String value;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 72,
          child: Text(
            label,
            style: TextStyle(color: fg.withValues(alpha: 0.6), fontSize: 13),
          ),
        ),
        Expanded(
          child: Text(value, style: TextStyle(color: fg, fontSize: 13)),
        ),
      ],
    );
  }
}
