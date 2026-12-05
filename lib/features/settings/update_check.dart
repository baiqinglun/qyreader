/// 检查 OSS 中的 Android 和 Windows 发布清单。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

const updateManifestUrl =
    'https://mtl-updates.oss-cn-beijing.aliyuncs.com/qyreader_latest.json';

class UpdateLink {
  const UpdateLink(
    this.url,
    this.password, {
    this.drive = '',
    this.windowsOnly = false,
  });
  final Uri url;
  final String password;
  final String drive;
  final bool windowsOnly;
  bool get isApk => url.path.toLowerCase().endsWith('.apk');
}

class UpdateManifest {
  const UpdateManifest(
    this.versionName,
    this.versionCode,
    this.notes,
    this.links, {
    this.updateTime,
    this.updateNote,
  });
  final String versionName;
  final int versionCode;
  final String notes;
  final List<UpdateLink> links;
  final String? updateTime;
  final Map<String, List<String>>? updateNote;

  List<UpdateLink> linksForPlatform({required bool windows}) =>
      links.where((link) => windows ? !link.isApk : !link.windowsOnly).toList();

  factory UpdateManifest.parse(String body) {
    final json = jsonDecode(body);
    if (json is! Map<String, dynamic> ||
        json['versionName'] is! String ||
        (json['versionName'] as String).trim().isEmpty ||
        json['versionCode'] is! int ||
        (json['versionCode'] as int) <= 0 ||
        (json['notes'] != null &&
            json['notes'] is! String &&
            json['notes'] is! Map) ||
        (json['updates'] != null && json['updates'] is! List) ||
        (json['windowsUpdates'] != null && json['windowsUpdates'] is! List) ||
        (json['updateUrl'] != null && json['updateUrl'] is! List) ||
        (json['updateNote'] != null && json['updateNote'] is! Map) ||
        (json['updateTime'] != null &&
            json['updateTime'] is! int &&
            json['updateTime'] is! String)) {
      throw const FormatException('更新清单格式错误');
    }
    Map<String, List<String>>? updateNote;
    final structuredNotes = json['notes'] is Map
        ? json['notes']
        : json['updateNote'];
    if (structuredNotes case final Map raw) {
      updateNote = {};
      for (final key in ['add', 'optimization', 'repair', 'other']) {
        final value = raw[key];
        if (value != null &&
            (value is! List || value.any((item) => item is! String))) {
          throw const FormatException('更新内容格式错误');
        }
        updateNote[key] =
            (value as List?)
                ?.cast<String>()
                .where((item) => item.trim().isNotEmpty)
                .toList() ??
            [];
      }
    }
    final items = <dynamic>[
      if (json['apkUrl'] != null)
        {'apkUrl': json['apkUrl'], 'password': json['password']},
      ...?json['updates'] as List?,
      ...?json['updateUrl'] as List?,
    ];
    final links = <UpdateLink>[];
    final windowsItems = json['windowsUpdates'] as List? ?? [];
    for (final (item, windowsOnly) in [
      ...items.map((item) => (item, false)),
      ...windowsItems.map((item) => (item, true)),
    ]) {
      if (item is! Map) continue;
      final url = windowsOnly
          ? (item['url'] ?? item['apkUrl'])
          : item['apkUrl'];
      if (url is! String) continue;
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        continue;
      }
      final password = item['password'];
      final drive = item['drive'];
      links.add(
        UpdateLink(
          uri,
          password is String ? password : '',
          drive: drive is String ? drive.trim() : '',
          windowsOnly: windowsOnly,
        ),
      );
    }
    if (links.isEmpty) throw const FormatException('更新清单没有有效的 HTTPS 下载地址');
    return UpdateManifest(
      json['versionName'] as String,
      json['versionCode'] as int,
      json['notes'] is String ? json['notes'] as String : '',
      links,
      updateTime: json['updateTime']?.toString(),
      updateNote: updateNote,
    );
  }
}

Future<UpdateManifest> fetchUpdateManifest({Uri? url}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client
        .getUrl(url ?? Uri.parse(updateManifestUrl))
        .timeout(const Duration(seconds: 15));
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    final response = await request.close().timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw HttpException('更新清单请求失败（${response.statusCode}）');
    }
    final bytes = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 15))) {
      bytes.addAll(chunk);
      if (bytes.length > 1024 * 1024) throw const FormatException('更新清单过大');
    }
    return UpdateManifest.parse(utf8.decode(bytes));
  } finally {
    client.close(force: true);
  }
}

Future<void> checkForAppUpdate(BuildContext context) async {
  if (!Platform.isAndroid && !Platform.isWindows) {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('检查更新'),
        content: const Text('此更新入口适用于 Android 和 Windows。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
    return;
  }
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(child: CircularProgressIndicator()),
      ),
    ),
  );
  var progressOpen = true;
  try {
    final current = Platform.isWindows
        ? int.tryParse((await PackageInfo.fromPlatform()).buildNumber)
        : await const MethodChannel(
            'qyreader/app_version',
          ).invokeMethod<int>('versionCode');
    if (current == null) throw StateError('无法读取当前版本');
    final update = await fetchUpdateManifest();
    if (!context.mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    progressOpen = false;
    if (update.versionCode <= current) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('检查更新'),
          content: const Text('当前已是最新版本。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('确定'),
            ),
          ],
        ),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) =>
          UpdateDialog(update: update, windows: Platform.isWindows),
    );
  } catch (e) {
    if (!context.mounted) return;
    if (progressOpen) Navigator.of(context, rootNavigator: true).pop();
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('检查更新失败'),
        content: Text('$e'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

Future<void> _downloadApk(Uri uri, int expectedVersion) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  File? target;
  try {
    final request = await client
        .getUrl(uri)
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
        await _downloadApk(link.url, widget.update.versionCode);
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
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('下载失败'),
            content: const Text('请使用备用下载入口。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () {
                  Navigator.pop(dialogContext);
                  unawaited(openLink(links.indexOf(target)));
                },
                child: const Text('打开备用入口'),
              ),
            ],
          ),
        );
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
