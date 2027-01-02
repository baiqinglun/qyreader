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

Future<void> _downloadApk(UpdateLink link, int expectedVersion) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  File? target;
  try {
    final request = await client
        .getUrl(link.url)
        .timeout(const Duration(seconds: 20));
    final response = await request.close().timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw HttpException('下载失败（${response.statusCode}）');
    }
    final dir = await getTemporaryDirectory();
    target = File('${dir.path}/qyreader-update.apk');
    final sink = target.openWrite();
    var size = 0;
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 30))) {
        size += chunk.length;
        if (size > 512 * 1024 * 1024) throw const FormatException('安装包过大');
        sink.add(chunk);
      }
    } finally {
      await sink.close();
    }
    if (size == 0 ||
        (response.contentLength >= 0 && size != response.contentLength)) {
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

class UpdateDialog extends StatefulWidget {
  const UpdateDialog({required this.update, this.windows = false, super.key});
  final UpdateManifest update;
  final bool windows;
  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool loading = false;
  List<UpdateLink> get links =>
      widget.update.linksForPlatform(windows: widget.windows);
  Future<void> openLink(int index) async {
    if (loading) return;
    setState(() => loading = true);
    final link = links[index];
    try {
      if (link.password.isNotEmpty) {
        await Clipboard.setData(ClipboardData(text: link.password));
      }
      if (link.isApk) {
        await _downloadApk(link, widget.update.versionCode);
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('下载完成，请在系统安装界面确认安装')));
        return;
      }
      final launched = await launchUrl(
        link.url,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) throw StateError('无法打开下载链接');
      if (!mounted) return;
      if (link.password.isNotEmpty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('提取码已复制，请在浏览器中粘贴')));
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => loading = false);
      final fallback = links.where((item) => !item.isApk).toList();
      if (link.isApk && fallback.isNotEmpty) {
        final target = fallback.first;
        final openFallback = await showAppConfirmDialog(
          context: context,
          title: '下载失败',
          message: '请使用备用下载入口。',
          confirmLabel: '打开备用入口',
        );
        if (openFallback) {
          await openLink(links.indexOf(target));
        }
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('下载失败，请尝试其他下载入口')));
      }
    } finally {
      if (mounted) setState(() => loading = false);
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
