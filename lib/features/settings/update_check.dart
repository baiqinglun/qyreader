/// 检查多个来源的 Android 和 Windows 发布清单。
library;

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/theme/motion.dart';
import '../../core/widgets/app_dialog.dart';
import 'update_manifest.dart';

export 'update_manifest.dart';

final _checks = AppUpdateChecks(
  windows: Platform.isWindows,
  lookup: () async {
    final current = Platform.isWindows
        ? int.tryParse((await PackageInfo.fromPlatform()).buildNumber)
        : await const MethodChannel(
            'qyreader/app_version',
          ).invokeMethod<int>('versionCode');
    if (current == null) throw StateError('无法读取当前版本');
    final latest = await latestUpdate(
      windows: Platform.isWindows,
      currentVersion: current,
    );
    return latest.versionCode > current ? latest : null;
  },
);

Future<void> checkForAppUpdate(
  BuildContext context, {
  bool automatic = false,
}) async {
  if (!Platform.isAndroid && !Platform.isWindows) {
    if (automatic) return;
    await showAppMessageDialog(
      context: context,
      title: '检查更新',
      message: '此更新入口适用于 Android 和 Windows。',
      confirmLabel: '知道了',
    );
    return;
  }
  await _checks.run(context, automatic: automatic);
}

class AppUpdateChecks {
  AppUpdateChecks({required this.windows, required this.lookup});
  final bool windows;
  final Future<UpdateManifest?> Function() lookup;
  static const lastCheckKey = 'updates.lastSuccessfulCheck';
  Future<UpdateManifest?>? _pending;
  bool _manual = false;

  Future<void> run(BuildContext context, {required bool automatic}) async {
    if (_manual || (automatic && _pending != null)) return;
    if (automatic) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final last = prefs.getInt(lastCheckKey);
        final now = DateTime.now().millisecondsSinceEpoch;
        if (last != null &&
            now >= last &&
            now - last < const Duration(hours: 6).inMilliseconds) {
          return;
        }
      } catch (_) {
        return;
      }
      if (!context.mounted || _manual || _pending != null) return;
    }
    DialogRoute<void>? progress;
    if (!automatic) {
      _manual = true;
      progress = DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(
          canPop: false,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
      unawaited(Navigator.of(context, rootNavigator: true).push(progress));
    }
    UpdateManifest? update;
    var failed = false;
    try {
      // 手动检查可接管正在进行的启动请求，只显示一次结果。
      update = await (_pending ??= lookup());
      if (automatic && _manual) return;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(lastCheckKey, DateTime.now().millisecondsSinceEpoch);
      } catch (_) {
        // 偏好写入失败不影响展示已获取的版本。
      }
    } catch (_) {
      failed = true;
    } finally {
      _pending = null;
      if (progress != null) {
        if (progress.isActive) progress.navigator?.removeRoute(progress);
        _manual = false;
      }
    }
    if (!context.mounted ||
        (automatic &&
            (_manual ||
                update == null ||
                ModalRoute.of(context)?.isCurrent != true ||
                WidgetsBinding.instance.lifecycleState !=
                    AppLifecycleState.resumed))) {
      return;
    }
    if (update == null) {
      await showAppMessageDialog(
        context: context,
        title: failed ? '检查更新失败' : '检查更新',
        message: failed ? '暂时无法获取更新，请检查网络后重试。' : '当前已是最新版本。',
        confirmLabel: failed ? '关闭' : '确定',
      );
      return;
    }
    final result = update;
    await showDialog<void>(
      context: context,
      animationStyle: kSmoothSheetAnimation,
      builder: (_) => UpdateDialog(update: result, windows: windows),
    );
  }
}

Future<void> verifyApkDigest(File file, String? expected) async {
  if (expected != null &&
      (await sha256.bind(file.openRead()).first).toString() != expected) {
    throw const FormatException('安装包校验失败');
  }
}

/// 下载进度回调（progress 为 null 表示未知总大小）。
typedef UpdateDownloadProgress =
    void Function(double? progress, int received, int total);

String describeUpdateDownloadError(Object error) => switch (error) {
  TimeoutException() => '连接或下载超时',
  HandshakeException() => '安全连接失败，请检查网络环境',
  SocketException() => '网络连接失败，请检查网络或代理',
  HttpException(:final message) => message,
  FormatException(:final message) => message,
  PlatformException(:final message) => message ?? '调起系统安装失败',
  _ => error.toString(),
};

Future<void> _downloadApk(
  UpdateLink link,
  int expectedVersion, {
  UpdateDownloadProgress? onProgress,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 25);
  File? target;
  try {
    final request = await client
        .getUrl(link.url)
        .timeout(const Duration(seconds: 30));
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw HttpException('下载失败（HTTP ${response.statusCode}）');
    }
    final dir = await getTemporaryDirectory();
    target = File('${dir.path}/qyreader-update.apk');
    final sink = target.openWrite();
    final total = response.contentLength;
    var size = 0;
    var lastReport = 0;
    onProgress?.call(total > 0 ? 0 : null, 0, total);
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 60))) {
        size += chunk.length;
        if (size > 512 * 1024 * 1024) throw const FormatException('安装包过大');
        sink.add(chunk);
        final now = DateTime.now().millisecondsSinceEpoch;
        if (onProgress != null &&
            (now - lastReport >= 120 || (total > 0 && size >= total))) {
          lastReport = now;
          onProgress(total > 0 ? (size / total).clamp(0.0, 1.0) : null, size, total);
        }
      }
    } finally {
      await sink.close();
    }
    if (size == 0 || (total >= 0 && size != total)) {
      throw const FormatException('安装包下载不完整');
    }
    await verifyApkDigest(target, link.sha256);
    await const MethodChannel('qyreader/app_version').invokeMethod<void>(
      'installApk',
      {'path': target.path, 'versionCode': expectedVersion},
    );
  } catch (_) {
    if (target != null && await target.exists()) await target.delete();
    rethrow;
  } finally {
    client.close(force: true);
  }
}

Future<bool> _launchExternal(Uri url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

String _formatMb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

class UpdateDialog extends StatefulWidget {
  const UpdateDialog({
    required this.update,
    this.windows = false,
    @visibleForTesting this.apkDownloader,
    @visibleForTesting this.urlLauncher,
    super.key,
  });
  final UpdateManifest update;
  final bool windows;
  final Future<void> Function(
    UpdateLink link,
    int expectedVersion, {
    UpdateDownloadProgress? onProgress,
  })?
  apkDownloader;
  final Future<bool> Function(Uri url)? urlLauncher;
  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool loading = false;
  double? _progress;
  int _received = 0;
  int _total = -1;
  bool _downloadingApk = false;

  List<UpdateLink> get links =>
      widget.update.linksForPlatform(windows: widget.windows);

  void _updateProgress(double? progress, int received, int total) {
    if (!mounted) return;
    setState(() {
      _progress = progress;
      _received = received;
      _total = total;
    });
  }

  Future<void> _openInBrowser(UpdateLink link) async {
    final launch = widget.urlLauncher ?? _launchExternal;
    final launched = await launch(link.url);
    if (!launched) throw StateError('无法打开下载链接');
    if (!mounted) return;
    if (link.password.isNotEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('提取码已复制，请在浏览器中粘贴')));
    }
  }

  Future<void> openLink(int index) async {
    if (loading) return;
    final link = links[index];
    setState(() {
      loading = true;
      _downloadingApk = link.isApk;
      _progress = link.isApk ? 0 : null;
      _received = 0;
      _total = -1;
    });
    try {
      if (link.password.isNotEmpty) {
        await Clipboard.setData(ClipboardData(text: link.password));
      }
      if (link.isApk) {
        final download = widget.apkDownloader ?? _downloadApk;
        await download(
          link,
          widget.update.versionCode,
          onProgress: _updateProgress,
        );
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('下载完成，请在系统安装界面确认安装')));
        return;
      }
      await _openInBrowser(link);
    } catch (error) {
      if (!mounted) return;
      final reason = describeUpdateDownloadError(error);
      setState(() {
        loading = false;
        _downloadingApk = false;
      });
      final fallback = links.where((item) => !item.isApk).toList();
      if (link.isApk) {
        final action = await showDialog<String>(
          context: context,
          animationStyle: kSmoothSheetAnimation,
          builder: (dialogContext) => AlertDialog(
            title: const Text('下载失败'),
            content: Text('$reason\n\n可改用浏览器直接下载，或选择网盘备用入口。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, 'browser'),
                child: const Text('用浏览器打开'),
              ),
              if (fallback.isNotEmpty)
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, 'fallback'),
                  child: const Text('打开备用入口'),
                ),
            ],
          ),
        );
        if (!mounted) return;
        if (action == 'browser') {
          try {
            await _openInBrowser(link);
          } catch (_) {
            if (!mounted) return;
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('无法打开浏览器，请尝试其他下载入口')));
          }
        } else if (action == 'fallback' && fallback.isNotEmpty) {
          await openLink(links.indexOf(fallback.first));
        }
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('下载失败：$reason')));
      }
    } finally {
      if (mounted) {
        setState(() {
          loading = false;
          _downloadingApk = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('发现新版本 ${widget.update.versionName}'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.update.updateTime case final String date)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text('更新时间：${_formatUpdateDate(date)}'),
            ),
          if (widget.update.updateNote case final sections?)
            for (final section in const [
              ('add', '新增'),
              ('optimization', '优化'),
              ('repair', '修复'),
              ('other', '其他'),
            ]) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 4),
                child: Text(
                  section.$2,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
              if (sections[section.$1]!.isEmpty)
                const Text('暂无')
              else
                for (final note in sections[section.$1]!)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text('• $note'),
                  ),
            ]
          else if (widget.update.notes.isNotEmpty)
            Text(widget.update.notes),
          if (_downloadingApk) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(value: _progress),
            const SizedBox(height: 6),
            Text(
              _total > 0
                  ? '正在下载… ${_formatMb(_received)} / ${_formatMb(_total)} MB'
                  : '正在下载… ${_formatMb(_received)} MB',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (links.isEmpty)
            Text(widget.windows ? '暂无 Windows 下载入口' : '暂无 Android 下载入口'),
          for (var i = 0; i < links.length; i++)
            TextButton.icon(
              onPressed: loading ? null : () => unawaited(openLink(i)),
              icon: const Icon(Icons.open_in_browser),
              label: Text(
                links[i].drive.isNotEmpty
                    ? '${links[i].drive}下载'
                    : '${links[i].isApk ? '下载 APK' : '打开下载页面'}${links.length > 1 ? ' ${i + 1}' : ''}',
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: loading ? null : () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ],
  );
}

String _formatUpdateDate(String date) => RegExp(r'^\d{8}$').hasMatch(date)
    ? '${date.substring(0, 4)}-${date.substring(4, 6)}-${date.substring(6, 8)}'
    : date;
